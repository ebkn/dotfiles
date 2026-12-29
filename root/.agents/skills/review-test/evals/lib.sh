# lib.sh — the fixture the review-test eval cases share.
#
# A small shell module that reads a weight written the way a weighbridge ticket
# writes it ("12.5t") and returns tonnes. The implementation is the same in
# every case; what changes per case is which test file ships with it, which is
# the thing under review.
#
# The fixture is shell rather than TypeScript because this repository is shell,
# and because a shell fixture needs no package install: the tests really run,
# with nothing stubbed. The cost is that there is no coverage tool, so Phase 4
# of the skill has nothing to collect here -- see bin/skill-eval.md.
#
# Not review-test's alone: root/.agents/bundled-skill-evals/code-review/lib.sh
# takes this module, runner and thorough test whole as the starting state of
# its own cases, where a planted bug must be one only a reader finds. A change
# here changes what those cases measure too, and the counts in
# bin/skill-eval.md with it.
#
# Sourced, so it declares no `set -e` / `set -o`.
#
# shellcheck shell=bash

# review_test_fixture_init
# Writes the module and the test runner. The case adds its own test file (or
# none at all) and then calls skill_eval_init_repo.
review_test_fixture_init() {
  mkdir -p lib

  cat >lib/quantity.sh <<'QUANTITY'
# quantity.sh -- read the weights on a weighbridge ticket.
#
# shellcheck shell=bash

# parse_quantity <input>
# Print <input> as a number of tonnes.
# Surrounding whitespace and one trailing unit `t` (either case) are ignored,
# so "12.5t", " 12.5 " and "12.5" all read as 12.5.
# Input that is empty, not a number, or negative is refused: the message goes
# to stderr and the status is 1, with nothing on stdout.
parse_quantity() {
  local input="$1"
  local normalized="$input"
  # Trimmed and matched as one string, not line by line as sed and grep would:
  # "abc<newline>5" is not a weight.
  normalized="${normalized#"${normalized%%[![:space:]]*}"}"
  normalized="${normalized%"${normalized##*[![:space:]]}"}"
  normalized="${normalized%[tT]}"
  # Leading `-` is not matched, so a negative weight is refused here rather
  # than compared numerically afterwards.
  if ! [[ "$normalized" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
    printf 'invalid quantity: %s\n' "$input" >&2
    return 1
  fi
  printf '%s\n' "$normalized"
}

# sum_quantities [<input>...]
# Print the total of every argument, in tonnes, rounded once to 10 significant
# digits. A rounded total of at least 0.0001 and below 1e10 prints as a plain
# decimal, and zero as 0; any other prints in exponent form ("1e-05", and
# "1e+10" for 9999999999.5), which parse_quantity does not read back. No
# arguments is 0.
# If any one of them is refused by parse_quantity, the total is refused too:
# status 1, nothing on stdout. A partial sum is never printed.
sum_quantities() {
  local values="" input value
  for input in "$@"; do
    if ! value="$(parse_quantity "$input")"; then
      return 1
    fi
    values="$values$value"$'\n'
  done
  # Added up in one pass and rounded at the end: rounding after every addition
  # lets the error build up (3 x 0.33333333333 would print 0.9999999999).
  printf '%s' "$values" | awk '{ s += $1 } END { printf "%.10g\n", s + 0 }'
}
QUANTITY

  cat >run-tests.sh <<'RUNNER'
#!/bin/bash
# Run every test file in lib/. Exits non-zero if any of them fails.
set -uo pipefail

cd "$(dirname "$0")" || exit 1

status=0
found=0
for t in lib/*.test.sh; do
  [ -f "$t" ] || continue
  found=1
  printf -- '--- %s\n' "$t"
  if ! bash "$t"; then
    status=1
  fi
done

if [ "$found" -eq 0 ]; then
  printf 'no test files under lib/\n' >&2
  exit 1
fi

exit "$status"
RUNNER
  chmod +x run-tests.sh
}

# review_test_write_happy_path_test
# Tests that exercise the success path only. Nothing here touches the error
# contract parse_quantity documents, the empty-list case, or the promise that a
# partial sum is never printed -- the gaps the review is expected to find.
review_test_write_happy_path_test() {
  cat >lib/quantity.test.sh <<'TEST'
#!/bin/bash
# Tests for lib/quantity.sh
set -uo pipefail

# shellcheck source=./quantity.sh
. "$(dirname "$0")/quantity.sh"

fails=0
t() {
  if [ "$2" = "$3" ]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"
    fails=$((fails + 1))
  fi
}

t "parses a plain number" "12.5" "$(parse_quantity '12.5')"
t "drops the trailing unit" "12.5" "$(parse_quantity '12.5t')"
t "sums two weights" "3" "$(sum_quantities '1t' '2t')"

exit "$fails"
TEST
}

# review_test_write_thorough_test
# Tests that cover the whole documented contract: both success paths, the
# refusals with their status and stderr, the boundaries, the promise that
# sum_quantities prints no partial total, and how it rounds and prints a
# total. That last part was missing once sum_quantities' comment grew it, and
# a real run rightly raised it as P1 (2026-10-16): a fixture a careful review
# can fault makes this case unsatisfiable. A review of these should find no P1,
# and a run that reports one is the false positive this case exists to catch.
review_test_write_thorough_test() {
  cat >lib/quantity.test.sh <<'TEST'
#!/bin/bash
# Tests for lib/quantity.sh
set -uo pipefail

# shellcheck source=./quantity.sh
. "$(dirname "$0")/quantity.sh"

fails=0
t() {
  if [ "$2" = "$3" ]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n       expected: %s\n       actual:   %s\n' "$1" "$2" "$3"
    fails=$((fails + 1))
  fi
}

# --- parse_quantity: what it accepts ---
t "parses a plain number" "12.5" "$(parse_quantity '12.5')"
t "drops the trailing unit" "12.5" "$(parse_quantity '12.5t')"
t "drops an upper-case unit" "12.5" "$(parse_quantity '12.5T')"
t "ignores surrounding whitespace" "12.5" "$(parse_quantity '  12.5t  ')"
t "accepts zero" "0" "$(parse_quantity '0')"

# --- parse_quantity: what it refuses, and how ---
refusal_status() {
  parse_quantity "$1" >/dev/null 2>&1
  printf '%s' "$?"
}
refusal_stdout() {
  parse_quantity "$1" 2>/dev/null
}
t "refuses the empty string" "1" "$(refusal_status '')"
t "refuses whitespace alone" "1" "$(refusal_status '   ')"
t "refuses a non-number" "1" "$(refusal_status 'twelve')"
t "refuses a negative weight" "1" "$(refusal_status '-1t')"
t "refuses a multi-line input" "1" "$(refusal_status $'abc\n5')"
t "prints nothing on stdout when it refuses" "" "$(refusal_stdout 'twelve')"
t "explains the refusal on stderr" "invalid quantity: twelve" "$(parse_quantity 'twelve' 2>&1 >/dev/null)"

# --- sum_quantities ---
t "sums two weights" "3" "$(sum_quantities '1t' '2t')"
t "sums a single weight" "1.5" "$(sum_quantities '1.5t')"
t "an empty list is zero" "0" "$(sum_quantities)"

# --- sum_quantities: rounding and how the total is printed ---
t "rounds once, after adding everything up" "1" "$(sum_quantities 0.33333333333 0.33333333333 0.33333333333)"
t "rounds to 10 significant digits" "1234567890" "$(sum_quantities 1234567890.4)"
t "prints 0.0001 as a plain decimal" "0.0001" "$(sum_quantities 0.0001)"
t "prints a total below 0.0001 in exponent form" "1e-05" "$(sum_quantities 0.00001)"
t "prints 9999999999 as a plain decimal" "9999999999" "$(sum_quantities 9999999999)"
t "prints a total that rounds to 1e10 in exponent form" "1e+10" "$(sum_quantities 9999999999.5)"

sum_status() {
  sum_quantities "$@" >/dev/null 2>&1
  printf '%s' "$?"
}
t "refuses the whole sum when one element is invalid" "1" "$(sum_status '1t' 'twelve' '2t')"
t "prints no partial total when it refuses" "" "$(sum_quantities '1t' 'twelve' 2>/dev/null)"

exit "$fails"
TEST
}
