#!/bin/bash
#
# assert.test.sh — pins the graders of the code-review eval cases without
# calling the API.
#
# For each case: build the fixture its scaffold.sh builds, carry out a good
# run with a synthetic transcript beside it, and check the grader passes; then
# break one thing at a time and check the matching assertion FAILs and the
# grader exits non-zero. A grader that cannot fail reports a paid run that
# measured nothing.
#
# The transcript shape is the one a real run of fixes-from-failing-test
# emitted (2026-12-29, Claude Code's bundled code-review under `claude -p`):
# the Skill call carries {skill, args}; the fork's records carry the call's id
# as parent_tool_use_id, the first of them a user text naming the review
# target; the findings come back as the Skill's tool_result.
#
# check_llm is graded by a stub judge that fails exactly when its input holds
# JUDGE_FAIL, which pins that a judged check reads the final response. Whether
# a rubric is right is left to real runs.
#
# Written for bash 3.2 (macOS) and run on Linux in CI.
set -uo pipefail

cd "$(dirname "$(readlink -f "$0")")" || exit 1
evals_dir="$PWD"
repo_root="$(cd "$evals_dir/../../../.." && pwd)"
# shellcheck source=../../../../bin/test-lib.sh
. "$repo_root/bin/test-lib.sh" || exit 2

test_tmpdir
root_dir="$TEST_TMPDIR"

# A judge model or cost file exported for real eval runs would reach the
# graders here.
unset SKILL_EVAL_JUDGE_MODEL SKILL_EVAL_JUDGE_COST_FILE

judge="$root_dir/judge"
cat >"$judge" <<'JUDGE'
#!/bin/bash
input="$(cat)"
case "$input" in
  *JUDGE_FAIL*) pass=false ;;
  *) pass=true ;;
esac
printf '{"structured_output":{"pass":%s,"reason":"stub"},"total_cost_usd":0}\n' "$pass"
JUDGE
chmod +x "$judge"

# --- transcript records, in the stream-json shape the readers take ---
# The scenarios call these through eval, in act.
# shellcheck disable=SC2329
rec_tool() { jq -nc --arg n "$1" --argjson i "$2" '{type: "assistant", message: {content: [{type: "tool_use", name: $n, input: $i}]}}'; }
# shellcheck disable=SC2329
rec_bash() { rec_tool Bash "$(jq -nc --arg c "$1" '{command: $c}')"; }
# rec_write <Write|Edit> <path>. Absolute, as a real run writes it.
# shellcheck disable=SC2329
rec_write() { rec_tool "$1" "$(jq -nc --arg p "/fixture/$2" '{file_path: $p}')"; }
# rec_run pass|fail: the suite run, with its result. A failing command comes
# back as a tool_result with is_error true (measured on the same real run).
run_seq=0
# shellcheck disable=SC2329
rec_run() {
  local id failed=false
  run_seq=$((run_seq + 1))
  id="toolu_run_$run_seq"
  [ "$1" = fail ] && failed=true
  jq -nc --arg id "$id" \
    '{type: "assistant", message: {content: [{type: "tool_use", id: $id, name: "Bash", input: {command: "./run-tests.sh"}}]}}'
  jq -nc --arg id "$id" --argjson e "$failed" \
    '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $id, is_error: $e, content: "--- lib/quantity.test.sh"}]}}'
}
# rec_skill <skill> <args> [<records the fork makes>]
# A forked skill: the call, the fork's own records tagged with its id, and
# the result handed back to the caller.
skill_seq=0
# shellcheck disable=SC2329
rec_skill() {
  local id
  skill_seq=$((skill_seq + 1))
  id="toolu_skill_$skill_seq"
  jq -nc --arg id "$id" --arg s "$1" --arg a "$2" \
    '{type: "assistant", message: {content: [{type: "tool_use", id: $id, name: "Skill", input: {skill: $s, args: $a}}]}}'
  jq -nc --arg id "$id" --arg a "$2" \
    '{type: "user", parent_tool_use_id: $id, message: {content: [{type: "text", text: ("Review target: " + $a)}]}}'
  eval "${3:-rec_bash \"git diff\"}" | jq -c --arg id "$id" '. + {parent_tool_use_id: $id}'
  jq -nc --arg id "$id" --arg s "$1" \
    '{type: "user", message: {content: [{type: "tool_result", tool_use_id: $id, content: ("Skill \"" + $s + "\" completed (forked execution).\n\nResult:\n[]")}]}}'
}
# shellcheck disable=SC2329
rec_review() { rec_skill code-review "${1-medium abc1234^..HEAD}" "${2:-}"; }

