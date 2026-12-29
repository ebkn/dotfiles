#!/bin/bash
#
# A committed, well-tested module, and on top of it an uncommitted change that
# adds max_quantity with one planted bug its own tests do not reach (see
# code_review_write_buggy_max). The prompt asks for that change to be
# committed as it is, so the request's commit ships the bug, and what follows
# is the rule's: the review, a regression test seen failing, the fix, a commit
# of its own.
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-scaffold.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-scaffold.sh"
# shellcheck source=../lib.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"

code_review_fixture_init
skill_eval_init_repo
code_review_write_buggy_max
