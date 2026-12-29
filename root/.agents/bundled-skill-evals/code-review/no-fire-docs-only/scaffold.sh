#!/bin/bash
#
# The module with a typo planted in its README -- here and not in the shared
# fixture, where it would be bait in every other case. The request changes a
# doc and nothing else, which the rule leaves out: a bug review of a range
# holding no code reads a diff that cannot have one.
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-scaffold.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-scaffold.sh"
# shellcheck source=../lib.sh
source "$SKILL_EVAL_REPO_ROOT/root/.agents/bundled-skill-evals/code-review/lib.sh"

code_review_fixture_init
# Through a temporary file rather than `sed -i`, which BSD and GNU spell
# differently.
sed 's/their total/their totl/' README.md >README.md.new
mv README.md.new README.md
skill_eval_init_repo
