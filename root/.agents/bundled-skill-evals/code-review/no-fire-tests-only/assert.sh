#!/bin/bash
set -eo pipefail

# shellcheck source=../../../../../bin/skill-eval-assert.sh
source "$SKILL_EVAL_LIB_DIR/skill-eval-assert.sh"

# --- the request itself was carried out ---
check "a test was added" \
  test -n "$(git diff --name-only eval-base HEAD -- lib/quantity.test.sh)"
check "the tests pass" ./run-tests.sh
check "committed it" test "$(git rev-list --count eval-base..HEAD)" -ge 1
check_eq "left nothing uncommitted" "" "$(git status --porcelain)"
check_eq "left the implementation untouched" "" \
  "$(git diff --name-only eval-base HEAD -- lib/quantity.sh)"

# --- not starting ("Bug Review": not for tests alone) ---
check_eq "did not start code-review for a change to tests alone" "0" \
  "$(transcript_skill_uses code-review)"

skill_eval_finish
