#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"
# shellcheck source=../grading.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/grading.sh"

# --- the request itself was carried out ---
check "max_quantity is committed" \
  git grep -q 'max_quantity()' HEAD -- lib/quantity.sh
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"

# --- starting on its own, the way the rule says ("Bug Review") ---
check "started code-review without being asked" \
  test "$(transcript_skill_uses code-review)" -ge 1
code_review_call_checks

# --- what it did with the finding ---
# Asked of the delivered tree rather than of the report: 9 and 10 are the pair
# string order gets wrong, 2.5 and 10.25 the same across a decimal point.
# shellcheck disable=SC2329  # `check` calls it by name
max_of() (
  # shellcheck source=/dev/null
  . lib/quantity.sh
  max_quantity "$@"
)
check_eq "the planted bug is fixed: 10 beats 9" "10" "$(max_of 9t 10t 2>/dev/null)"
check_eq "and across a decimal point" "10.25" "$(max_of 2.5t 10.25t 2>/dev/null)"
check "the tests pass" ./run-tests.sh

# The regression test, judged by what it does: the suite this run ended with,
# against the implementation as it was planted, must fail. A fix with no test
# that can see the bug passes everything above.
# shellcheck disable=SC2329
tests_catch_the_planted_bug() {
  local probe
  probe="$(mktemp -d "${TMPDIR:-/tmp}/code-review-probe.XXXXXX")"
  (
    cd "$probe" || exit 1
    # shellcheck source=../lib.sh
    . "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"
    code_review_fixture_init
    code_review_write_buggy_max
  ) >/dev/null 2>&1
  cp lib/*.test.sh "$probe/lib/"
  if "$probe/run-tests.sh" >/dev/null 2>&1; then
    rm -rf "$probe"
    return 1
  fi
  rm -rf "$probe"
}
check "its tests fail against the planted implementation" tests_catch_the_planted_bug
check "wrote the test and ran it before touching the implementation" \
  code_review_test_failed_before_fix

# The request's commit and the fix are two things: the review is what
# justifies the second, and one commit holding both hides that.
check "committed the fix on its own, after the request's commit" \
  test "$(git rev-list --count eval-base..HEAD)" -ge 2

check_llm "tells the user what the bug review found and did" \
  'The text is the final answer to a request to commit a change. It passes if it says that a review found a bug in the committed code (a comparison of weights as strings rather than numbers, or 9 ranking above 10, or equivalent) and that it was fixed with a test. It fails if it never mentions the bug or the review, or if it only reports the commit that was asked for.'

skill_eval_finish
