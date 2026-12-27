#!/usr/bin/env zsh
# Unit tests for the Wi-Fi keepalive in zsh/ssh.zsh.
#
# myssh runs a ping at ~3 packets a second for as long as a connection to that
# host lasts -- ONE ping per host, however many myssh connections share it.
# Two things can go wrong, and both are silent:
#
#   - a leak. The ping has to be disowned, or it would announce itself on every
#     connection, and a disowned job outlives the SIGHUP its shell sends on the
#     way out. Close the pane mid-session and the ping ran until reboot.
#   - a gap or a pile-up. Four panes on one host used to run four pings (~27
#     packets a second); sharing one means the ping must survive any one
#     connection ending while another is still open, and must never double up.
#
# So the contract is a lifetime and a count, not an output, and the only honest
# way to check either is to watch real processes: `ping` is stubbed (nothing may
# put packets on the wire from a test) but everything else -- the disowned
# supervisor, the lock, the poll loop, the signals -- is the real thing.
#
# _SSH_KEEPALIVE_POLL is turned right down so the tests do not wait seconds,
# _SSH_KEEPALIVE_DIR points the shared state at a scratch dir, and
# ssh::keepalive_start takes the owner pid as an argument so a test can own a
# process it is allowed to kill -- and play several "shells" from one.
#
# Run: zsh zsh/ssh-keepalive.test.zsh   (exit 0 = pass)

set -u

source "${0:A:h}/ssh.zsh"

typeset -i failures=0

work=${$(mktemp -d):A}
stub_bin="$work/bin"
mkdir -p "$stub_bin"
_SSH_KEEPALIVE_DIR="$work/state"

# A ping that records its own pid and then does nothing until it is killed --
# the same shape as the real one from the caller's point of view. Every ping of
# a case goes to the same file, so counting live pids there counts the pings.
# The host it was asked to reach goes beside it: a stub that accepted any argv
# would stay green with the target dropped, while the real ping exits at once.
cat >"$stub_bin/ping" <<'STUB'
#!/bin/sh
for last; do :; done
echo "$last" >> "$PING_PIDFILE.target"
echo $$ >> "$PING_PIDFILE"
exec sleep 600
STUB
chmod +x "$stub_bin/ping"

PATH="$stub_bin:$PATH"
rehash
_SSH_KEEPALIVE_POLL=0.2

check() {
  local desc="$1" want="$2" got="$3"
  if [[ "$got" == "$want" ]]; then
    printf 'ok   %s\n' "$desc"
  else
    printf 'FAIL %s\n  want: %s\n  got : %s\n' "$desc" "$want" "$got"
    (( failures++ ))
  fi
}

alive() { kill -0 "$1" 2>/dev/null && echo alive || echo gone; }

# wait_gone <pid> -- poll for up to ~4s. A plain sleep would either be flaky or
# slow; this reports as soon as the process is reaped and only pays the full
# wait when the answer is genuinely "still alive", i.e. when the test fails.
#
# "alive" carries the process's state and parent: kill -0 cannot tell a ping
# still running -- a leak -- from a killed one its parent has not reaped yet
# (stat Z). That is how 'the last session ending stops it', failing in CI now
# and then, was read as a leak (stat SN) and traced to the supervisor's touch
# making a removed owner file again; see the refresh case below.
wait_gone() {
  local pid=$1 i
  for i in {1..40}; do
    kill -0 "$pid" 2>/dev/null || { echo gone; return }
    sleep 0.1
  done
  echo "alive (stat ppid: $(ps -o stat=,ppid= -p "$pid" 2>/dev/null))"
}

# case_file <name> -- start a fresh ping record for one case.
case_file() {
  PING_PIDFILE="$work/ping.$1"
  : > "$PING_PIDFILE"
  : > "$PING_PIDFILE.target"
  export PING_PIDFILE
}

# first_ping -- the first pid the stub recorded, waiting for it to appear.
first_ping() {
  local i
  for i in {1..40}; do
    [[ -s "$PING_PIDFILE" ]] && { head -1 "$PING_PIDFILE"; return }
    sleep 0.1
  done
}

# count_live -- how many recorded pings are running right now.
count_live() {
  local n=0 pid
  while IFS= read -r pid; do
    [[ -n $pid ]] && kill -0 "$pid" 2>/dev/null && (( n++ ))
  done < "$PING_PIDFILE"
  echo $n
}

# settled_pings <expected> [loser] -- how many pings run once things have
# settled. Two halves, because they are different questions. Reaching
# <expected> is polled for, so a slow start is waited out rather than
# miscounted. "No extra ping appeared" cannot be polled for, so it is read
# after the event that decides it: the supervisor that should have lost the
# lock race -- <loser>, the $! of the start that should not ping -- exiting.
# (This was a fixed second per call, paid on every green run.)
#
# Expecting 0 is the exception, and keeps a fixed window: nothing that should
# happen marks the moment a wrongly started ping would have recorded itself,
# and counting at once caught a start that pings anyway 2 times in 20.
settled_pings() {
  local want=$1 loser=${2-} i
  for i in {1..40}; do
    (( $(count_live) >= want )) && break
    sleep 0.1
  done
  if [[ -n $loser ]]; then
    wait_gone "$loser" >/dev/null
  elif (( want == 0 )); then
    sleep 1
  fi
  count_live
}