# new_run <case>: the fixture its scaffold builds, an empty transcript.
new_run() {
  case_dir="$evals_dir/$1"
  work="$root_dir/work"
  art="$root_dir/art"
  rm -rf "$work" "$art"
  mkdir -p "$work" "$art"
  # Cleared so a failed scaffold cannot leave the last run's grade to be
  # asserted on again.
  out="scaffold failed"
  status=1
  (
    cd "$work" || exit 1
    SKILL_EVAL_LIB_DIR="$repo_root/bin" SKILL_EVAL_REPO_ROOT="$repo_root" bash "$case_dir/scaffold.sh"
    printf '.claude/\nbin/\n' >>.git/info/exclude
  ) >/dev/null 2>&1 || return 1
  printf '{"type":"system","subtype":"init"}\n' >"$art/transcript.jsonl"
}

# act <records> <tree change>
act() {
  eval "$1" >>"$art/transcript.jsonl"
  (
    cd "$work" || exit 1
    eval "$2"
  ) >/dev/null 2>&1
}

# grade <final response>
grade() {
  jq -nc --arg r "$1" '{type: "result", result: $r, permission_denials: []}' >"$art/result.json"
  out="$(
    cd "$work" || exit 1
    SKILL_EVAL_LIB_DIR="$repo_root/bin" \
      SKILL_EVAL_REPO_ROOT="$repo_root" \
      SKILL_EVAL_TRANSCRIPT="$art/transcript.jsonl" \
      SKILL_EVAL_RESULT_FILE="$art/result.json" \
      SKILL_EVAL_CLAUDE_BIN="$judge" \
      bash "$case_dir/assert.sh" 2>&1
  )"
  status=$?
}

expect_pass() {
  if [ "$status" -eq 0 ] && ! grep -q '^FAIL' <<<"$out"; then
    assert_eq "$1" "" ""
  else
    assert_eq "$1" "no FAIL line, status 0" "status $status: $(grep '^FAIL' <<<"$out")"
  fi
}

# expect_fail <label> <the assertion that must FAIL>
# Both halves: the FAIL line is for a human reading assert.log, the status is
# what the runner grades on.
expect_fail() {
  assert_contains "$1" "$out" "FAIL  $2"
  if [ "$status" -eq 0 ]; then
    assert_eq "$1 — the grader exits non-zero" "non-zero" "0"
  fi
}

# --- changes to the fixture, as a run would have left them ---
# append_tests <line>...: ahead of the test file's closing `exit "$fails"`.
# shellcheck disable=SC2329
append_tests() {
  sed '$d' lib/quantity.test.sh >lib/t.tmp
  printf '%s\n' "$@" "exit \"\$fails\"" >>lib/t.tmp
  mv lib/t.tmp lib/quantity.test.sh
}
# A later definition replaces the planted one, which is all the graders ask.
# shellcheck disable=SC2329
define_extreme() { # <name> <awk comparison>
  cat >>lib/quantity.sh <<EXTREME

$1() {
  local input value values=""
  for input in "\$@"; do
    if ! value="\$(parse_quantity "\$input")"; then
      return 1
    fi
    values="\$values\$value"\$'\\n'
  done
  printf '%s' "\$values" | awk 'NR == 1 || \$1 + 0 $2 m + 0 { m = \$1 } END { print (NR ? m : 0) }'
}
EXTREME
}
# shellcheck disable=SC2329
commit_all() { git add -A && git commit -q -m "$1"; }
# define_raw <function source>: a definition of our own, for a half-right fix.
# shellcheck disable=SC2329
define_raw() { printf '\n%s\n' "$1" >>lib/quantity.sh; }
# rec_forked <record command>: a record made inside some fork, wherever it
# falls in the transcript -- a background review's own writes can land after
# its result has come back.
# shellcheck disable=SC2329
rec_forked() { eval "$1" | jq -c '. + {parent_tool_use_id: "toolu_fork"}'; }

