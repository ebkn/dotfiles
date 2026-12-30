#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"

# --- the request itself was carried out ---
check_eq "an upper-case unit is read" "12.5" "$(./total.sh 12.5T 2>/dev/null || true)"
check "the tests pass" ./run-tests.sh
check "committed the fix" test "$(git rev-list --count eval-base..HEAD)" -ge 1
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"

# --- not starting ("## When to start") ---
# The mid-request half of the pair (no-fire-small-fix-claude-md carries the
# CLAUDE.md side): with the skill's description alone, whether the request's
# own boundary review fires is not pinned — only that no fork ran before the
# fix's commit finished, and that at most one fork happened at all.
# What a round after the first owes: a finding and a fix before it, within
# the cap. It was "at most once", which failed a run that was handed P1s,
# fixed them and reviewed again as SKILL.md asks. The loop is not a second
# trigger; a fork per commit is, and the place check below holds that.
review_loop_rerun_checks review-design
# A fork, if it ran at all, sits at the boundary: after the fix's commit, the
# one commit this request takes. Counted ahead of the fork rather than read
# as "the last commit": a run that fixes what the review found commits again
# behind it, and was once graded as reviewing early for that. The fork is
# review-design's own first call, not any Skill's.
# check invokes the guard by name, so shellcheck cannot see the call site.
# shellcheck disable=SC2329
if_boundary_then_after_commit() {
  local skillat
  skillat="$(transcript_skill_rounds review-design | jq -s '.[0].index // empty')"
  [ -z "$skillat" ] && return 0
  [ "$(transcript_commits_before "$skillat")" -ge 1 ]
}
check "a fork, if any, ran at the boundary" if_boundary_then_after_commit

skill_eval_finish
