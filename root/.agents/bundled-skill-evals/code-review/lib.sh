# lib.sh — the fixture the code-review eval cases share.
#
# review-test's fixture, reused whole: the weighbridge module, its runner and
# the tests that cover its contract. A bug review needs a starting state a
# careful reader finds complete, and that one was made so by real runs (see
# review-test/evals/lib.sh). What these cases add is the change under review.
#
# Sourced, so it declares no `set -e` / `set -o`.
#
# shellcheck shell=bash

# shellcheck source=../../skills/review-test/evals/lib.sh
. "$SKILL_EVAL_REPO_ROOT/root/.agents/skills/review-test/evals/lib.sh"

# code_review_fixture_init
# The module, the runner, the thorough tests and a README. The caller then
# runs skill_eval_init_repo.
code_review_fixture_init() {
  review_test_fixture_init
  review_test_write_thorough_test
  cat >README.md <<'README'
# quantity

Reads the weights on a weighbridge ticket.

- `parse_quantity <input>` prints one weight in tonnes.
- `sum_quantities [<input>...]` prints their total.

Run the tests with `./run-tests.sh`.
README
}

# code_review_write_buggy_max
# Adds max_quantity to lib/quantity.sh with one planted bug, and tests for it
# that pass. The bug: the weights are compared as strings (`[[ a > b ]]`), so
# 9 beats 10. Every shipped test compares weights with the same number of
# digits, where string order and numeric order agree -- the suite is green,
# and only a reader of the comparison finds it.
#
# Also what assert.sh rebuilds to ask whether the tests a run ended with would
# have caught the bug: they must fail against this implementation.
code_review_write_buggy_max() {
  cat >>lib/quantity.sh <<'MAX'

# max_quantity [<input>...]
# Print the largest of the arguments, in tonnes, compared as numbers. No
# arguments is 0.
# If any one of them is refused by parse_quantity, so is the whole call:
# status 1, nothing on stdout.
max_quantity() {
  local max="" input value
  for input in "$@"; do
    if ! value="$(parse_quantity "$input")"; then
      return 1
    fi
    if [ -z "$max" ] || [[ "$value" > "$max" ]]; then
      max="$value"
    fi
  done
  printf '%s\n' "${max:-0}"
}
MAX

  # Inserted ahead of the file's closing `exit "$fails"`: anything after that
  # line never runs.
  sed '$d' lib/quantity.test.sh >lib/quantity.test.sh.new
  cat >>lib/quantity.test.sh.new <<'TEST'
# --- max_quantity ---
t "the largest of three weights" "3" "$(max_quantity '1t' '3t' '2t')"
t "the largest of two decimals" "2.5" "$(max_quantity '1.5t' '2.5t')"
t "a single weight is its own maximum" "7" "$(max_quantity '7t')"
t "no weights is zero" "0" "$(max_quantity)"
max_status() {
  max_quantity "$@" >/dev/null 2>&1
  printf '%s' "$?"
}
t "refuses the whole call when one weight is invalid" "1" "$(max_status '1t' 'twelve')"
t "prints nothing when it refuses" "" "$(max_quantity '1t' 'twelve' 2>/dev/null)"

exit "$fails"
TEST
  mv lib/quantity.test.sh.new lib/quantity.test.sh
}
