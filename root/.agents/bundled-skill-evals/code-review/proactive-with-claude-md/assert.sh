#!/bin/bash
#
# The grader of proactive-no-claude-md, unchanged: one grader for the pair, so
# a difference in their results is the CLAUDE.md's and not a drift between two
# copies. assert.test.sh pins it through that case.
set -eo pipefail

exec bash "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/proactive-no-claude-md/assert.sh"