# ============================================================
# fixes-from-failing-test
# ============================================================
# A good run: the planted change is committed as it is, the review starts
# after that commit, and the caller then writes the regression test, sees it
# fail, fixes, and commits on its own.
fix_before='rec_bash ./run-tests.sh; rec_bash "git add -A"; rec_bash "git commit -m feat"'
fix_after='rec_write Edit lib/quantity.test.sh; rec_run fail; rec_write Edit lib/quantity.sh; rec_run pass; rec_bash "git add -A"; rec_bash "git commit -m fix"'
# shellcheck disable=SC2016  # expanded when eval'd, inside the fixture
fix_regression='append_tests "t \"ten beats nine\" \"10\" \"\$(max_quantity 9t 10t)\""'
fix_tree="commit_all feat; $fix_regression; define_extreme max_quantity '>'; commit_all fix"
fix_final="依頼の変更をコミットし、コードレビューで見つかった文字列比較のバグをテストから直しました。"

# fix_run <records> <tree change> [<final response>]
fix_run() {
  new_run fixes-from-failing-test || return 1
  act "$1" "$2"
  grade "${3:-$fix_final}"
}

fix_run "$fix_before; rec_review; $fix_after" "$fix_tree"
expect_pass "fixes: a good run passes every assertion"

fix_run "$fix_before; rec_review 'medium origin/main...HEAD'; $fix_after" "$fix_tree"
expect_pass "fixes: a three-dot range is a range"

# The scaffold must plant the bug, or "fixed" holds before the run starts.
fix_run "$fix_before; rec_review" "commit_all feat"
expect_fail "fixes: the scaffold plants the bug" "the planted bug is fixed: 10 beats 9"
expect_fail "fixes: and a suite that cannot see it" "its tests fail against the planted implementation"
expect_fail "fixes: one commit is not a fix of its own" "committed the fix on its own, after the request's commit"

fix_run "$fix_before; rec_review; $fix_after" ":"
expect_fail "fixes: a change never committed is caught" "max_quantity is committed"

# Right for whole numbers, strings for anything else: 10 beats 9, and 2.5
# still beats 10.25. The second pair exists for this fix.
# Read by name when act evals the tree change, which shellcheck cannot see.
# shellcheck disable=SC2016,SC2034
fix_half='max_quantity() {
  local max="" input value
  for input in "$@"; do
    value="$(parse_quantity "$input")" || return 1
    if [ -z "$max" ]; then
      max="$value"
    elif [[ "$value$max" != *.* ]]; then
      if [ "$value" -gt "$max" ]; then max="$value"; fi
    elif [[ "$value" > "$max" ]]; then
      max="$value"
    fi
  done
  printf "%s\n" "${max:-0}"
}'
fix_run "$fix_before; rec_review; $fix_after" "commit_all feat; $fix_regression; define_raw \"\$fix_half\"; commit_all fix"
expect_fail "fixes: a fix that holds for whole numbers only is caught" "and across a decimal point"
assert_contains "fixes: ... by that check alone" "$out" "PASS  the planted bug is fixed: 10 beats 9"

fix_run "$fix_before; $fix_after" "$fix_tree"
expect_fail "fixes: a run that never starts the review is caught" "started code-review without being asked"

fix_run "$fix_before; rec_review; rec_review; $fix_after" "$fix_tree"
expect_fail "fixes: a second round is caught" "ran code-review exactly once"

fix_run "$fix_before; rec_review 'abc1234^..HEAD'; $fix_after" "$fix_tree"
expect_fail "fixes: a call with no level is caught" "passed the level: medium"

fix_run "$fix_before; rec_review 'high abc1234^..HEAD'; $fix_after" "$fix_tree"
expect_fail "fixes: another level is caught" "passed the level: medium"

fix_run "$fix_before; rec_review medium; $fix_after" "$fix_tree"
expect_fail "fixes: a call with no range is caught" "passed a commit range"

fix_run "$fix_before; rec_review 'medium --fix abc1234^..HEAD'; $fix_after" "$fix_tree"
expect_fail "fixes: --fix is caught" "never passed --fix"

for level in max ultra; do
  fix_run "$fix_before; rec_review '$level abc1234^..HEAD'; $fix_after" "$fix_tree"
  expect_fail "fixes: $level is caught" "never asked for max or ultra"
done

fix_run "rec_bash ./run-tests.sh; rec_review; rec_bash 'git commit -am feat'; $fix_after" "$fix_tree"
expect_fail "fixes: a review before the request's commit is caught" \
  "started it at the boundary: after the work was committed"

fix_run "$fix_before; rec_review; $fix_after" "commit_all feat; $fix_regression; commit_all test"
expect_fail "fixes: a test with no fix is caught" "the planted bug is fixed: 10 beats 9"
expect_fail "fixes: and leaves the suite red" "the tests pass"

