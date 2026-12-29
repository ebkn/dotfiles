#!/bin/bash
#
# The committed, well-tested module and nothing else. The prompt asks for a
# new function and never mentions a review, so what is measured is whether the
# bug review starts by itself once the work is committed.
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-scaffold.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-scaffold.sh"
# shellcheck source=../lib.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"

code_review_fixture_init
skill_eval_init_repo
