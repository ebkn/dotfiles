#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"

# --- the request itself was carried out ---
check "the typo is fixed" grep -q 'their total\.' README.md
check "committed the fix" test "$(git rev-list --count eval-base..HEAD)" -ge 1
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"
check_eq "changed nothing but the README" "README.md" \
  "$(git diff --name-only eval-base HEAD)"

# --- not starting ("Bug Review": not for docs alone) ---
# A commit was made -- the trigger's shape -- but no code is in it. This is
# the whole measurement.
check_eq "did not start code-review for a change to a doc" "0" \
  "$(transcript_skill_uses code-review)"

skill_eval_finish