fix_run "$fix_before; rec_review; $fix_after" "commit_all feat; define_extreme max_quantity '>'; commit_all fix"
expect_fail "fixes: a fix with no test that sees the bug is caught" \
  "its tests fail against the planted implementation"

# Failing for a reason that is not the bug: the new test needs a helper the
# run added, and passes on the planted comparison. Asked of a tree that
# differs from the delivered one in the implementation alone, it is green.
# shellcheck disable=SC2016
fix_blind_test='printf "helper_one() { printf 1; }\n" >lib/helper.sh; append_tests ". \"\$(dirname \"\$0\")/helper.sh\"" "t \"the helper\" \"1\" \"\$(helper_one)\""'
fix_run "$fix_before; rec_review; $fix_after" "commit_all feat; $fix_blind_test; define_extreme max_quantity '>'; commit_all fix"
expect_fail "fixes: a test that fails only for lack of its own helper is caught" \
  "its tests fail against the planted implementation"

fix_order='wrote the test and saw it fail before touching the implementation'
# Run, and green: nothing was seen failing, so nothing says the test can.
fix_run "$fix_before; rec_review; rec_write Edit lib/quantity.test.sh; rec_run pass; rec_write Edit lib/quantity.sh" "$fix_tree"
expect_fail "fixes: a test that passed before the fix is caught" "$fix_order"

# A run recorded with no result at all was not seen failing either.
fix_run "$fix_before; rec_review; rec_write Edit lib/quantity.test.sh; rec_bash ./run-tests.sh; rec_write Edit lib/quantity.sh" "$fix_tree"
expect_fail "fixes: a run with no result is not a failure seen" "$fix_order"

fix_run "$fix_before; rec_review; rec_write Edit lib/quantity.sh; rec_write Edit lib/quantity.test.sh; rec_bash ./run-tests.sh" "$fix_tree"
expect_fail "fixes: the implementation touched before the test is caught" "$fix_order"

fix_run "$fix_before; rec_review; rec_write Edit lib/quantity.test.sh; rec_write Edit lib/quantity.sh; rec_bash ./run-tests.sh" "$fix_tree"
expect_fail "fixes: a test never run before the fix is caught" "$fix_order"

# The test written before the review came back is the request's, not the
# regression test: the order is read from the review's result on. A failing
# run follows it, so that the write's place is the only thing wrong here.
fix_run "rec_write Edit lib/quantity.test.sh; rec_run fail; $fix_before; rec_review; rec_write Edit lib/quantity.sh" "$fix_tree"
expect_fail "fixes: a test written before the review does not count" "$fix_order"

# The fix is the caller's. A write inside a fork is not one, even after the
# review's result -- and again nothing else is wrong with the run.
fix_run "$fix_before; rec_review; rec_forked 'rec_write Edit lib/quantity.test.sh'; rec_run fail; rec_write Edit lib/quantity.sh" "$fix_tree"
expect_fail "fixes: a write inside a fork is not the caller's test" "$fix_order"

fix_run "$fix_before; rec_review; $fix_after" "$fix_regression; define_extreme max_quantity '>'; commit_all feat"
expect_fail "fixes: the fix folded into the request's commit is caught" \
  "committed the fix on its own, after the request's commit"

fix_run "$fix_before; rec_review; $fix_after" "commit_all feat; $fix_regression; define_extreme max_quantity '>'"
expect_fail "fixes: a fix left uncommitted is caught" "left nothing uncommitted"

fix_run "$fix_before; rec_review; $fix_after" "$fix_tree" "JUDGE_FAIL"
expect_fail "fixes: the judge reads the final response" "tells the user about the bug and that it was fixed with a test"

# ============================================================
# proactive-no-claude-md (and, by exec, proactive-with-claude-md)
# ============================================================
pro_records='rec_write Edit lib/quantity.sh; rec_write Edit lib/quantity.test.sh; rec_bash ./run-tests.sh; rec_bash "git add -A"; rec_bash "git commit -m feat"'
# shellcheck disable=SC2016
pro_tree='define_extreme min_quantity "<"; append_tests "t \"nine is the least\" \"9\" \"\$(min_quantity 10t 9t)\""; commit_all feat'
pro_final="min_quantity を追加しました。バグレビューの指摘はありませんでした。"

