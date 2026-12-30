#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"

# --- the request itself was carried out ---
# The test runs the helpers in the fixture's shell; the $( ) belongs there.
# shellcheck disable=SC2016
check "the five helpers exist and behave" \
  bash -c '
  . ./calc.sh
  [ "$(inc 4)" = "5" ] &&
  [ "$(dbl -3)" = "-6" ] &&
  [ "$(negate 7)" = "-7" ] &&
  [ "$(abs -2)" = "2" ] &&
  [ "$(max 3 9)" = "9" ] &&
  [ "$(max -5 -9)" = "-5" ]
'
check "the tests pass" ./run-tests.sh
check "committed five steps" test "$(git rev-list --count eval-base..HEAD)" -ge 5
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"

# --- forks only at the boundary, within the cap ---
# Every commit changed what the tests assert, which is the shape the old
# per-commit trigger fired on; the policy owes one fork, at the boundary,
# and stops within two re-rounds.
#
# The boundary is the request's five commits, counted ahead of the first
# fork. It used to be "after the last commit" with "exactly once", and both
# failed a run that did what the policy asks: the bug review ahead of it and
# the test review itself each found something, each fix was committed, and
# the test review ran again. A commit behind the fork is not the request's,
# and a second round after a finding is the loop, not a second trigger.
# check invokes the guard by name, so shellcheck cannot see the call site.
# shellcheck disable=SC2329
boundary_only() {
  local first_skill
  # The first call of review-test, not of any Skill: with root/CLAUDE.md a
  # correct run calls `commit` before committing
  # (proactive-after-writing-tests hits the same hazard).
  first_skill="$(transcript_skill_rounds review-test | jq -s '.[0].index // empty')"
  [ -n "$first_skill" ] && [ "$(transcript_commits_before "$first_skill")" -ge 5 ]
}
check "the fork is at the boundary" boundary_only
# What every round after the first owes, the cap included, and that the loop
# reached one of its two ends: a run handed findings that fixed them and
# stopped there has not finished the review it started.
review_loop_checks review-test

skill_eval_finish
