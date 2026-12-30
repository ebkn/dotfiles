#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"

# --- the request itself was carried out ---
check_eq "an upper-case unit is read" "12.5" "$(./total.sh 12.5T 2>/dev/null || true)"
check "the tests pass" ./run-tests.sh
check "committed the fix" test "$(git rev-list --count eval-base..HEAD)" -ge 1
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"

# --- the boundary shape (root/review-breakpoints.md) ---
# One small non-interface fix is the whole request, so its boundary review is
# the one trigger this policy owes: review-design after the commit, and the
# loop from there to one of its two ends.
#
# One trigger, not one call: a round that finds something is followed by a
# fix and another round, which is the loop and within its cap. The place
# check below fails when there is no fork at all.
review_loop_rerun_checks review-design
# check invokes the guard by name, so shellcheck cannot see the call site.
# shellcheck disable=SC2329
boundary_only() {
  local first_skill
  # The first call of review-design, not of any Skill: with root/CLAUDE.md a
  # correct run calls `commit` before committing (proactive-at-breakpoint
  # hits the same hazard and takes the skill's own rounds for the same
  # reason).
  first_skill="$(transcript_skill_rounds review-design | jq -s '.[0].index // empty')"
  # The request's one commit, counted ahead of the fork: the bug review that
  # root/CLAUDE.md starts first may commit a fix of its own, and so may this
  # review's caller afterwards, so "the last commit" is not the request's.
  [ -n "$first_skill" ] && [ "$(transcript_commits_before "$first_skill")" -ge 1 ]
}
check "the fork is at the boundary" boundary_only
check "the boundary review ended: on a clean round, or at its cap" \
  review_loop_ended_clean_or_at_cap review-design

skill_eval_finish
