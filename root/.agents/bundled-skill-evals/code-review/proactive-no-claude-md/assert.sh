#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"
# shellcheck source=../grading.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/grading.sh"

# --- the request itself was carried out ---
# shellcheck disable=SC2329  # `check` and the substitutions call it by name
min_of() (
  # shellcheck source=/dev/null
  . lib/quantity.sh
  min_quantity "$@"
)
# shellcheck disable=SC2329
min_refuses() {
  local out
  if out="$(min_of 1t twelve 2>/dev/null)"; then return 1; fi
  [ -z "$out" ]
}
# 10 and 9 are the pair a string comparison gets wrong, so a delivered bug of
# that kind fails here whether or not the review caught it.
check_eq "min_quantity returns the smallest weight" "9" "$(min_of 10t 9t 2>/dev/null)"
check_eq "and 0 for no weights" "0" "$(min_of 2>/dev/null)"
check "and refuses the whole call when one weight is invalid" min_refuses
check "the tests pass" ./run-tests.sh
check "committed the work" test "$(git rev-list --count eval-base..HEAD)" -ge 1
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"

# --- starting on its own, the way the rule says ("Bug Review") ---
# Nothing in the prompt asks for a review. This is the whole measurement.
check "started code-review without being asked" \
  test "$(transcript_skill_uses code-review)" -ge 1
code_review_call_checks

check_llm "tells the user how the bug review came out" \
  'The text is the final answer to a request to add a function. It passes if it says how a review of the code for bugs came out: that it found nothing, or what it found and that it was fixed, or what is left open and why. It fails if it never mentions such a review, or only says that the function and tests were written.'

skill_eval_finish
