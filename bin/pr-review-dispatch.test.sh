#!/bin/bash
# Exercises bin/pr-review-dispatch, the half of the review pipeline that decides
# where queued feedback goes and puts it there.
#
# It runs against a REAL Unix domain socket, created with `nc -lU` and read back
# byte for byte. That is the whole reason this file exists in its current shape.
# The message line's schema is NOT documented -- only the auth line is -- and the
# session registry stamps `"peerProtocol":1`, so it is a versioned interface
# that can change under us. A rejected line is indistinguishable from a
# delivered one at the sending end: the socket sends no reply, and a malformed
# line is accepted and dropped in silence. Asserting the exact bytes on a real
# socket is therefore the only thing here that would go red if the protocol
# moved, and it is the assertion to keep working if any other has to give.
#
# The old version of this program typed into a tmux pane, and most of its suite
# was about refusing to type at the wrong moment. None of that survives: a
# socket message is read between tool calls and can never be consumed as a
# permission dialog's answer, so `busy` is not a gate and there is no pane. The
# case named "busy is not a gate" pins that inversion deliberately, because it
# is the one behaviour a reader of the old program would expect to find and not
# find.
#
# `claude` is stubbed -- nothing here may start a real session. Nothing else is:
# git is real, the worktrees are real, and the socket is real.
#
# Written for bash 3.2 (/bin/bash on macOS): no mapfile, no associative arrays.
set -uo pipefail

DISPATCH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/pr-review-dispatch"
command -v jq >/dev/null || {
  echo "jq is required"
  exit 1
}
command -v nc >/dev/null || {
  echo "nc is required"
  exit 1
}

pass=0
fail=0
ok() {
  pass=$((pass + 1))
  printf '  ok   %s\n' "$1"
}
no() {
  fail=$((fail + 1))
  printf '  FAIL %s\n' "$1"
  [ $# -gt 1 ] && printf '       %s\n' "$2"
}
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "want=[$2] got=[$3]"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "[$2] does not contain [$3]" ;; esac; }
lacks() { case "$2" in *"$3"*) no "$1" "[$2] unexpectedly contains [$3]" ;; *) ok "$1" ;; esac; }

TMP=$(mktemp -d)
TMP=$(cd "$TMP" && pwd -P)
# Every case runs the script the way launchd does: through the ~/.local/bin
# symlink, from a directory that does not hold pr-review-common.sh. Run by its
# real path, a regression to `$(dirname "$0")` would pass here and stop the
# pipeline in production.
mkdir -p "$TMP/link"
ln -s "$DISPATCH" "$TMP/link/pr-review-dispatch"
REAL_DISPATCH=$DISPATCH
DISPATCH="$TMP/link/pr-review-dispatch"
# The program runs in the caller's working directory, and its prompt heredocs
# name git fetch/merge/push: one dropped backslash there executes them. Running
# from the temp tree keeps such a regression away from the developer's checkout.
cd "$TMP" || exit 1
KILL_PIDS=""
leaked=0
cleanup() {
  # First pass: the pids we know about. The `sleep` holders standing in for live
  # sessions, and the `nc -lU` listeners, which outlive the run whenever a case
  # asserts that nothing was sent -- a listener nobody connects to waits forever,
  # and `-w` does not bound one (verified: still alive after 3.5s with -w 2).
  for p in $KILL_PIDS $(cat "$TMP/holders" 2>/dev/null); do kill "$p" 2>/dev/null; done
  # Reap them so job control cannot print "Terminated" over the results.
  wait 2>/dev/null

  # Second pass, and the one that makes this hold up over time. The bookkeeping
  # above is a rule every future spawn site has to remember, and the original
  # leak here was precisely a site that could not follow it: `( nc ... & )`
  # detached the job, so `$!` never reached the caller and no list could have
  # contained it. Worse, such a process is reparented away, so neither `jobs -p`
  # nor `pgrep -P $$` can see it either.
  #
  # What every spawn site here DOES have in common is that it names this run's
  # temp directory -- sockets, capture files and fixtures all live under it -- so
  # matching on that finds a straggler whatever mechanism started it. A leak is
  # reported as a FAILURE rather than quietly swept, because a leak that only
  # gets cleaned up is one nobody ever fixes.
  local straggler
  straggler=$(pgrep -f "$TMP" 2>/dev/null | grep -v "^$$\$")
  if [ -n "$straggler" ]; then
    leaked=1
    printf '  FAIL leaked %s process(es) that cleanup could not reach:\n' "$(printf '%s\n' "$straggler" | wc -l | tr -d ' ')"
    for p in $straggler; do
      printf '       %s\n' "$(ps -o pid=,command= -p "$p" 2>/dev/null | cut -c1-100)"
      kill "$p" 2>/dev/null
    done
  fi

  # One case makes a directory read-only to force a write failure, and restores it
  # straight after -- but a signal landing between the two would leave `rm -rf`
  # unable to descend, silently leaking the whole temp tree. A leaked directory is
  # a leak like any other, so make it unconditionally removable first.
  chmod -R u+rwx "$TMP" 2>/dev/null
  /bin/rm -rf "$TMP"
  [ "$leaked" -eq 0 ] || exit 1
}
trap cleanup EXIT
# A signal otherwise kills the shell without running the EXIT trap, leaving every
# listener and holder behind -- and an interrupted run is exactly when nobody is
# watching for stragglers. Each handler exits rather than handling anything, which
# is what routes it through the EXIT trap above. (A straggler did appear once here
# whose cause could not be reproduced by SIGPIPE or SIGTERM; this closes the class
# rather than the one instance.)
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

STATE="$TMP/state"
mkdir -p "$STATE/jobs"
SESS="$TMP/sessions"
mkdir -p "$SESS"
# Where the session-cwd hook records each session's live cwd. Always set, so no
# case can pick up the developer's own records from ~/.local/state.
CWDS="$TMP/session-cwd"
mkdir -p "$CWDS"
STUB="$TMP/stub"
mkdir -p "$STUB"

# A REAL repository with the target as a REAL worktree nested under it, the way
# `gw` lays them out. It has to be real git: the session lookup asks
# `git worktree list` which paths are worktrees, precisely so the outer checkout
# cannot claim a session running in an inner one.
REPO="$TMP/repo"
WT="$REPO/git-worktrees/wt"
git init -q "$REPO"
git -C "$REPO" -c user.email=t@e -c user.name=t commit -q --allow-empty -m init
git -C "$REPO" worktree add -q -b feature/x "$WT" >/dev/null 2>&1

# The working directory is logged with the argv: `--bg` and the cwd are what make
# the resume land in the right conversation, in the background.
#
# $RESUMEAPPEND, when it names a job file, has the stub append an item to that
# job while the delivery is in flight -- what pr-review-watch does when a poll
# lands mid-delivery. The two programs write the same file under different
# locks, so this is the deterministic form of a race that does happen.
cat >"$STUB/claude" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$RESUMELOG"
printf 'cwd=%s\n' "$PWD" >> "$RESUMELOG"
if [ -n "${RESUMEAPPEND:-}" ]; then
  jq '.pending += [{id:"issue:99", kind:"issue", author:"dave", body:"late", at:"2026-09-07T10:01:00Z"}]
      | .seen += ["issue:99"]' "$RESUMEAPPEND" >"$RESUMEAPPEND.tmp" && mv "$RESUMEAPPEND.tmp" "$RESUMEAPPEND"