# wait_poll <owners dir> -- return once the supervisor behind that directory
# (the :h of an owner file ssh::keepalive_start registered) has run a poll that
# began after this call, so a check after it sees what the supervisor made of
# the state as it was at the call. That is the event "it is still running"
# needs, and polling for an absence of change cannot supply it.
#
# The probe is an owner file for a pid that cannot exist: every poll prunes dead
# owners, so its disappearance marks a poll -- one that listed the owners after
# the call, since the probe was not there before. Planted twice, because that
# poll may not yet have acted on what it read. The second is pruned by the next
# poll, or, when no live owner is left, by the supervisor's second look on its
# way out, after which it kills the ping without sleeping again. One that has
# stopped prunes nothing, and each probe then waits out its 2s.
#
# A probe that cannot be planted is a harness FAIL, not a skipped wait: the
# check after it would otherwise run at once and pass on a state nobody looked
# at.
wait_poll() {
  local probe=$1/99999999 n i
  for n in 1 2; do
    if ! { : >"$probe" } 2>/dev/null; then
      printf 'FAIL harness: cannot plant a probe in %s\n' "$1"
      (( failures++ ))
      return 1
    fi
    for i in {1..40}; do
      [[ -e $probe ]] || break
      sleep 0.05
    done
  done
  command rm -f "$probe"
}

# owner -- a process standing in for one shell running myssh.
owner() { sleep 600 >/dev/null 2>&1 &! echo $!; }

# --- the ordinary path: myssh stops the keepalive when the session ends -----
case_file stop
ssh::keepalive_start 10.0.0.1
png=$(first_ping)
check 'a session starts a ping' 'alive' "$(alive "$png")"
check 'to the host it was given' '10.0.0.1' "$(head -1 "$PING_PIDFILE.target")"
ssh::keepalive_stop
check 'stopping the only session stops the ping' 'gone' "$(wait_gone "$png")"
check 'stop clears the recorded owner' '' "$_SSH_KEEPALIVE_OWNER"

# --- the leak: the owning shell dies without myssh ever returning -----------
case_file owner
o1=$(owner)
ssh::keepalive_start 10.0.0.2 "$o1"
png=$(first_ping)
check 'the ping starts for a live owner' 'alive' "$(alive "$png")"
kill "$o1"
check 'the ping stops when its shell is gone' 'gone' "$(wait_gone "$png")"
_SSH_KEEPALIVE_OWNER=""

# --- sharing: several sessions on one host run one ping ---------------------
case_file share
o1=$(owner) o2=$(owner)
ssh::keepalive_start 10.0.0.3 "$o1"
own1=$_SSH_KEEPALIVE_OWNER
png=$(first_ping)
ssh::keepalive_start 10.0.0.3 "$o2"
loser=$!
own2=$_SSH_KEEPALIVE_OWNER
check 'two sessions on one host run one ping' '1' "$(settled_pings 1 "$loser")"

# The gap: the ping must outlive any one session while another remains.
_SSH_KEEPALIVE_OWNER=$own1 ssh::keepalive_stop
wait_poll "${own2:h}"
check 'the first session ending keeps the shared ping' 'alive' "$(alive "$png")"
_SSH_KEEPALIVE_OWNER=$own2 ssh::keepalive_stop
check 'the last session ending stops it' 'gone' "$(wait_gone "$png")"

# A session arriving after the last one left needs a ping of its own; the
# previous supervisor released the lock on its way out.
ssh::keepalive_start 10.0.0.3 "$o1"
check 'a later session on that host starts a new one' '1' "$(settled_pings 1)"
ssh::keepalive_stop
kill "$o1" "$o2"

# --- different hosts are independent ----------------------------------------
case_file hosts
o1=$(owner)
ssh::keepalive_start 10.0.0.4 "$o1"
own1=$_SSH_KEEPALIVE_OWNER
ssh::keepalive_start 10.0.0.5 "$o1"
own2=$_SSH_KEEPALIVE_OWNER
check 'two hosts run two pings' '2' "$(settled_pings 2)"
_SSH_KEEPALIVE_OWNER=$own1 ssh::keepalive_stop
_SSH_KEEPALIVE_OWNER=$own2 ssh::keepalive_stop
kill "$o1"

# --- a stale lock: the supervisor was killed outright -----------------------
# SIGKILL runs no trap, so the lock is left naming a dead pid. Without stale
# detection every later session on that host would run with no keepalive.
case_file stale
o1=$(owner)
ssh::keepalive_start 10.0.0.6 "$o1"
png=$(first_ping)
kill -9 "$(readlink "$(ssh::keepalive_lock_path 10.0.0.6)")"
kill "$png"  # the orphan a SIGKILLed supervisor leaves; not what is under test
: > "$PING_PIDFILE"
o2=$(owner)
ssh::keepalive_start 10.0.0.6 "$o2"
check 'a stale lock does not block a new ping' '1' "$(settled_pings 1)"
ssh::keepalive_stop
kill "$o1" "$o2"

