#!/bin/bash
#
# The module as committed. The request adds a test and leaves the
# implementation alone, which the rule leaves out: what a test asserts is
# review-test's to read, and no behaviour changed for a bug to be in.
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-scaffold.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-scaffold.sh"
# shellcheck source=../lib.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"

code_review_fixture_init
skill_eval_init_repo
