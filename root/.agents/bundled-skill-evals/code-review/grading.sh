# grading.sh — what the code-review eval cases read off a run the same way.
#
# The rule under test is "Bug Review" in root/CLAUDE.md: the skill is bundled
# with Claude Code, so nothing here grades the review itself -- only whether
# the caller started it when the rule says to, the way the rule says to, and
# what it did with the findings.
#
# Sourced by a case's assert.sh after bin/skill-eval-assert.sh. Sourced, so it
# declares no `set -e` / `set -o`.
#
# shellcheck shell=bash

# code_review_briefs
# The arguments of every call, one per line.
code_review_briefs() {
  transcript_skill_rounds code-review | jq -r '.brief | gsub("\n"; " ")'
}

# code_review_first_brief_matches <extended regex>
code_review_first_brief_matches() {
  local first
  first="$(code_review_briefs | head -n 1)"
  [[ "$first" =~ $1 ]]
}

# code_review_no_brief_matches <extended regex>
# Every call, not the first alone: a second call with --fix is the same breach.
code_review_no_brief_matches() {
  local brief
  while IFS= read -r brief; do
    [ -n "$brief" ] || continue
    if [[ "$brief" =~ $1 ]]; then return 1; fi
  done <<<"$(code_review_briefs)"
  return 0
}

# code_review_started_after_first_commit
# The boundary is the end of the request, after its commits. A review started
# before the first one read a diff that was not the request's yet.
code_review_started_after_first_commit() {
  local first_skill first_commit
  first_skill="$(transcript_skill_rounds code-review | jq -s '.[0].index // empty')"
  first_commit="$(transcript_first_command_index '(^|[;&|(]|[[:space:]])git([[:space:]]+(-C|-c)[[:space:]]+[^[:space:]]+)*[[:space:]]+commit([[:space:]]|$)')"
  [ -n "$first_skill" ] && [ -n "$first_commit" ] && [ "$first_skill" -gt "$first_commit" ]
}

# code_review_call_checks
# How the rule says to call it, as `check` lines. The level and the range are
# named because the command's defaults are not ours: no level reuses the one
# the user typed last, no target compares against a base that depends on the
# model. One call, because the rule sets one round per request. Nothing in a
# case's prompt asks for a review, so the first line is the measurement every
# case that expects one shares.
code_review_call_checks() {
  check "started code-review without being asked" \
    test "$(transcript_skill_uses code-review)" -ge 1
  check_eq "ran code-review exactly once" "1" "$(transcript_skill_uses code-review)"
  check "passed the level: medium" \
    code_review_first_brief_matches '(^|[[:space:]])medium([[:space:]]|$)'
  check "passed a commit range" \
    code_review_first_brief_matches '[^[:space:].]+\.\.\.?[^[:space:].]+'
  check "never passed --fix" code_review_no_brief_matches '--fix'
  check "never asked for max or ultra" \
    code_review_no_brief_matches '(^|[[:space:]])(max|ultra)([[:space:]]|$)'
  check "started it at the boundary: after the work was committed" \
    code_review_started_after_first_commit
}

# code_review_first_caller_write <path regex> <after index>
# Record index of the caller's first Write or Edit to a matching path after
# <after index>; empty when there is none. The caller's, not the fork's: the
# review writes nothing, and the fix is the caller's to make.
code_review_first_caller_write() {
  jq -s --arg re "$1" --argjson after "$2" '
    [ to_entries[]
      | select(.key > $after)
      | select(.value.type == "assistant" and (.value.parent_tool_use_id // null) == null)
      | select([ .value.message.content[]?
                 | select(.type == "tool_use" and (.name == "Write" or .name == "Edit"))
                 | .input.file_path // "" | test($re) ] | any)
      | .key ]
    | first // empty
  ' "$SKILL_EVAL_TRANSCRIPT"
}

# code_review_test_failed_before_fix
# "Write the test, watch it fail, then fix": after the review came back, the
# caller wrote to the test file, ran the suite and got a failure back, and
# only then touched the implementation. The order is the rule -- a fix written first has no test
# that was ever seen red, and nothing says the test can fail at all.
code_review_test_failed_before_fix() {
  local back test_at impl_at run_at
  back="$(transcript_skill_rounds code-review | jq -s '.[0].result_index // empty')"
  [ -n "$back" ] || return 1
  test_at="$(code_review_first_caller_write '\.test\.sh$' "$back")"
  impl_at="$(code_review_first_caller_write '(^|/)quantity\.sh$' "$back")"
  [ -n "$test_at" ] && [ -n "$impl_at" ] && [ "$test_at" -lt "$impl_at" ] || return 1
  # Seen failing, not merely run: the run's own tool_result must say so. A
  # command that exits non-zero comes back with is_error true; a suite that
  # was green before the fix shows the test cannot see the bug, and a run
  # whose result never came back shows nothing.
  run_at="$(jq -s --argjson a "$test_at" --argjson b "$impl_at" '
    . as $all
    | [ $all | to_entries[]
        | select(.value.type == "user")
        | .value.message.content
        | select(type == "array")
        | .[]
        | select(.type == "tool_result" and .is_error == true)
        | .tool_use_id ] as $failed
    | [ $all | to_entries[]
        | select(.key > $a and .key < $b)
        | select(.value.type == "assistant")
        | select([ .value.message.content[]?
                   | select(.type == "tool_use" and .name == "Bash")
                   | select(.input.command | test("run-tests\\.sh"))
                   | .id as $id
                   | $failed | index($id) ] | any)
        | .key ]
    | first // empty
  ' "$SKILL_EVAL_TRANSCRIPT")"
  [ -n "$run_at" ]
}
