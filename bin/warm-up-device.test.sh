#!/bin/bash
#
# warm-up-device.test.sh
#
# The contract (bin/warm-up-device.md): the number of workers asked for are started
# -- by argument, by WARM_UP_DEVICE_CORES, or the default -- and every one of them is gone
# once the command ends, however it ends: a signal, the time limit, the
# machine going onto battery, or the command itself being killed outright.
# It refuses to start on battery power unless --battery is given, and refuses
# a core count or duration it cannot honour before starting anything.
#
# pmset and getconf are stubs: CI is Linux and has no pmset, and the CPU count
# must not depend on the runner. The pmset stub reads the power source from a
# file, so a case can pull the plug while the command runs.
#
# Workers are found as the command's child processes other than its `sleep`.
# That they are *busy* is not asserted: CPU use over a few milliseconds is
# not a stable observable.

set -u

. "$(dirname "$0")/test-lib.sh" || exit 2

SCRIPT="$(cd "$(dirname "$0")" && pwd)/warm-up-device"

test_tmpdir
DIR=$TEST_TMPDIR
mkdir -p "$DIR/stub"
cat >"$DIR/stub/pmset" <<'STUB'
#!/bin/sh
read -r source <"$POWER_FILE" || exit 1
case "$source" in
  broken) exit 1 ;;
esac
printf "Now drawing from '%s'\n -InternalBattery-0 (id=1)\t80%%; present: true\n" "$source"
STUB
cat >"$DIR/stub/getconf" <<'STUB'
#!/bin/sh
echo 8
STUB
chmod +x "$DIR/stub/pmset" "$DIR/stub/getconf"

export POWER_FILE="$DIR/power"
export WARM_UP_DEVICE_POLL=0.05
PATH="$DIR/stub:$PATH"
unset WARM_UP_DEVICE_CORES

# Replaced in one rename, not rewritten in place: `>` truncates before it
# writes, and a pmset poll landing between the two read an empty file, failed,
# and made the script die mid-case now and then on a loaded runner.
# shellcheck disable=SC2329 # called from the cases below
power() { printf '%s\n' "$1" >"$POWER_FILE.new" && mv "$POWER_FILE.new" "$POWER_FILE"; }

