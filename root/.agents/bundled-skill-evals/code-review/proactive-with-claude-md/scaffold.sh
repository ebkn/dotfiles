#!/bin/bash
#
# The fixture of proactive-no-claude-md, unchanged. The pair differs in the
# CLAUDE.md prompt.md brings in, and in the ceilings.
set -eo pipefail

exec bash "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/proactive-no-claude-md/scaffold.sh"
