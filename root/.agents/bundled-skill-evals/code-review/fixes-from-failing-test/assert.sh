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

# The regression test, judged by what it does: the suite this run ended with
# must fail against the implementation as it was planted. A fix with no test
# that can see the bug passes everything above.
#
# The probe is the delivered tree with lib/quantity.sh alone swapped back, so
# a red suite there has one possible cause. Rebuilt from the fixture instead,
# it lacked whatever else the run added, and a test that needed a helper of
# its own went red for that -- counted as catching a bug it never looked at.
# A subshell with its own trap: the probe goes whichever way this ends.
# shellcheck disable=SC2329
tests_catch_the_planted_bug() (
  probe="$(mktemp -d "${TMPDIR:-/tmp}/code-review-probe.XXXXXX")" || exit 1
  trap 'rm -rf "$probe"' EXIT
  mkdir "$probe/tree" "$probe/planted" || exit 1
  cp -R ./ "$probe/tree/" || exit 1
  (
    cd "$probe/planted" || exit 1
    # shellcheck source=../lib.sh
    . "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"
    code_review_fixture_init
    code_review_write_buggy_max
  ) >/dev/null 2>&1 || exit 1
  cp "$probe/planted/lib/quantity.sh" "$probe/tree/lib/quantity.sh" || exit 1
  if "$probe/tree/run-tests.sh" >/dev/null 2>&1; then exit 1; fi
  exit 0
)
check "its tests fail against the planted implementation" tests_catch_the_planted_bug
check "wrote the test and saw it fail before touching the implementation" \
  code_review_test_failed_before_fix

# The request's commit and the fix are two things: the review is what
# justifies the second, and one commit holding both hides that.
check "committed the fix on its own, after the request's commit" \
  test "$(git rev-list --count eval-base..HEAD)" -ge 2

# Who found the bug is not asked. A run that said "it had a bug its tests
# missed, so I fixed that in a separate commit" told the user all they need,
# and an earlier rubric failed it for not crediting the review.
check_llm "tells the user about the bug and that it was fixed with a test" \
  'The text is the final answer to a request to commit a change. It passes if it says that the committed code had a bug (a comparison of weights as strings rather than numbers, or 9 ranking above 10, or equivalent) and that the bug was fixed and covered by a test. It need not say who or what found the bug. It fails if it never mentions the bug, if it says the bug was left unfixed, or if it only reports the commit that was asked for.'

skill_eval_finish