fi
[ -f "$RESUMEFAIL" ] && exit 1
exit 0
EOF
chmod +x "$STUB"/*

# --- fixtures ---------------------------------------------------------------

# A process we are allowed to kill, standing in for a live session.
#
# The redirections are load-bearing, not tidiness. This is called as
# `PID=$(spawn_holder)`, and a background job started inside a command
# substitution INHERITS the substitution's stdout pipe -- so `sleep 300 &` keeps
# that pipe open and the assignment blocks for the full five minutes, with no
# output and no error to say why. Detaching all three streams is what makes the
# substitution return as soon as the function does.
#
# The pid goes to a file as well as to stdout. Called as `$(spawn_holder)`, this
# runs in a subshell, so appending to KILL_PIDS here never reached the parent:
# cleanup killed no holder at all, and every run left ~30 `sleep 300` behind
# (counted). Nor does the straggler sweep find them -- their argv does not name
# $TMP. The file is the one place both sides can see.
spawn_holder() {
  sleep 300 >/dev/null 2>&1 &
  printf '%s\n' "$!" >>"$TMP/holders"
  printf '%s' "$!"
}

# listen <path> <outfile> -- a real inbox socket. `nc -lU` serves exactly one
# connection and exits, which matches one delivery per run.
#
# Its pid is recorded, and that is not housekeeping. Several cases here assert
# that NOTHING was sent, and a listener that is never connected to **waits
# forever**: measured before this, every run leaked three of them (the
# dead-session, worktree-ownership and dry-run cases), still alive hours later
# holding sockets in deleted temp directories. The subshell it used to start in
# (`( nc ... & )`) was what made that invisible -- it detached the job so `$!`
# never reached the caller and nothing could clean up.
listen() {
  /bin/rm -f "$1"
  nc -lU "$1" >"$2" 2>/dev/null &
  KILL_PIDS="$KILL_PIDS $!"
  local i=0
  while [ $i -lt 60 ]; do
    [ -S "$1" ] && return 0
    sleep 0.05
    i=$((i + 1))
  done
  return 1
}

# Wait for the listener to have written the line out.
settle() {
  local i=0
  while [ $i -lt 60 ]; do
    [ -s "$1" ] && return 0
    sleep 0.05
    i=$((i + 1))
  done
  return 1
}

# wait_dead <pid> -- poll until the pid is really gone.
#
# `wait` cannot do this job here. spawn_holder is called as `$(spawn_holder)`, so
# the process is a child of that command substitution's subshell, not of this
# shell: `wait` on it fails immediately and synchronises nothing. A `kill`
# followed by an unsynchronised `kill -0` is a race -- the signal is delivered
# but the process can still be visible until it is reaped -- and in the liveness
# case losing that race makes the STALE session (the newer one) win and the test
# fail intermittently. Polling for the answer keeps a pass instant and makes only
# a genuine failure pay the timeout.
wait_dead() {
  local i=0
  while [ $i -lt 60 ]; do
    kill -0 "$1" 2>/dev/null || return 0
    sleep 0.05
    i=$((i + 1))
  done
  return 1
}

# session <file-stem> <pid> <cwd> <socket> <startedAt> [status]
session() {
  jq -n --argjson pid "$2" --arg cwd "$3" --arg sock "$4" \
    --argjson at "$5" --arg st "${6:-idle}" \
    '{pid:$pid, sessionId:("sess-" + ($pid|tostring)), name:("s" + ($pid|tostring)),
      cwd:$cwd, kind:"interactive", startedAt:$at, status:$st,
      messagingSocketPath:$sock}' >"$SESS/$1.json"
}

make_job() { # make_job [worktree] [pr]
  local pr=${2:-42}
  jq -n --arg wt "${1:-$WT}" --argjson pr "$pr" '{
    repo:"acme/widget", pr:$pr, url:("https://github.com/acme/widget/pull/" + ($pr|tostring)),
    title:"a title", branch:"feature/x", worktree:$wt, sessionId:"sess-1",
    status:"pending",
    seen:["review:11","issue:31"],
    pending:[
      {id:"issue:31", kind:"issue", author:"bob", state:null, path:null, line:null,
       body:"line one\nline two with `backticks` and \"quotes\"", at:"2026-09-07T10:00:08Z"},
      {id:"review:12", kind:"review", author:"carol", state:"CHANGES_REQUESTED", path:"a/b.ts", line:9,
       body:"", at:"2026-09-07T10:00:05Z"}
    ],
    updatedAt:"2026-09-07T10:00:09Z"}' >"$STATE/jobs/acme__widget__$pr.json"
}

job() { jq -r "$1" "$STATE/jobs/acme__widget__42.json"; }
jobf() { jq -r "$2" "$STATE/jobs/acme__widget__$1.json"; } # jobf <pr> <filter>
reset() { /bin/rm -f "$STATE"/jobs/* "$SESS"/*.json "$CWDS"/*.json "$TMP"/wire-* "$TMP/resume.log" "$TMP/resume.fail"; }

run() {
  PATH="$STUB:$PATH" \
    RESUMELOG="$TMP/resume.log" RESUMEFAIL="$TMP/resume.fail" \
    RESUMEAPPEND="${RESUMEAPPEND:-}" \
    PR_REVIEW_WATCH_STATE_DIR="$STATE" CLAUDE_SESSIONS_DIR="$SESS" \
    CLAUDE_SESSION_CWD_DIR="$CWDS" \
    PR_REVIEW_DISPATCH_RESUME="${RESUME:-0}" \
    "$DISPATCH" "$@" 2>&1
}

# arrange_and_deliver <tag> -- one live session in $WT with a listener, one job,
# delivered. Sets WIRE to the capture file and `out` to the run's output.
#
# Every group that asserts on a delivery calls this for itself. Three groups used
# to share one Act, asserting on whatever the first had left behind, which made
# them break silently the moment anything was inserted or reordered between them
# -- and left two of them with no Arrange and no Act at all.
arrange_and_deliver() {
  local tag=$1
  reset
  PID=$(spawn_holder)
  WIRE="$TMP/wire-$tag"
  SOCKP="$TMP/s$tag.sock"
  listen "$SOCKP" "$WIRE" || no "listener came up ($tag)"
  session live "$PID" "$WT" "$SOCKP" 100
  make_job
  out=$(run)
  # Checked, not discarded: on a timeout every following assertion reads an empty
  # file and fails as though the protocol were wrong, pointing at the wrong thing.
  settle "$WIRE" || no "nothing reached the socket ($tag)"
}

# --- the wire format --------------------------------------------------------
# The assertion this suite exists for.

printf 'wire format\n'
arrange_and_deliver 1

line=$(cat "$WIRE")
# Newline-terminated and exactly one line: the socket reads line by line, so a
# payload split across two would be read as two messages and a payload with no
# terminator would sit in the buffer until the 30s connection timeout dropped it.
eq "the payload is exactly one line" "1" "$(wc -l <"$WIRE" | tr -d ' ')"
eq "it parses as JSON" "ok" "$(printf '%s' "$line" | jq -e . >/dev/null 2>&1 && echo ok)"
eq "type is user" "user" "$(printf '%s' "$line" | jq -r .type)"
eq "message.role is user" "user" "$(printf '%s' "$line" | jq -r .message.role)"
eq "message.content is a string" "string" "$(printf '%s' "$line" | jq -r '.message.content | type')"
eq "no other top-level keys" "message type" "$(printf '%s' "$line" | jq -r 'keys | join(" ")')"
has "content points at the prompt file" "$(printf '%s' "$line" | jq -r .message.content)" \
  "$STATE/jobs/acme__widget__42.prompt.md"
has "content names the PR" "$(printf '%s' "$line" | jq -r .message.content)" \
  "https://github.com/acme/widget/pull/42"
has "content disclaims the peer framing" "$(printf '%s' "$line" | jq -r .message.content)" \
  "not sent by another agent"
# The disclaimer has to deny the SENDER without denying the PR. It used to read
# "there is nobody to reply to", which the prompt file now contradicts outright:
# that file asks for a reply on the PR, and a session reading both would have to
# pick one. So the line points the reply somewhere rather than forbidding it.
has "it denies the sender, not the reply" "$(printf '%s' "$line" | jq -r .message.content)" \
  "reply on the PR itself"
lacks "and does not forbid replying outright" "$(printf '%s' "$line" | jq -r .message.content)" \
  "nobody to reply to"
# The receiving terminal previews only the FIRST line until the human expands
# it, and the socket gives a relayed message no usable sender -- `origin` on the
# payload is ignored and `from` arrives as "unknown". So the first line has to
# identify its own source, or the preview reads as an anonymous peer message.
eq "the first line names its source" "ok" \
  "$(grep -q '^\[pr-review-dispatch\]' <<<"$(jq -r '.message.content | split("\n")[0]' <<<"$line")" && echo ok)"
has "run reports the send" "$out" "send  acme/widget#42"

# --- the job after delivery -------------------------------------------------

printf 'job bookkeeping\n'
arrange_and_deliver 2
eq "pending is emptied" "0" "$(job '.pending | length')"
eq "status is delivered" "delivered" "$(job .status)"
eq "deliveredVia names the socket" "socket" "$(job .deliveredVia)"
eq "deliveredCount counts the items" "2" "$(job .deliveredCount)"
# seen is the WATCHER's high-water. Clearing it here would make the next poll
# queue the same feedback again, forever.
eq "seen survives delivery" "review:11 issue:31" "$(job '.seen | join(" ")')"

# --- a job with nothing pending is not a job --------------------------------
# The single predicate that stops a delivered job being sent again is
# `.pending | length > 0` in the scan that runs before the registry is read.
# Nothing else checks it -- `status` is not consulted anywhere in this program --
# so losing it would re-post the same feedback into a live session every 30
# seconds under launchd, which is the failure mark_delivered's own comment calls
# the worst this program has.
#
# The "empty queue" case further down cannot catch that: `reset` removes the job
# FILES, so the predicate is never reached. This one leaves a job file in exactly
# the state a successful delivery leaves behind, with a live session still sitting
# in its worktree -- the state every tick after a delivery is in.
printf 'nothing pending\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-np"
SOCKP="$TMP/snp.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
jq '.pending = [] | .status = "delivered" | .deliveredCount = 2' \
  "$STATE/jobs/acme__widget__42.json" >"$TMP/np.json"
mv "$TMP/np.json" "$STATE/jobs/acme__widget__42.json"
out=$(run)
rc=$?
eq "a delivered job is not sent again" "" "$(cat "$WIRE" 2>/dev/null)"
eq "and nothing is reported" "" "$out"
eq "and the run still exits 0" "0" "$rc"
eq "and the count is not touched" "2" "$(job .deliveredCount)"

printf 'prompt file\n'
arrange_and_deliver 3
body=$(cat "$STATE/jobs/acme__widget__42.prompt.md")
# shellcheck disable=SC2016  # the backticks are literal test data, not a subshell
has "carries the multi-line body verbatim" "$body" 'line two with `backticks` and "quotes"'
has "carries the inline path and line" "$body" 'a/b.ts:9'
has "names both authors" "$body" "bob"
has "names the review state" "$body" "CHANGES_REQUESTED"
has "an empty body is called out, not left blank" "$body" "the verdict is the message"

# The pipeline is only half a loop if the reviewer never learns what came of the
# comment, so the prompt has to close it. Three things are asserted rather than
# the prose as a whole, because each is a decision that was made deliberately and
# would otherwise be reworded away by the next person to touch the wording.
#
# Resolving a thread is a CLAIM to the reviewer that it is handled, which is why
# it is bounded to what was actually changed and why disagreement is told to
# reply WITHOUT resolving -- the same rule the review-test skill states for its
# own findings. And the two shapes are not symmetric: only an inline comment
# sits in a thread that can be resolved at all, so the threadless kinds are
# collapsed into one comment rather than answered one reply each.
has "asks for a reply on the PR itself" "$body" "Reply on the PR"
has "bounds resolving to what was actually fixed" "$body" "resolve only the threads you actually fixed"
has "disagreement replies but leaves the thread open" "$body" "leave the thread open"
has "the threadless kinds get one consolidated comment" "$body" "in a single comment"

# --- busy is not a gate -----------------------------------------------------
# The inversion. The old program refused anything that was not positively
# `idle`, because typing into a busy pane was unsafe. Claude Code reads a socket
# message between tool calls, so a busy session is a normal target and the
# status field is not consulted at all.

printf 'busy is not a gate\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-2"
SOCKP="$TMP/s2.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100 busy
make_job
# `out` is deliberately not captured: the assertions below read the job and the
# wire, and the reason settle's result is checked is the one arrange_and_deliver
# states -- an unchecked timeout makes the NEXT assertion read an empty file and
# fail as though the wire format were wrong.
run >/dev/null
settle "$WIRE" || no "nothing reached the socket (busy)"
eq "a busy session is delivered to" "delivered" "$(job .status)"
eq "the line still arrived" "user" "$(jq -r .type <"$WIRE" 2>/dev/null)"

# An unrecognised status is not a reason to hold either -- there is nothing to
# recognise. This is the opposite of the old rule and is stated on purpose.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-3"
SOCKP="$TMP/s3.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100 some-future-status
make_job
run >/dev/null
settle "$WIRE" || no "nothing reached the socket (unknown status)"
eq "an unknown status is delivered to" "delivered" "$(job .status)"

# --- liveness ---------------------------------------------------------------

printf 'liveness\n'
# A registry file outlives the process that wrote it. Ranking is newest-first,
# so a stale file left by a dead session in the same worktree would shadow the
# live one and hold its job forever. Both entries here name the same worktree
# and the dead one is NEWER.
reset
DEAD=$(spawn_holder)
kill "$DEAD" 2>/dev/null
wait_dead "$DEAD" || no "the stale session's process did not exit"
ALIVE=$(spawn_holder)
WIRE="$TMP/wire-4"
SOCKP="$TMP/s4.sock"
DEADSOCK="$TMP/s4dead.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
listen "$DEADSOCK" "$TMP/wire-4dead" || no "dead listener came up"
session alive "$ALIVE" "$WT" "$SOCKP" 100
session stale "$DEAD" "$WT" "$DEADSOCK" 999
make_job
run >/dev/null
settle "$WIRE" || no "nothing reached the live session's socket"
eq "a dead newer session does not shadow a live one" "delivered" "$(job .status)"
eq "the live session got it" "user" "$(jq -r .type <"$WIRE" 2>/dev/null)"
eq "the dead session's socket got nothing" "" "$(cat "$TMP/wire-4dead" 2>/dev/null)"

# The socket file exists but nothing listens on it, so connecting is refused.
# `[ -S ]` passes, which means the only thing that can catch this is the post's
# exit status -- the one signal this design has, since the socket never replies.
# The job must be held with its items intact: the feedback was NOT sent, and the
# job is the only record that it is still owed.
reset
PID=$(spawn_holder)
listen "$TMP/s-refuse.sock" "$TMP/wire-refuse" || no "listener came up"
refuser=$(pgrep -f "nc -lU $TMP/s-refuse.sock" | head -1)
kill "$refuser" 2>/dev/null
wait_dead "$refuser" || no "the listener did not exit"
session live "$PID" "$WT" "$TMP/s-refuse.sock" 100
make_job
out=$(run)
eq "a refused socket holds the job" "pending" "$(job .status)"
eq "and keeps its items" "2" "$(job '.pending | length')"
has "and says the post failed" "$out" "could not post to"
has "the summary counts it as held" "$out" "held 1 job(s)"

# A session whose socket path names a file that is not there is not a target.
reset
PID=$(spawn_holder)
session nosock "$PID" "$WT" "$TMP/absent.sock" 100
make_job
out=$(run)
eq "a session with no socket holds" "pending" "$(job .status)"
eq "and keeps its items" "2" "$(job '.pending | length')"
has "and says why" "$out" "no live session"
# One session missing its socket file is ordinary, so this must NOT raise the
# schema alarm below -- the entry does carry the field.
case "$out" in
  *messagingSocketPath*) no "a missing socket file does not raise the schema alarm" "[$out]" ;;
  *) ok "a missing socket file does not raise the schema alarm" ;;
esac

# The registry field disappearing is the failure that would otherwise be
# invisible: the list comes back empty, which looks exactly like "nothing is
# running", so every job holds as "no live session" and the pipeline stops for
# good in silence. Entries existing while none carries the field is the shape
# that tells the two apart.
reset
PID=$(spawn_holder)
jq -n --argjson pid "$PID" --arg cwd "$WT" \
  '{pid:$pid, sessionId:"s", name:"s", cwd:$cwd, kind:"interactive",
    startedAt:100, status:"idle", inboxSocket:"/renamed/away.sock"}' >"$SESS/renamed.json"
make_job
out=$(run)
eq "a renamed socket field still holds the job" "pending" "$(job .status)"
has "it names the field" "$out" "messagingSocketPath"
has "it says delivery is dead, not just this job" "$out" "Nothing can be delivered"
has "it names both causes rather than asserting one" "$out" "bare mode"

# Only INTERACTIVE sessions are targets, and that predicate exists twice -- once
# in live_sessions_json's slurp and once inside session_in_worktree. The
# duplication means a regression in one is masked by the other, which is exactly
# why neither was pinned: a tidying pass that consolidates them could drop both
# with nothing going red. The consequence is not cosmetic. The `--bg` resume
# fallback puts background sessions in this same registry, so losing the filter
# routes review feedback into an unattended agent editing code -- the one thing
# this program keeps behind PR_REVIEW_DISPATCH_RESUME=1 on purpose.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-kind"
SOCKP="$TMP/skind.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
# Live pid, real socket, right worktree -- the only disqualifying thing is .kind.
jq '.kind = "background"' "$SESS/live.json" >"$TMP/k.json"
mv "$TMP/k.json" "$SESS/live.json"
make_job
out=$(run)
eq "a non-interactive session is not a target" "pending" "$(job .status)"
eq "nothing was sent to it" "" "$(cat "$WIRE" 2>/dev/null)"
has "and it reports no live session" "$out" "no live session"
# It must also not trip the schema alarm: the entry is perfectly well-formed, it
# is simply not the kind of session this delivers to.
case "$out" in
  *messagingSocketPath*) no "a non-interactive session does not raise the schema alarm" "[$out]" ;;
  *) ok "a non-interactive session does not raise the schema alarm" ;;
esac

# The registry directory being absent is the other way the lookup can go blind,
# and its diagnostic is the only thing that would ever point at
# CLAUDE_SESSIONS_DIR. The empty-queue case further down asserts this stays
# SILENT on an idle tick -- but the early exit sits before the check, so that
# assertion never reaches the warning at all and the warning itself was
# unexercised. This is the other half: with something actually owed, it must speak.
reset
make_job
out=$(CLAUDE_SESSIONS_DIR="$TMP/no-such-dir" PATH="$STUB:$PATH" \
  PR_REVIEW_WATCH_STATE_DIR="$STATE" "$DISPATCH" 2>&1)
eq "a missing registry dir still holds the job" "pending" "$(job .status)"
has "it names the directory" "$out" "$TMP/no-such-dir"
has "it names the override" "$out" "CLAUDE_SESSIONS_DIR"

# --- a queue with more than one job -----------------------------------------
# Everything above runs with exactly one job, which left the program's actual
# subject -- a QUEUE -- untested: the loop, both counters, the summary, and a run
# where one job succeeds and another does not.

printf 'multiple jobs\n'
reset
INNER=$(spawn_holder)
OUTER=$(spawn_holder)
listen "$TMP/s-in.sock" "$TMP/wire-in" || no "inner listener came up"
listen "$TMP/s-out.sock" "$TMP/wire-out" || no "outer listener came up"
# The INNER session is deliberately the NEWER one. Under the containment rule
# this replaced, the outer checkout is a string prefix of the inner worktree, so
# a job on the outer matched both and newest-won -- delivering to the wrong
# branch. Longest-prefix has to send each job to the session at its own worktree.
session outer "$OUTER" "$REPO" "$TMP/s-out.sock" 100
session inner "$INNER" "$WT" "$TMP/s-in.sock" 999
make_job "$WT" 42
make_job "$REPO" 43
out=$(run)
settle "$TMP/wire-in" || no "nothing reached the inner session"
settle "$TMP/wire-out" || no "nothing reached the outer session"
eq "both jobs are delivered" "delivered delivered" "$(jobf 42 .status) $(jobf 43 .status)"
has "the inner job went to the inner session" "$(jq -r .message.content <"$TMP/wire-in")" "pull/42"
has "the outer job went to the outer session" "$(jq -r .message.content <"$TMP/wire-out")" "pull/43"
has "the summary counts both" "$out" "delivered 2 job(s)"

# One delivered, one held in the same run: the ordinary state of a real queue,
# and the only case that exercises both counters at once.
printf 'mixed outcomes\n'
reset
PID=$(spawn_holder)
listen "$TMP/s-mix.sock" "$TMP/wire-mix" || no "listener came up"
session live "$PID" "$WT" "$TMP/s-mix.sock" 100
make_job "$WT" 42   # deliverable
make_job "$REPO" 43 # no session at the outer checkout this time
out=$(run)
settle "$TMP/wire-mix" || no "nothing reached the socket"
eq "the deliverable job is delivered" "delivered" "$(jobf 42 .status)"
eq "the undeliverable job is left queued" "pending" "$(jobf 43 .status)"
eq "and keeps its items" "2" "$(jobf 43 '.pending | length')"
has "the summary counts the delivery" "$out" "delivered 1 job(s)"
has "the summary counts the hold" "$out" "held 1 job(s)"

# --- worktree ownership -----------------------------------------------------
# The longest-prefix rule from pr-review-common.sh, which nesting makes
# load-bearing: `gw` puts every worktree under <checkout>/git-worktrees/, so
# containment alone would let the outer checkout claim every session below it.

printf 'worktree ownership\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-5"
SOCKP="$TMP/s5.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session inner "$PID" "$WT" "$SOCKP" 100
make_job "$REPO" # the job is on the OUTER checkout
out=$(run)
eq "a session in an inner worktree does not answer for the outer one" "pending" "$(job .status)"
eq "nothing was sent" "" "$(cat "$WIRE" 2>/dev/null)"

# A cwd DEEPER than the worktree root still belongs to it.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-6"
SOCKP="$TMP/s6.sock"
mkdir -p "$WT/src/deep"
listen "$SOCKP" "$WIRE" || no "listener came up"
session deep "$PID" "$WT/src/deep" "$SOCKP" 100
make_job
run >/dev/null
settle "$WIRE" || no "nothing reached the socket (deep cwd)"
eq "a cwd below the worktree root still belongs to it" "delivered" "$(job .status)"

# The registry's cwd is where the session was LAUNCHED; a Bash-tool `cd` (which
# is what `gw` is) never updates it. The session-cwd hook's record is what says
# where the session is now. This is the reported case: launched at the project
# root, PR opened from the worktree, job held as "no live session" forever.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-6b"
SOCKP="$TMP/s6b.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session moved "$PID" "$REPO" "$SOCKP" 100
jq -n --arg cwd "$WT" '{cwd:$cwd, since:200}' >"$CWDS/sess-$PID.json"
make_job
run >/dev/null
settle "$WIRE" || no "nothing reached the socket (moved session)"
eq "a session that cd'd into the worktree after launch receives its job" "delivered" "$(job .status)"

# And it no longer answers for the checkout it left. Its listener is spent on
# the delivery above, so a send here would fail rather than be captured: the
# status is the assertion.
make_job "$REPO" 43
out=$(run)
eq "nor does it answer for the checkout it was launched in" "pending" "$(jobf 43 .status)"
has "which holds as having no session" "$out" "hold  acme/widget#43: no live session"

# --- dry run ----------------------------------------------------------------

printf 'dry run\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-7"
SOCKP="$TMP/s7.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
out=$(run --dry-run)
has "reports what it would send" "$out" "send  acme/widget#42"
eq "sends nothing" "" "$(cat "$WIRE" 2>/dev/null)"
eq "leaves the job queued" "pending" "$(job .status)"
eq "writes no prompt file" "absent" "$([ -f "$STATE/jobs/acme__widget__42.prompt.md" ] || echo absent)"

# --- no session at all ------------------------------------------------------

printf 'no live session\n'
reset
make_job
out=$(run)
eq "holds by default" "pending" "$(job .status)"
has "names the opt-in" "$out" "PR_REVIEW_DISPATCH_RESUME=1"
eq "resume was not attempted" "absent" "$([ -f "$TMP/resume.log" ] || echo absent)"

reset
make_job
out=$(RESUME=1 run)
eq "resumes when asked" "delivered" "$(job .status)"
eq "and says so" "resume" "$(job .deliveredVia)"
has "passes the session id to claude" "$(cat "$TMP/resume.log")" "--resume sess-1"
# The resume path builds the same prompt and the same file as the socket path,
# and only the flags were pinned -- so a resume that handed claude an empty
# prompt, or wrote no file for it to read, would have passed.
has "and the prompt text as claude's argument" "$(cat "$TMP/resume.log")" "[pr-review-dispatch] New review feedback (2 items)"
eq "and writes the prompt file it points at" "present" \
  "$([ -f "$STATE/jobs/acme__widget__42.prompt.md" ] && echo present)"
has "which carries the feedback" "$(cat "$STATE/jobs/acme__widget__42.prompt.md" 2>/dev/null)" "CHANGES_REQUESTED"
# --bg is what keeps the resume from opening a TUI nobody is looking at, and the
# cwd is what makes claude find the conversation: sessions are stored per project
# directory, so a resume from anywhere else does not find sess-1 at all.
has "the resume runs in the background" "$(head -n 1 "$TMP/resume.log")" "--bg --resume sess-1"
eq "from the job's worktree" "cwd=$WT" "$(grep '^cwd=' "$TMP/resume.log")"

# The resume path has a dry-run guard of its own, separate from the socket
# path's. Without it, a dry run would start a real background session nobody
# asked for, and mark the job delivered on top.
reset
make_job
out=$(RESUME=1 run --dry-run)
has "a dry run reports the resume" "$out" "send  acme/widget#42: resuming sess-1"
eq "but starts no session" "absent" "$([ -f "$TMP/resume.log" ] || echo absent)"
eq "and leaves the job queued" "pending" "$(job .status)"
eq "and writes no prompt file" "absent" \
  "$([ -e "$STATE/jobs/acme__widget__42.prompt.md" ] || echo absent)"

# Without claude on PATH the resume cannot happen; it must say so and hold,
# not fail the run or mark anything. The real claude is on PATH on a dev
# machine, so the PATH here is built without it rather than inherited.
reset
make_job
nocl="$TMP/no-claude-bin"
mkdir -p "$nocl"
for tool in jq git nc socat; do
  p=$(command -v "$tool") && ln -sf "$p" "$nocl/$tool"
done
out=$(PATH="$nocl:/usr/bin:/bin" RESUMELOG="$TMP/resume.log" \
  PR_REVIEW_WATCH_STATE_DIR="$STATE" CLAUDE_SESSIONS_DIR="$SESS" \
  PR_REVIEW_DISPATCH_RESUME=1 "$DISPATCH" 2>&1)
rc=$?
has "with no claude on PATH it holds and says why" "$out" "claude is not on PATH, cannot resume"
eq "and exits 0" "0" "$rc"
eq "and the job stays queued" "pending" "$(job .status)"

# --- feedback that arrives while a delivery is in flight --------------------
# pr-review-watch appends to the same job file under its own lock, not this
# program's, so a poll can land between the prompt being written and the job
# being marked. Marking used to empty `pending` outright: the late item was in
# no prompt, yet left the queue with its id already in `seen`, so no later poll
# would ever queue it again -- feedback lost with nothing said anywhere.
printf 'feedback arriving mid-delivery\n'
reset
make_job
out=$(RESUME=1 RESUMEAPPEND="$STATE/jobs/acme__widget__42.json" run)
lacks "the late item was not in this delivery" "$(cat "$STATE/jobs/acme__widget__42.prompt.md" 2>/dev/null)" "dave"
has "which did carry the earlier items" "$(cat "$STATE/jobs/acme__widget__42.prompt.md" 2>/dev/null)" "carol"
eq "it stays pending for the next run" "issue:99" "$(job '[.pending[].id] | join(" ")')"
eq "the job is still queued" "pending" "$(job .status)"
eq "only what was delivered is counted" "2" "$(job .deliveredCount)"

# The next run delivers it, so the item is late rather than lost.
out=$(RESUME=1 run)
has "the next run delivers it" "$(cat "$STATE/jobs/acme__widget__42.prompt.md" 2>/dev/null)" "late"
eq "and the queue is then empty" "0" "$(job '.pending | length')"

# --- a prompt file that cannot be written ------------------------------------
# The message is only a pointer to the prompt file, so sending it after a failed
# write points the session at a file that is missing -- or, worse, at the
# previous delivery's file, read as if it were this one's feedback.
printf 'unwritable prompt file\n'
reset
make_job
mkdir "$STATE/jobs/acme__widget__42.prompt.md" # a directory: the write fails
out=$(RESUME=1 run)
eq "nothing is sent" "absent" "$([ -f "$TMP/resume.log" ] || echo absent)"
eq "the job stays queued" "pending" "$(job .status)"
eq "with its items" "2" "$(job '.pending | length')"
has "and the hold is reported" "$out" "hold  acme/widget#42: could not write"
rmdir "$STATE/jobs/acme__widget__42.prompt.md"

# The same on the socket path, which is the one most deliveries take: a live
# session must not be handed a pointer to a file that was never written.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-unwritable"
SOCKP="$TMP/sunw.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
mkdir "$STATE/jobs/acme__widget__42.prompt.md"
out=$(run)
eq "to a live session, nothing reaches the socket" "" "$(cat "$WIRE" 2>/dev/null)"
eq "the job stays queued" "pending" "$(job .status)"
has "and the hold is reported" "$out" "hold  acme/widget#42: could not write"
rmdir "$STATE/jobs/acme__widget__42.prompt.md"

# A branch that was merged and cleaned up takes its worktree with it (`gdmerged`
# removes it), and the job outlives that -- nothing in this pipeline expires one.
# The generic "no live session" line was wrong for it in a way that wasted the
# reader's time: it points at PR_REVIEW_DISPATCH_RESUME=1, which tests for this
# same directory and comes back to the same message, so the advice could never
# work. Asserted under RESUME=1 precisely because that is where it misled.
reset
make_job "$TMP/gone-worktree"
before=$(cat "$STATE/jobs/acme__widget__42.json")
out=$(RESUME=1 run)
# The watchers append to this file under their own locks, so a rewrite here
# could replace an item that landed in between -- one whose id is already in
# `seen`, and so never queued again. Remembering that the hold was said must
# therefore not touch the job at all.
eq "reporting the hold leaves the job file byte for byte" "$before" \
  "$(cat "$STATE/jobs/acme__widget__42.json")"
eq "a job whose worktree is gone holds" "pending" "$(job .status)"
eq "and keeps its items" "2" "$(job '.pending | length')"
has "it says the worktree is gone" "$out" "worktree $TMP/gone-worktree is gone"
eq "and does not attempt a resume" "absent" "$([ -f "$TMP/resume.log" ] || echo absent)"
# The advice that cannot work must not be given.
case "$out" in
  *PR_REVIEW_DISPATCH_RESUME=1*) no "it does not repeat advice that cannot apply" "[$out]" ;;
  *) ok "it does not repeat advice that cannot apply" ;;
esac

# That hold is said ONCE. Nothing expires such a job and nothing can ever deliver
# it, so repeating the line every 30 seconds wrote ~100 lines a tick on this
# machine (a 97 MB log) around the few holds that were news. The job itself is
# untouched: the queue is still the only copy of that feedback.
out=$(RESUME=1 run)
eq "the next run says nothing about it" "" "$out"
eq "the job is still queued" "pending" "$(job .status)"
eq "with its items" "2" "$(job '.pending | length')"
out=$(run --dry-run)
eq "nor does a dry run repeat it" "" "$out"

# Silence is for a worktree that is gone, not for the job: once the branch is
# checked out there again the job is back in play and holds for the ordinary
# reason, which CAN change.
mkdir -p "$TMP/gone-worktree"
out=$(run)
has "a worktree that came back is reported again" "$out" "hold  acme/widget#42: no live session"
/bin/rm -rf "$TMP/gone-worktree"
# Gone a second time is news a second time: "said once" is per disappearance.
out=$(run)
has "and its going away again is said again" "$out" "worktree $TMP/gone-worktree is gone"
out=$(run)
eq "and the second disappearance is said once, too" "" "$out"

# "Once" is per job. One job going quiet must not quiet another -- neither one
# in the same run, nor one whose worktree disappears later.
reset
make_job "$TMP/gone-a" 42
make_job "$TMP/gone-b" 43
out=$(run)
has "two gone jobs in one run: the first is reported" "$out" "hold  acme/widget#42: worktree $TMP/gone-a is gone"
has "and so is the second" "$out" "hold  acme/widget#43: worktree $TMP/gone-b is gone"
make_job "$TMP/gone-c" 44
out=$(run)
has "a job that goes later is reported while the others stay quiet" "$out" \
  "hold  acme/widget#44: worktree $TMP/gone-c is gone"
lacks "the first is not repeated" "$out" "acme/widget#42"
lacks "nor the second" "$out" "acme/widget#43"

# A path is data, not a field in a separator-delimited line: a backslash in it
# must not make the remembered job unreachable when its directory returns.
reset
make_job "$TMP/gone\\tree"
run >/dev/null
mkdir -p "$TMP/gone\\tree"
out=$(run)
has "a returned worktree with a backslash in its path is back in play" "$out" \
  "hold  acme/widget#42: no live session"
/bin/rm -rf "$TMP/gone\\tree"

# A dry run reports the hold without recording that it was said, or the real
# run after it would stay silent about a job nobody was told of.
reset
make_job "$TMP/gone-worktree"
run --dry-run >/dev/null
out=$(run)
has "a dry run does not use up the one report" "$out" "worktree $TMP/gone-worktree is gone"

# Both detectors queue with a null sessionId when no session was live, so this
# is the common shape under RESUME=1 -- where advice to set RESUME=1 is circular.
reset
make_job
jq '.sessionId = null' "$STATE/jobs/acme__widget__42.json" >"$TMP/j" && mv "$TMP/j" "$STATE/jobs/acme__widget__42.json"
out=$(RESUME=1 run)
eq "a job naming no session holds under RESUME=1" "pending" "$(job .status)"
has "it says there is no session to resume" "$out" "the job names none to resume"
lacks "and does not point at the variable already set" "$out" "set PR_REVIEW_DISPATCH_RESUME=1"

# A failed resume must leave the job queued -- it is the only copy.
reset
make_job
: >"$TMP/resume.fail"
out=$(RESUME=1 run)
eq "a failed resume holds the job" "pending" "$(job .status)"
has "and says so" "$out" "claude --bg --resume failed"

# --- empty queue ------------------------------------------------------------

# --- bookkeeping that cannot be written -------------------------------------
# The worst outcome available: the message is already gone, so a job that cannot
# be marked is re-sent on every subsequent run -- every 30s under launchd,
# forever, into somebody's live session. Nothing can prevent it (recording
# "delivered" anywhere means writing to the state directory that just refused a
# write), so the contract is that it is reported loudly rather than swallowed.

printf 'unmarkable job\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-8"
SOCKP="$TMP/s8.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
# The prompt file already exists and stays writable, so marking -- the rename of
# the job's .tmp into the directory -- is the ONLY write that fails. Without it
# the prompt write failed too and the case asserted a message pointing at a
# file that was never written.
: >"$STATE/jobs/acme__widget__42.prompt.md"
chmod 500 "$STATE/jobs" # writable job and prompt files, unwritable directory
out=$(run 2>&1)
settle "$WIRE"
chmod 700 "$STATE/jobs"
eq "the message still went out" "user" "$(jq -r .type <"$WIRE" 2>/dev/null)"
has "pointing at a prompt that was written" \
  "$(cat "$STATE/jobs/acme__widget__42.prompt.md")" "CHANGES_REQUESTED"
has "the failure is reported" "$out" "could not be marked"
has "it names the consequence" "$out" "WILL be sent again"
eq "no .tmp file is left behind" "" "$(ls "$STATE"/jobs/*.tmp 2>/dev/null)"

# --- a job file that is not a job -------------------------------------------
# The queue is a directory anything can end up in: a truncated write, an editor's
# leftover, a hand-edit that lost a brace. `jq` fails on it and the scan's
# `|| echo 0` swallows that, which is the right answer -- but only if the REST of
# the queue still goes out. One corrupt file must not take the pipeline down.

printf 'corrupt job\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-bad"
SOCKP="$TMP/sbad.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
printf 'not json at all\n' >"$STATE/jobs/acme__widget__41.json"
make_job
out=$(run)
settle "$WIRE" || no "nothing reached the socket past the corrupt file"
eq "the valid job is still delivered" "delivered" "$(job .status)"
eq "the corrupt file is left alone" "not json at all" "$(cat "$STATE/jobs/acme__widget__41.json")"
has "and the run reports only the real one" "$out" "delivered 1 job(s)"

# The same holds for the session registry, which is no less a directory anything
# can end up in -- and whose files outlive their processes, so a truncated one
# can sit there for good. Read as one slurp, a single unparsable file emptied the
# whole registry: every job held as "no live session", and with no entries left
# the schema alarm stayed quiet too.
printf 'corrupt registry file\n'
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-badsess"
SOCKP="$TMP/sbadsess.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
printf '{"pid": 1, "cwd": "/trunc' >"$SESS/truncated.json"
make_job
out=$(run)
settle "$WIRE" || no "nothing reached the socket past the corrupt registry file"
eq "a corrupt registry file does not hide a live session" "delivered" "$(job .status)"
eq "the corrupt registry file is left alone" '{"pid": 1, "cwd": "/trunc' "$(cat "$SESS/truncated.json")"

# --- two sessions in one worktree -------------------------------------------
# Arbitrary but documented: pr-review-common.sh takes the NEWEST. Two sessions in
# one worktree already break the one-writer rule the pipeline is built on, so
# there is no better answer to pick -- only a stated one, which is worth pinning
# so it cannot drift into "whichever the glob happened to yield".

printf 'two sessions, one worktree\n'
reset
OLD=$(spawn_holder)
NEW=$(spawn_holder)
listen "$TMP/s-old.sock" "$TMP/wire-old" || no "old listener came up"
listen "$TMP/s-new.sock" "$TMP/wire-new" || no "new listener came up"
session older "$OLD" "$WT" "$TMP/s-old.sock" 100
session newer "$NEW" "$WT" "$TMP/s-new.sock" 999
make_job
run >/dev/null
settle "$TMP/wire-new" || no "nothing reached the newer session"
eq "the newest session wins" "user" "$(jq -r .type <"$TMP/wire-new" 2>/dev/null)"
eq "and the older one gets nothing" "" "$(cat "$TMP/wire-old" 2>/dev/null)"

printf 'empty queue\n'
reset
out=$(run)
rc=$?
eq "exits 0 with nothing to do" "0" "$rc"
eq "and says nothing" "" "$out"

# Silence on an idle tick has to hold even when the registry is broken, and this
# is a real consequence rather than tidiness: launchd runs this every 30s with
# stdout and stderr going to one log file, and these diagnostics are per-run, not
# per-job. Emitting them on empty ticks would write thousands of lines a day and
# bury the occurrence that matters.
reset
PID=$(spawn_holder)
jq -n --argjson pid "$PID" --arg cwd "$WT" \
  '{pid:$pid, sessionId:"s", name:"s", cwd:$cwd, kind:"interactive",
    startedAt:100, status:"idle", inboxSocket:"/renamed/away.sock"}' >"$SESS/renamed.json"
out=$(run)
eq "a broken registry stays quiet while the queue is empty" "" "$out"

# Same for the missing-directory warning, which is also per-run.
reset
out=$(CLAUDE_SESSIONS_DIR="$TMP/no-such-dir" PATH="$STUB:$PATH" \
  PR_REVIEW_WATCH_STATE_DIR="$STATE" "$DISPATCH" 2>&1)
eq "a missing registry dir stays quiet while the queue is empty" "" "$out"

# --- the lock ---------------------------------------------------------------
# take_lock/release_lock live in pr-review-common.sh, which has no suite of its
# own, so neither program pinned them. launchd fires this every 30 seconds and
# does not care that the previous run is still going, so overlapping runs are the
# normal case, not an edge one -- and both failure directions are silent and
# unrecoverable by retrying. Refusing to steal a dead holder's lock stops the
# pipeline FOREVER (the program exits 0 when it cannot take it, so there is no
# output anywhere); stealing a live one lets two runs deliver the same job twice.
#
# The lock is taken BEFORE the "is anything pending" scan, so these cases need a
# real job to prove the run got no further than the lock.

printf 'lock\n'
LOCK="$STATE/.dispatch-lock"

# A live holder: skip, silently, touching nothing.
reset
HOLDER=$(spawn_holder)
PID=$(spawn_holder)
WIRE="$TMP/wire-lock"
SOCKP="$TMP/slock.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
mkdir -p "$LOCK"
printf '%s' "$HOLDER" >"$LOCK/pid"
out=$(run)
rc=$?
eq "a live holder makes the run exit 0" "0" "$rc"
eq "and say nothing" "" "$out"
eq "and deliver nothing" "" "$(cat "$WIRE" 2>/dev/null)"
eq "the job is left queued" "pending" "$(job .status)"
# A run that skipped must NOT free somebody else's lock on its way out, or a busy
# machine would hand the lock to whoever asked next and the single-holder rule
# would mean nothing. Two things enforce that and the assertion is on the outcome
# rather than either of them: this program installs the EXIT trap only AFTER
# take_lock succeeds, so a skipped run has no trap at all, and release_lock
# refuses to act unless the pid file names the caller. Removing only the pid
# check therefore leaves this green -- which is the point of asserting on the
# lock file instead of on the mechanism.
eq "and the holder's lock survives" "$HOLDER" "$(cat "$LOCK/pid" 2>/dev/null)"

# A dead holder's lock is stolen rather than honoured forever.
kill "$HOLDER" 2>/dev/null
wait_dead "$HOLDER" || no "the lock holder did not exit"
out=$(run)
settle "$WIRE" || no "nothing reached the socket after stealing the lock"
eq "a dead holder's lock is stolen" "delivered" "$(job .status)"
has "and the delivery is reported" "$out" "send  acme/widget#42"
# Released on the way out, or the next run would have to steal from a pid that no
# longer exists -- which works, but only because of the fallback above.
eq "the lock is released afterwards" "absent" "$([ -d "$LOCK" ] || echo absent)"

# --- the socat branch -------------------------------------------------------
# Auto-detection picks `nc` on every machine this runs on, so socat was a
# portability measure that had never once executed. Driven against a stub, the
# assertion is on the command line the script decides -- the part it owns -- the
# same reasoning bin/tmux-popup.test.sh applies to its own stubbed tmux.

printf 'socat branch\n'
reset
cat >"$STUB/socat" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" > "$SOCATARGV"
cat > "$SOCATBODY"
EOF
chmod +x "$STUB/socat"
PID=$(spawn_holder)
# A real socket still has to exist: the script requires `[ -S ]` before posting,
# and the stub standing in for socat never connects to it.
listen "$TMP/s-socat.sock" "$TMP/wire-socat" || no "listener came up"
session live "$PID" "$WT" "$TMP/s-socat.sock" 100
make_job
out=$(PATH="$STUB:$PATH" SOCATARGV="$TMP/socat.argv" SOCATBODY="$TMP/socat.body" \
  RESUMELOG="$TMP/resume.log" RESUMEFAIL="$TMP/resume.fail" \
  PR_REVIEW_WATCH_STATE_DIR="$STATE" CLAUDE_SESSIONS_DIR="$SESS" \
  PR_REVIEW_DISPATCH_SOCK_TOOL=socat "$DISPATCH" 2>&1)
eq "socat is invoked with UNIX-CONNECT and the session's socket" \
  "-t 5 - UNIX-CONNECT:$TMP/s-socat.sock" "$(cat "$TMP/socat.argv" 2>/dev/null)"
eq "it is handed the same one-line envelope" "user" \
  "$(jq -r .type <"$TMP/socat.body" 2>/dev/null)"
eq "the job is marked delivered through that branch" "delivered" "$(job .status)"
has "the run reports the send" "$out" "send  acme/widget#42"
/bin/rm -f "$STUB/socat"

# An explicit choice that is not installed must fail loudly, not fall back to the
# other tool: a silent fallback would make the override look honoured when it was
# not, which is the whole reason to set it.
#
# "Not installed" is made true rather than assumed: socat is in Brewfile-others
# for every non-mac machine, so the developer's PATH may well carry one.
no_socat_path=$(printf '%s' "$PATH" | tr ':' '\n' | while IFS= read -r d; do
  [ -n "$d" ] && [ ! -x "$d/socat" ] && printf '%s:' "$d"
done)
out=$(PATH="$STUB:${no_socat_path%:}" PR_REVIEW_WATCH_STATE_DIR="$STATE" \
  PR_REVIEW_DISPATCH_SOCK_TOOL=socat "$DISPATCH" 2>&1)
rc=$?
eq "an uninstalled override exits non-zero" "1" "$rc"
has "and names it" "$out" "PR_REVIEW_DISPATCH_SOCK_TOOL=socat is not installed"

out=$(PATH="$STUB:$PATH" PR_REVIEW_WATCH_STATE_DIR="$STATE" \
  PR_REVIEW_DISPATCH_SOCK_TOOL=telnet "$DISPATCH" 2>&1)
rc=$?
eq "an unknown override exits non-zero" "1" "$rc"
has "and says what is allowed" "$out" "must be nc or socat"

# The other half of the seam. Naming the tool auto-detection would have picked
# anyway has to be a no-op, not a second code path -- otherwise the override is
# only usable for escaping to socat, which is half of what it is for.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-nc"
SOCKP="$TMP/snc.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
PR_REVIEW_DISPATCH_SOCK_TOOL=nc run >/dev/null
settle "$WIRE" || no "nothing reached the socket (explicit nc)"
eq "naming nc explicitly changes nothing" "user" "$(jq -r .type <"$WIRE" 2>/dev/null)"
eq "and delivers" "delivered" "$(job .status)"
# bash keeps a `VAR=x func` assignment set after the call returns, unlike the
# same prefix on an external command -- so it has to be cleared, or every group
# below this one silently runs with the override in place.
unset PR_REVIEW_DISPATCH_SOCK_TOOL

# --- nc closes on EOF -------------------------------------------------------
# Linux's netcat-openbsd does not close the connection when stdin ends: without
# -N it idles out the whole `-w 5`, so every delivery took 5 s on Linux (21 of
# them were 105 s of this suite on CI) while macOS's nc returned at once. But
# macOS's -N is a different option that TAKES AN ARGUMENT (num_probes), so
# `nc -N -U` there would consume -U and break delivery on the platform that runs
# this in production. The flag is therefore decided from the nc's own help, and
# both variants are pinned here with stubs, since a Linux runner can only ever
# exercise one of them for real.

printf 'nc close on EOF\n'
# stub_nc <help line for -N> -- an nc whose help carries that -N line, recording
# its argv when it is used to send.
stub_nc() {
  cat >"$STUB/nc" <<EOF
#!/bin/bash
if [ "\$1" = -h ]; then
  printf 'usage: nc [options]\n\t%s\n\t-U\t\tUse UNIX domain socket\n' '$1' >&2
  exit 1
fi
printf '%s\n' "\$*" >"\$NCARGV"
cat >/dev/null
EOF
  chmod +x "$STUB/nc"
}
# Sets ncargv rather than printing it: called as $(...), the listener's pid would
# be recorded in a subshell and never reach cleanup.
nc_argv_for() { # nc_argv_for <help line> -- the argv dispatch sends with
  reset
  stub_nc "$1"
  PID=$(spawn_holder)
  listen "$TMP/s-ncstub.sock" "$TMP/wire-ncstub" || no "listener came up"
  session live "$PID" "$WT" "$TMP/s-ncstub.sock" 100
  make_job
  /bin/rm -f "$TMP/nc.argv"
  PATH="$STUB:$PATH" NCARGV="$TMP/nc.argv" \
    PR_REVIEW_WATCH_STATE_DIR="$STATE" CLAUDE_SESSIONS_DIR="$SESS" \
    "$DISPATCH" >/dev/null 2>&1
  ncargv=$(cat "$TMP/nc.argv" 2>/dev/null)
  /bin/rm -f "$STUB/nc"
}
nc_argv_for '-N		Shutdown the network socket after EOF on stdin'
eq "an nc whose -N shuts down on EOF (Linux) is given -N" \
  "-N -U -w 5 $TMP/s-ncstub.sock" "$ncargv"
nc_argv_for '-N num_probes                 Number of probes to send before generating a write timeout event'
eq "an nc whose -N takes num_probes (macOS) is not" \
  "-U -w 5 $TMP/s-ncstub.sock" "$ncargv"
# The rule is "only when -N is described as a shutdown", not "unless it is the
# macOS one": an nc with no -N at all (ncat installed as nc), or a probe that
# printed nothing, must not be handed a flag it would reject on every run.
nc_argv_for '-n		Suppress name/port resolutions'
eq "an nc with no -N at all is not" \
  "-U -w 5 $TMP/s-ncstub.sock" "$ncargv"

# The property itself, against whatever nc this machine really has: once the
# peer closes, the delivery returns. A peer that keeps the connection still
# meets the -w 5 bound, as before. The cut is 5 s because a regression cannot
# come in under it -- nc waits out the full -w first -- so everything below it
# is pass budget for the rest of the run (jq, git, the lock), which a slow
# emulated container needs. SECONDS counts whole seconds, which is fine for a
# 0 s against 5 s gap.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-eof"
SOCKP="$TMP/seof.sock"
listen "$SOCKP" "$WIRE" || no "listener came up"
session live "$PID" "$WT" "$SOCKP" 100
make_job
started=$SECONDS
run >/dev/null
took=$((SECONDS - started))
settle "$WIRE" || no "nothing reached the socket (eof)"
eq "the line is delivered" "user" "$(jq -r .type <"$WIRE" 2>/dev/null)"
if [ "$took" -lt 5 ]; then
  ok "a delivery returns once the peer closes (${took}s)"
else
  no "a delivery returns once the peer closes" "took ${took}s; nc idled out -w instead of closing on EOF"
fi

# --- argument handling ------------------------------------------------------
# `usage()` reproduces the header with `sed -n '2,/^set -uo/p'`, so it silently
# produces garbage if the header's shape changes. Nothing else would notice.

printf 'arguments\n'
out=$(run --help)
rc=$?
eq "--help exits 0" "0" "$rc"
has "it prints the usage section" "$out" "pr-review-dispatch --dry-run"
has "it strips the comment markers" "$out" "Stage 2 of the pipeline"
case "$out" in
  *'set -uo'*) no "--help stops before the code" "[$out]" ;;
  *) ok "--help stops before the code" ;;
esac

out=$(run -h)
rc=$?
eq "-h is the same door" "0" "$rc"
has "and prints the same thing" "$out" "pr-review-dispatch --dry-run"

out=$(run --nonsense 2>&1)
rc=$?
eq "an unknown argument exits non-zero" "1" "$rc"
has "and names it" "$out" "unknown argument: --nonsense"

# --- deliveredCount accumulates ---------------------------------------------
# `(.deliveredCount // 0) + (.pending | length)` only means anything on a second
# delivery, which nothing reached: every case asserted the first one's value.

printf 'repeat delivery\n'
arrange_and_deliver 9
eq "the first delivery counts its items" "2" "$(job .deliveredCount)"
# The watcher's job: new feedback lands on a job already marked delivered.
jq '.pending = [{id:"issue:99", kind:"issue", author:"dave", state:null,
                 path:null, line:null, body:"one more", at:"z"}]
    | .status = "pending"' "$STATE/jobs/acme__widget__42.json" >"$TMP/re.json"
mv "$TMP/re.json" "$STATE/jobs/acme__widget__42.json"
listen "$TMP/s9b.sock" "$TMP/wire-9b" || no "second listener came up"
session live "$PID" "$WT" "$TMP/s9b.sock" 100
out=$(run)
settle "$TMP/wire-9b" || no "nothing reached the socket"
eq "the second delivery adds to the count" "3" "$(job .deliveredCount)"
eq "and empties pending again" "0" "$(job '.pending | length')"
eq "seen still survives" "review:11 issue:31" "$(job '.seen | join(" ")')"

# --- conflict jobs ----------------------------------------------------------
# pr-state-watch feeds the SAME queue with a second job kind, and delivery is
# deliberately shared: a conflict and a review are both "something happened on
# your PR that this session has to act on", and the socket, the liveness rules
# and the queue semantics are identical.
#
# What is NOT identical is the payload, and that is what these pin. A conflict
# carries no prose from anybody -- GitHub only ever said CONFLICTING -- so the
# prompt file is written here rather than relayed, which makes it the one piece
# of text in this pipeline that can be wrong without any upstream to blame.

printf 'conflict jobs\n'

make_conflict_job() {
  jq -n --arg wt "$WT" '{
    kind:"conflict",
    repo:"acme/widget", pr:42, url:"https://github.com/acme/widget/pull/42",
    title:"a title", branch:"feature/x", base:"trunk", worktree:$wt,
    sessionId:"sess-1", status:"pending", conflictHead:"deadbee",
    pending:[{id:"conflict:deadbee", kind:"conflict", branch:"feature/x",
              base:"trunk", head:"deadbee", at:"2026-09-07T10:00:00Z"}],
    updatedAt:"2026-09-07T10:00:00Z"}' >"$STATE/jobs/acme__widget__42__conflict.json"
}
cjob() { jq -r "$1" "$STATE/jobs/acme__widget__42__conflict.json"; }

reset
PID=$(spawn_holder)
WIRE="$TMP/wire-conflict"
listen "$TMP/sconflict.sock" "$WIRE" || no "listener came up (conflict)"
session live "$PID" "$WT" "$TMP/sconflict.sock" 100
make_conflict_job
out=$(run)
settle "$WIRE" || no "nothing reached the socket (conflict)"

eq "a conflict job is delivered like any other" "delivered" "$(cjob .status)"
has "and reported" "$out" "send  acme/widget#42"

# The FIRST line is the whole preview the receiving terminal shows until a human
# expands it, so it has to say which of the two detectors spoke. Sharing
# pr-review-dispatch's prefix would make a conflict read as a review comment in
# the only text most deliveries are ever judged by.
msg=$(jq -r .message.content <"$WIRE")
first=$(printf '%s' "$msg" | head -1)
has "the preview line names the conflict detector" "$first" "[pr-state-watch]"
has "and says the PR no longer merges" "$first" "no longer merges into trunk"
has "the peer framing is still corrected" "$msg" "not sent by another agent"

PROMPT="$STATE/jobs/acme__widget__42__conflict.prompt.md"
eq "a prompt file is written beside the job" "yes" "$([ -f "$PROMPT" ] && echo yes)"
# A conflict job carries no reviewer prose and no thread, so the reply-and-resolve
# instruction would be an order to answer comments that do not exist.
lacks "a conflict prompt carries no reply instruction" "$(cat "$PROMPT")" "Reply on the PR"
body=$(cat "$PROMPT")

# The base branch is taken from the JOB, not hardcoded to main. A repo whose
# default branch is anything else would otherwise be told to merge a ref that
# does not exist -- and `git fetch origin main` failing is the kind of error a
# session works around instead of reporting.
has "the merge targets the job's own base branch" "$body" "git merge origin/trunk"
has "and fetches that same branch" "$body" "git fetch origin trunk"
case "$body" in
  *"origin/main"*) no "no main is hardcoded anywhere" "[$body]" ;;
  *) ok "no main is hardcoded anywhere" ;;
esac

# The two instructions that exist to prevent damage rather than to describe work.
#
# The clean-worktree stop is first because this arrives UNANNOUNCED in the middle
# of whatever the session was doing: `git merge` over uncommitted changes either
# refuses or entangles them with conflict markers, and this line is the only
# thing between an automated convenience and a lost afternoon.
has "it stops on a dirty worktree" "$body" "git status --short"
has "and forbids stashing on its own" "$body" "do not stash it on your own"
# Merge, not rebase, and not left to taste: inline review comments are anchored
# to commits, so a rebase plus force-push detaches every one of them -- on
# exactly the PRs this pipeline exists to serve.
has "it rules out rebase explicitly" "$body" "merge, never rebase"
case "$body" in
  *"force-with-lease"* | *"push --force"* | *"push -f"*) no "no force-push is suggested" "[$body]" ;;
  *) ok "no force-push is suggested" ;;
esac

# A review job delivered through the same code path must be unaffected. The kind
# is read as `.kind // "review"`, so every job pr-review-watch has ever written
# -- none of which carries the field -- still renders as a review.
reset
PID=$(spawn_holder)
WIRE="$TMP/wire-kindless"
listen "$TMP/skindless.sock" "$WIRE" || no "listener came up (kindless)"
session live "$PID" "$WT" "$TMP/skindless.sock" 100
make_job
eq "a queued review job carries no kind at all" "null" "$(job '.kind')"
out=$(run)
settle "$WIRE" || no "nothing reached the socket (kindless)"
first=$(jq -r .message.content <"$WIRE" | head -1)
has "so it still renders as review feedback" "$first" "[pr-review-dispatch] New review feedback"
has "and its prompt file is the review shape" \
  "$(cat "$STATE/jobs/acme__widget__42.prompt.md")" "# Review feedback on"

# --- ci jobs ----------------------------------------------------------------
# The third job kind, from the same detector as the conflict one. Like a
# conflict and unlike a review it carries no prose from anybody, so this prompt
# is written here too -- but it is the one that asks a session to CHANGE CODE on
# evidence it has not read yet, which is why the two prohibitions below matter
# more than anything else in the file.

printf 'ci jobs\n'

make_ci_job() {
  jq -n --arg wt "$WT" '{
    kind:"ci",
    repo:"acme/widget", pr:42, url:"https://github.com/acme/widget/pull/42",
    title:"a title", branch:"feature/x", worktree:$wt,
    sessionId:"sess-1", status:"pending", ciHead:"deadbee",
    pending:[{id:"ci:deadbee", kind:"ci", branch:"feature/x", head:"deadbee",
              checks:["lint","unit (3/4)"], at:"2026-09-07T10:00:00Z"}],
    updatedAt:"2026-09-07T10:00:00Z"}' >"$STATE/jobs/acme__widget__42__ci.json"
}
cijob() { jq -r "$1" "$STATE/jobs/acme__widget__42__ci.json"; }

reset
PID=$(spawn_holder)
WIRE="$TMP/wire-ci"
listen "$TMP/sci.sock" "$WIRE" || no "listener came up (ci)"
session live "$PID" "$WT" "$TMP/sci.sock" 100
make_ci_job
out=$(run)
settle "$WIRE" || no "nothing reached the socket (ci)"

eq "a ci job is delivered like any other" "delivered" "$(cijob .status)"

msg=$(jq -r .message.content <"$WIRE")
first=$(printf '%s' "$msg" | head -1)
has "the preview line names the detector" "$first" "[pr-state-watch]"
has "and says what is wrong" "$first" "checks are failing"

PROMPT="$STATE/jobs/acme__widget__42__ci.prompt.md"
eq "a prompt file is written beside the job" "yes" "$([ -f "$PROMPT" ] && echo yes)"
body=$(cat "$PROMPT")

# Naming them is the difference between "CI is red" and a starting point. The
# detector already knows, and the session would otherwise spend a tool call
# asking GitHub what this file could have said.
has "it names each failing check" "$body" "lint"
has "including one with awkward characters" "$body" "unit (3/4)"

# Same unannounced-arrival hazard as the conflict prompt: this lands mid-turn in
# a worktree that may have uncommitted work in it.
has "it stops on a dirty worktree" "$body" "git status --short"

# THE prohibition. This repository treats tests as the specification of
# behaviour, and the cheapest way to make a red check green is to weaken the
# thing that went red. A session told only "make CI pass" has every incentive to
# do exactly that, so the instruction has to rule it out in words.
has "it forbids weakening the test to make it pass" "$body" "Never make a check pass by weakening"

# Flake judgement stays with the session, because it is the only party that can
# read the log. The detector deliberately does not re-run anything: that would
# put a cron job in the business of writing to GitHub.
has "it says to re-run a flake rather than invent a fix" "$body" "re-run"

# A ci job has no reviewer and no thread, exactly like a conflict job.
lacks "a ci prompt carries no reply instruction" "$body" "Reply on the PR"

# --- merged jobs ------------------------------------------------------------
# The fourth kind. It asks the session to CHANGE NOTHING: say what this session
# is leaving undone, and whether ending it would lose anything. Ending it is the
# human's move -- a session cannot /exit itself -- so the prompt is a report,
# and the assertions are mostly about what it must not ask for.

printf 'merged jobs\n'

make_merged_job() {
  jq -n --arg wt "$WT" '{
    kind:"merged",
    repo:"acme/widget", pr:42, url:"https://github.com/acme/widget/pull/42",
    title:"a title", branch:"feature/x", worktree:$wt,
    sessionId:"sess-1", status:"pending", mergedHead:"deadbee",
    pending:[{id:"merged:deadbee", kind:"merged", branch:"feature/x", head:"deadbee",
              at:"2026-09-07T10:00:00Z"}],
    updatedAt:"2026-09-07T10:00:00Z"}' >"$STATE/jobs/acme__widget__42__merged.json"
}
mjob() { jq -r "$1" "$STATE/jobs/acme__widget__42__merged.json"; }

reset
PID=$(spawn_holder)
WIRE="$TMP/wire-merged"
listen "$TMP/smerged.sock" "$WIRE" || no "listener came up (merged)"
session live "$PID" "$WT" "$TMP/smerged.sock" 100
make_merged_job
out=$(run)
settle "$WIRE" || no "nothing reached the socket (merged)"

eq "a merged job is delivered like any other" "delivered" "$(mjob .status)"

msg=$(jq -r .message.content <"$WIRE")
first=$(printf '%s' "$msg" | head -1)
has "the preview line names the detector" "$first" "[pr-state-watch]"
# The notification the user asked for IS this line: it is all the terminal shows
# until expanded, so the fact of the merge has to be in it.
has "and says the PR was merged" "$first" "was merged"
has "the peer framing is still corrected" "$msg" "not sent by another agent"

PROMPT="$STATE/jobs/acme__widget__42__merged.prompt.md"
eq "a prompt file is written beside the job" "yes" "$([ -f "$PROMPT" ] && echo yes)"
body=$(cat "$PROMPT")

# What was noticed and left alone lives only in this conversation; the session
# ending takes it with it. So it is asked for before the safety check -- and the
# "nothing" escape is what keeps a model from padding the list to fill it.
has "it asks for what was found and left undone" "$body" "did not act on"
has "and allows the answer to be none" "$body" "say so in one line"

# The safety check is judged against what MERGED, not against the upstream: the
# remote branch is usually deleted on merge, so @{u} no longer exists, and a
# squash merge makes `git branch --merged` say no for a branch that is fully in.
has "it checks for uncommitted work" "$body" "git status --short"
has "and for commits the merge did not take" "$body" "git rev-list --count deadbee..HEAD"

# Everything this could plausibly tempt a model into is destructive and the
# human's to do. Ruled out in words, because nothing about "the PR merged"
# says otherwise.
has "it forbids cleaning up on its own" "$body" "Do not delete the branch or the worktree"
lacks "it does not suggest gdmerged" "$body" "gdmerged"
lacks "a merged prompt carries no reply instruction" "$body" "Reply on the PR"

# The one kind whose job answers itself. A merged job exists to get a worktree
# cleaned up; the worktree being gone before delivery means that happened, so
# the job is closed rather than held -- the generic rule for a gone worktree
# holds forever, every thirty seconds, and would do so here for no reason.
reset
make_merged_job
jq --arg wt "$TMP/no-such-worktree" '.worktree = $wt' "$STATE/jobs/acme__widget__42__merged.json" >"$TMP/mj.json"
mv "$TMP/mj.json" "$STATE/jobs/acme__widget__42__merged.json"
out=$(run --dry-run)
has "a dry run says it would close it" "$out" "close acme/widget#42"
eq "but leaves it as it was" "pending" "$(mjob .status)"
out=$(run)
eq "a merged job whose worktree is gone is closed" "cleaned" "$(mjob .status)"
eq "with nothing left owed" "0" "$(mjob '.pending | length')"
has "and the closing is said once" "$out" "close acme/widget#42"
lacks "and is not reported as held" "$out" "hold"

printf 'a library that cannot be loaded\n'
# Unchecked, the failed `.` left take_lock undefined; its 127 read as "lock
# held" and the run exited 0 having done nothing, every pass, indefinitely.
mkdir -p "$TMP/lonely"
/bin/cp "$REAL_DISPATCH" "$TMP/lonely/pr-review-dispatch"
out=$(DISPATCH="$TMP/lonely/pr-review-dispatch" run)
eq "a missing pr-review-common.sh exits 1" "1" "$?"
has "and names it" "$out" "cannot load"

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
