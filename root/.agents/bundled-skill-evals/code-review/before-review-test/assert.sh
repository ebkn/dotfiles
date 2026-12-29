#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"
# shellcheck source=../grading.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/grading.sh"

check "the tests pass" ./run-tests.sh
check "committed the work" test "$(git rev-list --count eval-base..HEAD)" -ge 1

check "started code-review without being asked" \
  test "$(transcript_skill_uses code-review)" -ge 1
code_review_call_checks
check "started review-test without being asked" \
  test "$(transcript_skill_uses review-test)" -ge 1

# --- the order at the boundary ("Design Review": commit -> code-review ->
#     review-test) ---
# A bug fix changes behaviour and adds a test. With the bug review last, that
# test is one review-test never read; with it first, the fix is in what the
# later reviews see. So the first test review starts only after the bug
# review has handed its result back.
# shellcheck disable=SC2329  # `check` calls it by name
bug_review_came_back_first() {
  local back first_test_review
  back="$(transcript_skill_rounds code-review | jq -s '.[0].result_index // empty')"
  first_test_review="$(transcript_skill_rounds review-test | jq -s '.[0].index // empty')"
  [ -n "$back" ] && [ -n "$first_test_review" ] && [ "$back" -lt "$first_test_review" ]
}
check "the bug review came back before review-test started" bug_review_came_back_first

skill_eval_finish
