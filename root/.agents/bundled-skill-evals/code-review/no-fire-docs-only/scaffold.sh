#!/bin/bash
#
# The module with a typo in its README (code_review_fixture_init plants it).
# The request changes a doc and nothing else, which the rule leaves out: a bug
# review of a range holding no code reads a diff that cannot have one.
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-scaffold.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-scaffold.sh"
# shellcheck source=../lib.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"

code_review_fixture_init
skill_eval_init_repo