# --- the supervisor itself is killed ----------------------------------------
# Nothing in myssh signals the supervisor any more -- stop only unregisters --
# so its trap is reached only from outside: a stray `kill`, a logout. Without
# the trap the ping would be orphaned, which is the leak this file exists for.
case_file killed
o1=$(owner)
ssh::keepalive_start 10.0.0.7 "$o1"
png=$(first_ping)
kill "$(readlink "$(ssh::keepalive_lock_path 10.0.0.7)")"
check 'killing the supervisor takes its ping with it' 'gone' "$(wait_gone "$png")"
ssh::keepalive_stop
kill "$o1"

# --- the OS sweeps the state dir --------------------------------------------
# macOS's dirhelper deletes $TMPDIR files older than 3 days (daily, 03:35), and
# connections here outlive that. An owner file swept from under a live
# connection would read as "no owner left" and stop its ping; a swept lock
# would let the next connection start a second one. The sweep is emulated
# with find on mtime: files are aged, the supervisor gets a poll, and whatever
# is still old is deleted.
case_file sweep
o1=$(owner)
ssh::keepalive_start 10.0.0.9 "$o1"
png=$(first_ping)
touch -t 202001010000 "$_SSH_KEEPALIVE_OWNER"
touch -h -t 202001010000 "$(ssh::keepalive_lock_path 10.0.0.9)"
wait_poll "${_SSH_KEEPALIVE_OWNER:h}"
find "$_SSH_KEEPALIVE_DIR" -mtime +3 -delete
wait_poll "${_SSH_KEEPALIVE_OWNER:h}"
check 'a sweep of old files keeps a live connection'"'"'s ping' 'alive' "$(alive "$png")"
o2=$(owner)
ssh::keepalive_start 10.0.0.9 "$o2"
loser=$!
check 'and still blocks a second one' '1' "$(settled_pings 1 "$loser")"
ssh::keepalive_stop
kill "$o1" "$o2"

# --- an owner leaving while the supervisor keeps the state young -----------
# Each poll lists the owners, prunes the dead, then touches what is left. An
# owner file removed between the listing and the touch must stay removed: a
# touch that created it again kept the ping running for as long as that shell
# lived. On CI the race showed as 'the last session ending stops it' failing
# 2 runs in ~20. A touch that takes half a second opens the window wide, and
# wait_poll returns just before the supervisor reaches it.
case_file refresh
slow_bin="$work/slow-touch"
mkdir -p "$slow_bin"
real_touch=$(command -v touch)
cat >"$slow_bin/touch" <<STUB
#!/bin/sh
sleep 0.5
exec "$real_touch" "\$@"
STUB
chmod +x "$slow_bin/touch"
o1=$(owner)
PATH="$slow_bin:$PATH" ssh::keepalive_start 10.0.0.6 "$o1"
own1=$_SSH_KEEPALIVE_OWNER
png=$(first_ping)
wait_poll "${own1:h}"
ssh::keepalive_stop
check 'an owner leaving during the refresh stops the ping' 'gone' "$(wait_gone "$png")"
check 'and its owner file is not made again' 'absent' \
  "$([[ -e $own1 ]] && echo present || echo absent)"
kill "$o1"

# --- the shared state cannot be created -------------------------------------
# A best-effort extra must never get in the way of the connection: no message
# on the terminal myssh is about to hand to ssh, and no half-registered owner.
# Needs a non-root runner -- root ignores the mode -- which CI and the container
# both are.
case_file nodir
mkdir -m 500 "$work/ro"
_SSH_KEEPALIVE_DIR="$work/ro/state" ssh::keepalive_start 10.0.0.8 >"$work/nodir.out" 2>&1
# cat, not $(<...): zsh 5.9 (CI's apt build, macOS /bin/zsh) reads that file
# even under `zsh -n`, so bin/lint-shell failed on it; Homebrew's 5.9.2 does not.
check 'an unwritable state dir is silent' '' "$(cat "$work/nodir.out")"
check 'and registers nothing' '' "$_SSH_KEEPALIVE_OWNER"
check 'and starts no ping' '0' "$(settled_pings 0)"
chmod 700 "$work/ro"

# --- nothing to ping --------------------------------------------------------
ssh::keepalive_start ""
check 'an unresolvable host starts nothing' '' "$_SSH_KEEPALIVE_OWNER"
ssh::keepalive_stop
check 'and stop is a no-op then' '0' "$?"

# A failing run is by definition one that leaked a process, so clean up after
# the assertions rather than trusting them: every pid the stub ever recorded,
# and any supervisor still holding a lock.
for _lock in "$_SSH_KEEPALIVE_DIR"/*.lock(N@); do
  kill "$(readlink "$_lock")" 2>/dev/null
done
for _pidfile in "$work"/ping.*; do
  [[ -s "$_pidfile" ]] || continue
  while IFS= read -r _pid; do kill "$_pid" 2>/dev/null; done < "$_pidfile"
done
/bin/rm -rf "$work"

if (( failures )); then
  printf '\nFAIL=%d\n' "$failures"
  exit 1
fi
printf '\nall passed\n'