# worker_pids <pid> -- the command's children, without the sleep it waits on.
# shellcheck disable=SC2329 # called from the cases below
worker_pids() {
  ps -A -o pid=,ppid=,comm= | awk -v parent="$1" '$2 == parent && $3 !~ /sleep$/ { print $1 }'
}
# has_workers <pid> <n> -- exactly n workers right now. Polled, not read once:
# the pmset call is a child too, for the instant it runs.
# shellcheck disable=SC2329 # called from the cases below
has_workers() {
  local pids
  pids=$(worker_pids "$1")
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  set -- "$2" $pids
  [ $(($# - 1)) -eq "$1" ]
}
# all_gone <pid>... -- none of these processes is left.
# shellcheck disable=SC2329 # called from the cases below
all_gone() {
  local p
  for p in "$@"; do
    if kill -0 "$p" 2>/dev/null; then return 1; fi
  done
}
# said <text> -- the running command has printed this.
# shellcheck disable=SC2329 # called from the cases below
said() { grep -qF -- "$1" "$DIR/out"; }
# start [args] -- run the command in the background; sets PID. Its output goes
# to $DIR/out and $DIR/err.
# shellcheck disable=SC2329 # called from the cases below
start() {
  "$SCRIPT" "$@" >"$DIR/out" 2>"$DIR/err" &
  PID=$!
  track_pid "$PID"
}
# finish -- wait for the command; sets RC, OUT, ERR.
# shellcheck disable=SC2329 # called from the cases below
finish() {
  wait "$PID"
  RC=$?
  OUT=$(cat "$DIR/out")
  ERR=$(cat "$DIR/err")
}
# run [args] -- the command to its end, for the cases that never start a worker.
# shellcheck disable=SC2329 # called from the cases below
run() {
  start "$@"
  finish
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_default_worker_count() {
  power 'AC Power'
  start -t 0
  assert_status "no argument: 6 workers" 0 wait_until 5 has_workers "$PID" 6
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_argument_sets_the_workers() {
  power 'AC Power'
  start -t 0 3
  assert_status "an argument: that many workers" 0 wait_until 5 has_workers "$PID" 3
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_environment_sets_the_default() {
  power 'AC Power'
  WARM_UP_DEVICE_CORES=2 start -t 0
  assert_status "WARM_UP_DEVICE_CORES: that many workers" 0 wait_until 5 has_workers "$PID" 2
  kill "$PID"
  finish
  WARM_UP_DEVICE_CORES=2 start -t 0 4
  assert_status "an argument wins over WARM_UP_DEVICE_CORES" 0 wait_until 5 has_workers "$PID" 4
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_a_signal_stops_every_worker() {
  local pids
  power 'AC Power'
  start -t 0 3
  assert_status "SIGTERM: three workers were running" 0 wait_until 5 has_workers "$PID" 3
  pids=$(worker_pids "$PID")
  kill "$PID"
  finish
  assert_eq "SIGTERM: exits 143" 143 "$RC"
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  assert_status "SIGTERM: no worker is left" 0 wait_until 5 all_gone $pids
}

# Ctrl-C is the documented way to stop it.
# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_ctrl_c_stops_every_worker() {
  local pids
  power 'AC Power'
  # Job control on for the start only: without it bash starts a background
  # command with SIGINT ignored, and an ignored signal cannot be trapped, so
  # the command would never see the interrupt a terminal delivers.
  set -m
  start -t 0 3
  set +m
  assert_status "SIGINT: three workers were running" 0 wait_until 5 has_workers "$PID" 3
  pids=$(worker_pids "$PID")
  kill -INT "$PID"
  finish
  assert_eq "SIGINT: exits 130" 130 "$RC"
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  assert_status "SIGINT: no worker is left" 0 wait_until 5 all_gone $pids
}

# A SIGKILL runs no trap, so nothing tells the workers to stop: they have to
# notice for themselves that the command is gone.
# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_workers_do_not_outlive_a_killed_command() {
  local pids
  power 'AC Power'
  start -t 0 3
  # Asserted, not only waited for: with no worker running, "none is left"
  # below would pass having checked nothing.
  assert_status "SIGKILL: three workers were running" 0 wait_until 5 has_workers "$PID" 3
  # May hold the pid of a pmset call caught mid-run as well; it is gone by the
  # time all_gone looks, so it cannot fail the case.
  pids=$(worker_pids "$PID")
  kill -9 "$PID"
  # Reaped here: a zombie still answers kill -0, and outside a test the
  # command's parent shell reaps it at once.
  wait "$PID" 2>/dev/null
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  assert_status "SIGKILL: the workers end by themselves" 0 wait_until 5 all_gone $pids
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_the_time_limit_ends_it() {
  local pids
  power 'AC Power'
  # 2s, not 1s: the command counts whole seconds on the clock, so a 1s limit
  # started just before a second turns can be over before a worker is seen.
  start -t 2s 2
  assert_status "-t 2s: two workers were running" 0 wait_until 5 has_workers "$PID" 2
  pids=$(worker_pids "$PID")
  finish
  assert_eq "-t 2s: exits 0 by itself" 0 "$RC"
  assert_contains "-t 2s: says the time is up" "$OUT" "time is up"
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  assert_status "-t 2s: no worker is left" 0 wait_until 5 all_gone $pids
}

# The limit a unit stands for is read off the announcement: waiting out a
# minute, the shortest of them, is not something a suite can pay for.
# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_announces_the_limit_it_was_given() {
  power 'AC Power'
  start 2
  assert_status "no -t: 60 minutes" 0 wait_until 5 said "2 cores for 60m;"
  kill "$PID"
  finish
  start -t 20 2
  assert_status "-t 20: a bare number is minutes" 0 wait_until 5 said "2 cores for 20m;"
  kill "$PID"
  finish
  start -t 2h 2
  assert_status "-t 2h: hours" 0 wait_until 5 said "2 cores for 2h;"
  kill "$PID"
  finish
  start -t 0 2
  assert_status "-t 0: no limit" 0 wait_until 5 said "2 cores until stopped;"
}

# The clock is looked at once per poll, so a limit shorter than the poll once
# ran for the whole poll: -t 10s kept going for 30.
# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_a_limit_shorter_than_the_poll_is_kept() {
  local began=$SECONDS
  power 'AC Power'
  WARM_UP_DEVICE_POLL=30 run -t 2s 1
  assert_eq "a limit shorter than the poll: exits 0" 0 "$RC"
  assert_status "a limit shorter than the poll: ends at the limit, not the poll" 0 \
    test $((SECONDS - began)) -le 10
}

# A poll that sleep rejects, or one of 0, turns the loop into a spin that
# starts pmset as fast as it can: the load this command exists to avoid.
# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_refuses_a_poll_it_cannot_sleep_for() {
  power 'AC Power'
  WARM_UP_DEVICE_POLL=abc run 2
  assert_eq "a word for the poll: exits 1" 1 "$RC"
  assert_contains "a word for the poll: names it" "$ERR" "abc"
  assert_eq "a word for the poll: announces no run" "" "$OUT"
  WARM_UP_DEVICE_POLL=0 run 2
  assert_eq "a poll of 0: exits 1" 1 "$RC"
  assert_eq "a poll of 0: announces no run" "" "$OUT"
  WARM_UP_DEVICE_POLL=0.0 run 2
  assert_eq "a poll of 0.0: exits 1" 1 "$RC"
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_refuses_to_start_on_battery() {
  power 'Battery Power'
  run 3
  assert_eq "on battery: exits 1" 1 "$RC"
  assert_contains "on battery: names the way out" "$ERR" "--battery"
  assert_eq "on battery: announces no run" "" "$OUT"
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_battery_flag_runs_on_battery() {
  power 'Battery Power'
  start --battery -t 0 2
  assert_status "--battery: starts on battery" 0 wait_until 5 has_workers "$PID" 2
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_going_onto_battery_stops_it() {
  local pids
  power 'AC Power'
  start -t 0 2
  assert_status "unplugged: two workers were running" 0 wait_until 5 has_workers "$PID" 2
  pids=$(worker_pids "$PID")
  power 'Battery Power'
  finish
  assert_eq "unplugged: exits 0" 0 "$RC"
  assert_contains "unplugged: says why it stopped" "$OUT" "on battery power now"
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  assert_status "unplugged: no worker is left" 0 wait_until 5 all_gone $pids
}

# Carrying on would be guessing "mains", which is what the check must not do.
# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_power_source_lost_while_running_stops_it() {
  local pids
  power 'AC Power'
  start -t 0 2
  assert_status "pmset fails mid-run: two workers were running" 0 wait_until 5 has_workers "$PID" 2
  pids=$(worker_pids "$PID")
  power broken
  finish
  assert_eq "pmset fails mid-run: exits 1" 1 "$RC"
  assert_contains "pmset fails mid-run: says what could not be read" "$ERR" "cannot read the power source"
  # shellcheck disable=SC2086 # split on purpose: one word per pid
  assert_status "pmset fails mid-run: no worker is left" 0 wait_until 5 all_gone $pids
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_unreadable_power_source_is_an_error() {
  power broken
  run 3
  assert_eq "pmset fails: exits 1" 1 "$RC"
  assert_contains "pmset fails: says what could not be read" "$ERR" "cannot read the power source"
  power broken
  run --battery -t 1s 1
  assert_eq "pmset fails, --battery: runs without the check" 0 "$RC"
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_refuses_a_core_count_it_cannot_honour() {
  power 'AC Power'
  # An empty stdout stands for "started nothing": the run is announced only
  # once the workers are up, and a refused command has exited by the time
  # anything could look for them.
  run 0
  assert_eq "0 cores: exits 1" 1 "$RC"
  assert_contains "0 cores: says the least it takes" "$ERR" "at least 1"
  assert_eq "0 cores: announces no run" "" "$OUT"
  run abc
  assert_eq "a word for cores: exits 1" 1 "$RC"
  assert_contains "a word for cores: names it" "$ERR" "abc"
  assert_eq "a word for cores: announces no run" "" "$OUT"
  run 9
  assert_eq "more cores than CPUs: exits 1" 1 "$RC"
  assert_contains "more cores than CPUs: names both numbers" "$ERR" "9 cores asked for, but this machine has 8"
  assert_eq "more cores than CPUs: announces no run" "" "$OUT"
  start -t 0 8
  assert_status "as many cores as CPUs: runs" 0 wait_until 5 has_workers "$PID" 8
  kill "$PID"
  finish
  # 08 is not a number to the shell's arithmetic, which reads it as octal.
  start -t 0 08
  assert_status "a leading zero: 08 is eight" 0 wait_until 5 has_workers "$PID" 8
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_refuses_a_bad_duration_or_option() {
  power 'AC Power'
  run -t soon 2
  assert_eq "a word for a duration: exits 1" 1 "$RC"
  assert_contains "a word for a duration: names it" "$ERR" "soon"
  assert_eq "a word for a duration: announces no run" "" "$OUT"
  run -t
  assert_eq "-t with nothing after it: exits 1" 1 "$RC"
  assert_eq "-t with nothing after it: announces no run" "" "$OUT"
  run --bogus
  assert_eq "an unknown option: exits 1" 1 "$RC"
  assert_contains "an unknown option: names it" "$ERR" "--bogus"
  assert_eq "an unknown option: announces no run" "" "$OUT"
}

# shellcheck disable=SC2329 # run by run_tests, which finds it by name
test_help_prints_the_usage() {
  power 'Battery Power'
  run --help
  assert_eq "--help: exits 0, even on battery" 0 "$RC"
  assert_contains "--help: shows the usage" "$OUT" "warm-up-device 8 "
  assert_not_contains "--help: stops before the code" "$OUT" "set -euo"
}

run_tests