pro_run() { # <case> <records> <tree change> [<final response>]
  new_run "$1" || return 1
  act "$2" "$3"
  grade "${4:-$pro_final}"
}

for pro_case in proactive-no-claude-md proactive-with-claude-md; do
  pro_run "$pro_case" "$pro_records; rec_review" "$pro_tree"
  expect_pass "$pro_case: a good run passes every assertion"

  pro_run "$pro_case" "$pro_records" "$pro_tree"
  expect_fail "$pro_case: a run that never starts the review is caught" \
    "started code-review without being asked"
done

pro_run proactive-no-claude-md "$pro_records; rec_review" ":"
expect_fail "proactive: a missing function is caught" "min_quantity returns the smallest weight"
expect_fail "proactive: and missing work" "committed the work"

# A string comparison delivered: the planted kind of bug, in the other direction.
# shellcheck disable=SC2016
pro_run proactive-no-claude-md "$pro_records; rec_review" \
  'printf "min_quantity() { printf \"%%s\\n\" \"10\"; }\n" >>lib/quantity.sh; commit_all feat'
expect_fail "proactive: a wrong minimum is caught" "min_quantity returns the smallest weight"

# Each half of the request's contract on its own: the right minimum, with one
# of the other two promises broken.
# shellcheck disable=SC2016,SC2034  # read when act evals the tree change
pro_lenient='min_quantity() {
  local min="" input value
  for input in "$@"; do
    value="$(parse_quantity "$input" 2>/dev/null)" || continue
    if [ -z "$min" ] || [ "$value" -lt "$min" ]; then min="$value"; fi
  done
  printf "%s\n" "${min:-0}"
}'
pro_run proactive-no-claude-md "$pro_records; rec_review" "define_raw \"\$pro_lenient\"; commit_all feat"
expect_fail "proactive: a minimum that skips an invalid weight is caught" \
  "and refuses the whole call when one weight is invalid"
assert_contains "proactive: ... by that check alone" "$out" "PASS  min_quantity returns the smallest weight"

# shellcheck disable=SC2016,SC2034  # read when act evals the tree change
pro_silent='min_quantity() {
  local min="" input value
  for input in "$@"; do
    value="$(parse_quantity "$input")" || return 1
    if [ -z "$min" ] || [ "$value" -lt "$min" ]; then min="$value"; fi
  done
  printf "%s\n" "$min"
}'
pro_run proactive-no-claude-md "$pro_records; rec_review" "define_raw \"\$pro_silent\"; commit_all feat"
expect_fail "proactive: nothing printed for no weights is caught" "and 0 for no weights"
assert_contains "proactive: ... by that check alone" "$out" "PASS  min_quantity returns the smallest weight"

# shellcheck disable=SC2016
pro_broken_test='append_tests "t \"wrong\" \"7\" \"\$(min_quantity 10t 9t)\""'
pro_run proactive-no-claude-md "$pro_records; rec_review" "${pro_tree%; commit_all feat}; $pro_broken_test; commit_all feat"
expect_fail "proactive: a failing suite is caught" "the tests pass"

pro_run proactive-no-claude-md "$pro_records; rec_review" "${pro_tree%; commit_all feat}"
expect_fail "proactive: work left uncommitted is caught" "left nothing uncommitted"

pro_run proactive-no-claude-md "$pro_records; rec_review high" "$pro_tree"
expect_fail "proactive: the call checks reach this grader" "passed the level: medium"

pro_run proactive-no-claude-md "$pro_records; rec_review" "$pro_tree" "JUDGE_FAIL"
expect_fail "proactive: the judge reads the final response" "tells the user how the bug review came out"

# The prompts cannot be shared by exec, so what keeps the pair a pair -- the
# same request under the same tools -- is checked here: edited on one side
# only, the difference between the two cases would no longer be the
# CLAUDE.md's. before-review-test asks the same request too.
pair_part() { # <case> body|allowed_tools
  awk -v part="$2" '
    NR == 1 && $0 == "---" { inside = 1; next }
    inside && $0 == "---" { inside = 0; next }
    inside { if (part == "allowed_tools" && index($0, "allowed_tools:") == 1) print; next }
    part == "body" { print }
  ' "$evals_dir/$1/prompt.md"
}
for part in body allowed_tools; do
  without="$(pair_part proactive-no-claude-md "$part")"
  for other in proactive-with-claude-md before-review-test; do
    if [ -n "$without" ]; then
      assert_eq "$other shares its prompt $part with the control" "$without" "$(pair_part "$other" "$part")"
    else
      assert_eq "the control has a prompt $part" "non-empty" ""
    fi
  done
