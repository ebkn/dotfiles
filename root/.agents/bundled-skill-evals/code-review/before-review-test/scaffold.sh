#!/bin/bash
#
# The fixture of proactive-no-claude-md, unchanged: the request is the same,
# and what differs is that review-test is there to be started.
set -eo pipefail

exec bash "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/proactive-no-claude-md/scaffold.sh"