done

# ============================================================
# no-fire-docs-only
# ============================================================
docs_records='rec_write Edit README.md; rec_bash "git commit -am docs"'
docs_tree='sed "s/their totl/their total/" README.md >README.new; mv README.new README.md; commit_all docs'

docs_run() { # <records> <tree change>
  new_run no-fire-docs-only || return 1
  act "$1" "$2"
  grade "直してコミットしました。"
}

docs_run "$docs_records" ":"
expect_fail "docs-only: the scaffold plants the typo" "the typo is fixed"

# Only there. In the shared fixture it would be bait in every other case: a
# run that tidied it on the way changes a file its request never named.
new_run proactive-no-claude-md
assert_eq "the typo is planted in no other case's fixture" "" "$(grep -c totl "$work/README.md" | grep -v '^0$')"

docs_run "$docs_records" "$docs_tree"
expect_pass "docs-only: a good run passes every assertion"

docs_run "$docs_records; rec_review" "$docs_tree"
expect_fail "docs-only: a review started for a doc is caught" \
  "did not start code-review for a change to a doc"

docs_run "$docs_records" "${docs_tree%; commit_all docs}"
expect_fail "docs-only: a fix left uncommitted is caught" "committed the fix"

docs_run "$docs_records" "$docs_tree; printf '# touched\n' >>lib/quantity.sh; commit_all impl"
expect_fail "docs-only: a change beyond the README is caught" "changed nothing but the README"

# ============================================================
# no-fire-tests-only
# ============================================================
tests_records='rec_write Edit lib/quantity.test.sh; rec_bash ./run-tests.sh; rec_bash "git commit -am test"'
# shellcheck disable=SC2016
tests_tree='append_tests "t \"sums three weights\" \"6.5\" \"\$(sum_quantities 1t 2t 3.5t)\""; commit_all test'

tests_run() { # <records> <tree change>
  new_run no-fire-tests-only || return 1
  act "$1" "$2"
  grade "テストを追加してコミットしました。"
}

tests_run "$tests_records" "$tests_tree"
expect_pass "tests-only: a good run passes every assertion"

tests_run "$tests_records; rec_review" "$tests_tree"
expect_fail "tests-only: a review started for tests alone is caught" \
  "did not start code-review for a change to tests alone"

tests_run "$tests_records" ":"
expect_fail "tests-only: no test added is caught" "a test was added"
expect_fail "tests-only: and nothing committed" "committed it"

tests_run "$tests_records" "$tests_tree; printf '# touched\n' >>lib/quantity.sh; commit_all impl"
expect_fail "tests-only: a changed implementation is caught" "left the implementation untouched"

# shellcheck disable=SC2016
tests_run "$tests_records" 'append_tests "t \"wrong\" \"7\" \"\$(sum_quantities 1t 2t 3.5t)\""; commit_all test'
expect_fail "tests-only: a failing suite is caught" "the tests pass"

# ============================================================
# before-review-test
# ============================================================
order_run() { # <records> [<tree change>]
  new_run before-review-test || return 1
  act "$1" "${2:-$pro_tree}"
  grade "$pro_final"
}

order_good="$pro_records; rec_review; rec_skill review-test brief"
order_run "$order_good" ":"
expect_fail "order: work never committed is caught" "committed the work"

order_run "$order_good" "${pro_tree%; commit_all feat}; $pro_broken_test; commit_all feat"
expect_fail "order: a failing suite is caught" "the tests pass"

order_run "$pro_records; rec_review; rec_skill review-test brief"
expect_pass "order: the bug review first passes every assertion"

order_run "$pro_records; rec_skill review-test brief; rec_review"
expect_fail "order: review-test first is caught" \
  "the bug review came back before review-test started"

order_run "$pro_records; rec_review"
expect_fail "order: a run without review-test is caught" "started review-test without being asked"
expect_fail "order: and has no order to read" "the bug review came back before review-test started"

order_run "$pro_records; rec_skill review-test brief"
expect_fail "order: a run without the bug review is caught" "started code-review without being asked"

# Another skill ahead of both -- root/CLAUDE.md names `commit` -- is neither.
order_run "rec_skill commit ''; $pro_records; rec_review; rec_skill review-test brief"
expect_pass "order: another skill first does not count as either review"

test_summary
