#!/bin/bash
#
# tmux-session-swap.test.sh
#
# Pins the invariant the script exists for: after a switch, every session has at
# most one client, and no client has been left without a session. tmux's own
# `w` breaks both halves at once -- it puts a second client on the chosen
# session and leaves the one you came from empty -- and neither is visible at
# the moment it happens. The tab you switched away from simply starts echoing
# somebody else's keystrokes some minutes later.
#
# Real throwaway server, real pty clients via script(1). A stubbed tmux could
# only check the command line the script decides, and the thing worth checking
# is the client-to-session mapping tmux is left holding. Isolation is
# TMUX_TMPDIR, not -L, because the script calls bare `tmux`; TMUX must be unset
# because tmux refuses a nested attach.

set -u
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/tmux-test-guard.sh" || exit 2
# shellcheck source=bin/test-lib.sh
. "$(dirname "$0")/test-lib.sh" || exit 2

DIR=$(mktemp -d)
export TMUX_TMPDIR="$DIR/tmux"
export XDG_STATE_HOME="$DIR/state"
unset TMUX TMUX_PANE
mkdir -p "$TMUX_TMPDIR"
SCRIPT="$(cd "$(dirname "$0")" && pwd)/tmux-session-swap"
IDLE='sleep 600'
CLIENT_PIDS=""

command -v tmux >/dev/null || {
  echo "tmux is required" >&2
  exit 1
}

# shellcheck disable=SC2329 # invoked by the EXIT trap below
cleanup() {
  for p in $CLIENT_PIDS; do kill "$p" 2>/dev/null; done
  tmux kill-server 2>/dev/null
  rm -rf "$DIR"
}
trap cleanup EXIT

# script(1) is the only way to hand tmux a pty, and its command-line differs
# between BSD (macOS: `script -q <file> <cmd...>`) and util-linux (CI:
# `script -qec "<cmd>" <file>`). Probe rather than branch on the platform --
# macOS also ships util-linux via Homebrew.
#
# TERM is supplied, and unconditionally. A GitHub runner provides none, and tmux
# then refuses the pty outright -- "open terminal failed: terminal does not
# support clear" -- which reaches this test only as `timed out attaching a client`
# after the wait loop below, so it reads as a swap bug rather than a missing
# variable. Reproduced in an ubuntu:24.04 container: identical failure with TERM
# unset, green with it set. The value is not a property of the developer's
# terminal, because the client being attached is tmux's own and not theirs.
if script -q /dev/null echo probe 2>/dev/null | grep -q probe; then
  in_pty() { env TERM=xterm-256color script -q /dev/null "$@" >/dev/null 2>&1 & }
else
  in_pty() { env TERM=xterm-256color script -qec "$*" /dev/null >/dev/null 2>&1 & }
fi

new_client() {
  in_pty tmux attach -t "=$1"
  CLIENT_PIDS="$CLIENT_PIDS $!"
  for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [ "$(tmux list-clients -f "#{==:#{client_session},$1}" -F x 2>/dev/null | wc -l)" -gt 0 ] && return 0
    sleep 0.2
  done
  echo "timed out attaching a client to $1" >&2
  return 1
}

tty_on() { tmux list-clients -f "#{==:#{client_session},$1}" -F '#{client_tty}' | head -1; }
where() { tmux list-clients -f "#{==:#{client_tty},$1}" -F '#{client_session}'; }
# Sessions holding more than one client, one per line. Must always be empty.
doubled() { tmux list-sessions -f '#{>:#{session_attached},1}' -F '#{session_name}'; }
# How many clients a session holds. Used where the interesting fact is that
# *somebody* moved, rather than which particular client did.
#
# list-sessions, not `display-message -p -t "=$1"`: display-message expands a
# session format against a *client*, so with nothing attached to the session it
# prints an empty string and exits 0 rather than "0". That reads as a passing
# comparison against another empty string, which is the wrong kind of quiet.
attached_on() { tmux list-sessions -f "#{==:#{session_name},$1}" -F '#{session_attached}'; }
# place <tty> <session> -- put a client where a case needs it, explicitly. Each
# case arranges its own starting positions rather than inheriting whatever the
# case before it left, so one failure stays one failure instead of turning the
# next case's expectations wrong too.
place() {
  tmux switch-client -c "$1" -t "=$2"
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ "$(where "$1")" = "$2" ] && return 0
    sleep 0.1
  done
  echo "could not place $1 on $2" >&2
  return 1
}

tmux -f /dev/null new-session -d -s alpha "$IDLE"
tmux set -g default-command "$IDLE"
tmux new-session -d -s bravo "$IDLE"
tmux new-session -d -s idle "$IDLE"

new_client alpha || exit 1
new_client bravo || exit 1
ttyA=$(tty_on alpha)
ttyB=$(tty_on bravo)

# The targets are the strings choose-tree substitutes for %% (window-tree.c):
# `=name:` for a session row, `=name:idx.` for a window row and `=name:idx.%id`
# for a pane row. A bare session name is NOT among them, and cases built on one
# would stay green under a session_of that parsed the string by hand.
win_idx=$(tmux list-windows -t '=alpha' -F '#{window_index}' | head -1)
pane_id=$(tmux list-panes -t '=alpha' -F '#{pane_id}' | head -1)

# --- picking a session another client holds: the two clients swap ------------
place "$ttyA" alpha
place "$ttyB" bravo
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go '=bravo:'
assert_eq "swap: the picker lands on its choice" "bravo" "$(where "$ttyA")"
assert_eq "swap: the incumbent takes the vacated one" "alpha" "$(where "$ttyB")"
assert_eq "swap: no session ends up with two clients" "" "$(doubled)"

# --- picking a free session: a plain move, nobody else is touched ------------
place "$ttyA" alpha
place "$ttyB" bravo
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go '=idle:'
assert_eq "free: the picker lands on its choice" "idle" "$(where "$ttyA")"
assert_eq "free: the other client is left alone" "bravo" "$(where "$ttyB")"
assert_eq "free: no session ends up with two clients" "" "$(doubled)"

# --- a window row and a pane row resolve to their session --------------------
place "$ttyA" idle
place "$ttyB" alpha
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go "=alpha:$win_idx."
assert_eq "window target: resolved to its session" "alpha" "$(where "$ttyA")"
assert_eq "window target: the incumbent was swapped" "idle" "$(where "$ttyB")"
assert_eq "window target: no session has two clients" "" "$(doubled)"

place "$ttyA" idle
place "$ttyB" alpha
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go "=alpha:$win_idx.$pane_id"
assert_eq "pane target: resolved to its session" "alpha" "$(where "$ttyA")"
assert_eq "pane target: the incumbent was swapped" "idle" "$(where "$ttyB")"

# --- picking the session you are already on is a no-op ----------------------
place "$ttyA" alpha
place "$ttyB" idle
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go '=alpha:'
assert_eq "same session: nothing moves" "alpha" "$(where "$ttyA")"
assert_eq "same session: the other client is left alone" "idle" "$(where "$ttyB")"
assert_eq "same session: no session has two clients" "" "$(doubled)"

# --- without an arm it degrades to a plain switch, not to nothing -----------
#
# The exit status proves nothing on its own: that branch ends in an
# unconditional `exit 0` and sends switch-client's own status to /dev/null, so
# an assertion on $? passes even when the branch does nothing whatsoever --
# confirmed by replacing its body with `:`, which left the suite green. What is
# actually observable is that the target session gains a client.
#
# The assertion is on the target, not on a particular tty, because *which*
# client moves is tmux's decision rather than this script's: there is no
# recorded tty to move, so `switch-client` with no -c resolves the current
# client itself (measured here: the most recently attached one).
#
# A session of its own, rather than one of the sessions above, so the case does
# not depend on where the previous cases happened to leave the two clients.
tmux new-session -d -s spare "$IDLE"
rm -f "$XDG_STATE_HOME/tmux-session-swap/armed"
before_spare=$(attached_on spare)
"$SCRIPT" go '=spare:' >/dev/null 2>&1
assert_eq "unarmed: the target session gains a client" "0 -> 1" "$before_spare -> $(attached_on spare)"

# --- a target that no longer exists is ignored rather than erroring ---------
place "$ttyA" alpha
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go '=no-such-session:' >/dev/null 2>&1
assert_eq "dead target: the picker did not move" "alpha" "$(where "$ttyA")"
# `go` consumes the arm, on every path. The dead-target branch used to return
# before reaching the removal, so a pick that resolved to nothing left the tty
# on disk. Harmless in the binding, which re-arms before every chooser, but it
# means the file no longer says "a chooser is open right now" -- and that is the
# only thing it is for.
assert_eq "dead target: the arm was consumed anyway" "gone" \
  "$([ -f "$XDG_STATE_HOME/tmux-session-swap/armed" ] && echo left-behind || echo gone)"

# An empty target is the other early exit, and it must consume the arm too.
# The binding always substitutes %%, so this is a direct call or a broken
# binding -- either way the file must stop claiming a chooser is open.
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go "" >/dev/null 2>&1
assert_eq "empty target: the arm was consumed anyway" "gone" \
  "$([ -f "$XDG_STATE_HOME/tmux-session-swap/armed" ] && echo left-behind || echo gone)"

# --- an unknown subcommand is a usage error ---------------------------------
# A silent exit 0 here would look exactly like a working key, which is the same
# reason bin/tmux-popup.test.sh pins its own usage path.
out=$("$SCRIPT" wobble 2>&1)
rc=$?
assert_eq "unknown subcommand: exits non-zero" "1" "$rc"
assert_eq "unknown subcommand: says how to call it" "usage" "$(case "$out" in *Usage*) echo usage ;; *) echo "silent: $out" ;; esac)"

# --- run through a link, as from ~/.local/bin --------------------------------
# The x workaround is a file beside the script, found through the link
# bin/init/links.sh makes. Called by its real path, as everywhere else here,
# a lookup that ignored the link would still pass.
# `kill 0` with nothing pending is defined only in that file: it must run,
# quietly and successfully, rather than fail as an unknown command.
mkdir -p "$DIR/linked"
ln -s "$SCRIPT" "$DIR/linked/tmux-session-swap"
out=$("$DIR/linked/tmux-session-swap" kill 0 2>&1)
rc=$?
assert_eq "through a link: the workaround file is found (kill runs, exit 0)" "0" "$rc"
assert_eq "through a link: and says nothing" "" "$out"

# --- more than one client on the chosen session ------------------------------
#
# The loop over clients_on() exists for this, and every case above exercises it
# with exactly one incumbent -- which the simplest possible wrong implementation
# (move the first one, ignore the rest) also handles. Two incumbents is not a
# contrived state: it is what tmux's own `w` produces, and what an earlier
# bin/tmux-track-session bug produced on reconnect, so the repair path is the
# reason to reach for this key rather than switch-client.
#
# What is promised here is about the *chosen* session, not about the whole
# server: every client that was on it is moved off, so the picker lands there
# alone. The doubling itself moves to the vacated session rather than being
# cured -- a one-for-one swap cannot turn three clients into three sessions --
# and asserting otherwise would pin behaviour this does not have.
tmux new-session -d -s crowd "$IDLE"
tmux new-session -d -s lonely "$IDLE"
new_client crowd || exit 1
ttyC=$(tty_on crowd) # read before crowd gains a second
tmux switch-client -c "$ttyB" -t '=crowd'
tmux switch-client -c "$ttyA" -t '=lonely'
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go '=crowd:'
assert_eq "crowded target: the picker ends up on it alone" "1" "$(attached_on crowd)"
assert_eq "crowded target: and the picker is who is there" "crowd" "$(where "$ttyA")"
assert_eq "crowded target: every incumbent was moved off" "lonely lonely" \
  "$(where "$ttyB") $(where "$ttyC")"

# Not covered on purpose: the branch taken when the picking client vanished
# between arm and go (`from_session` empty). Removing that guard changes
# nothing observable -- the loop's switch-client is then handed an empty target
# and fails, and so does the final one, leaving every client exactly where the
# guard would have left them. A case asserting that outcome would pass with or
# without the branch, which is the kind of assertion this file has one of too
# many already.

# --- open: arm, then the chooser ---------------------------------------------
#
# `open` is what w runs. Not part of the x workaround below: it stays when
# that goes.
mode_of() { tmux display-message -p -t "$1" '#{pane_mode}'; }
is_tree() { [ "$(mode_of "$1")" = tree-mode ]; }
# shellcheck disable=SC2329 # invoked by name through wait_until
not_tree() { [ "$(mode_of "$1")" != tree-mode ]; }
place "$ttyA" alpha
paneA=$(tmux display-message -p -t "$ttyA" '#{pane_id}')
"$SCRIPT" open "$ttyA" "$paneA"
assert_status "open: the chooser comes up on the pane" 0 wait_until 5 is_tree "$paneA"
assert_eq "open: armed for the client that asked" "$ttyA" \
  "$(cat "$XDG_STATE_HOME/tmux-session-swap/armed" 2>/dev/null)"
# The template open builds must reach `go`: a quoting break there makes w do
# nothing, silently. Enter on the first row, the client's own session, runs
# `go`, which consumes the arm and moves nobody.
# shellcheck disable=SC2329 # invoked by name through wait_until
armed_gone() { [ ! -f "$XDG_STATE_HOME/tmux-session-swap/armed" ]; }
# No shortcut keys: tmux's own 0-9/a-z would pick a row at once, ending the
# tree through `go`. With -K '' a 0 does nothing. An absence, so a bounded wait.
tmux send-keys -t "$paneA" 0
assert_status "open: a digit picks nothing (no shortcut keys)" 1 wait_until 1 armed_gone
assert_status "open: and the chooser stays" 0 is_tree "$paneA"
tmux send-keys -t "$paneA" Enter
assert_status "open: its Enter reaches go" 0 wait_until 5 armed_gone
assert_eq "open: and moves nobody on a pick of its own session" "alpha" "$(where "$ttyA")"

# --- x in the chooser: leave choose-tree first, then kill (pick-kill) ---------
#
# tmux 3.8's own x frees the chooser's pane while its key handler still reads
# it when the row is the session, window or pane the chooser is drawn in, and
# the whole server dies (tmux/tmux#5728). The root-table x in .tmux.conf sends
# Enter instead, so choose-tree exits through its template into `go`, and the
# kill runs from a command-prompt after the mode is gone.
#
# The container pins 3.7c, which never crashed: these cases pin the route --
# the tree is left before anything dies, and the right thing dies after y --
# not the crash itself. Rows are chosen by filtering the tree down to one
# session, whose row then comes first, and moving Down from it.
TEMPLATE="run-shell '$SCRIPT go \"%%\"'"
# open_tree <pane> <session> [<template>] -- choose-tree on <pane>, showing only
# <session>, expanded: session row, window row, pane rows.
open_tree() {
  # A kill reopens the chooser, and tmux ignores a mode set on a pane already
  # in it, filter included: leave that one first.
  if is_tree "$1"; then
    tmux send-keys -t "$1" q
    wait_until 5 not_tree "$1"
  fi
  tmux choose-tree -t "$1" -f "#{==:#{session_name},$2}" "${3:-$TEMPLATE}"
  wait_until 5 is_tree "$1"
}
gone() { ! tmux has-session -t "=$1" 2>/dev/null; }
# The chooser a kill reopens, armed. The reopen runs after the kill, from a
# run-shell -b, so each kill case waits for it before the next arranges
# anything: arriving late, its arm would drop the next case's pending kill.
# On the client's pane as it is then, which is not always paneA: a pick moves
# the client.
client_pane() { tmux display-message -p -t "$ttyA" '#{pane_id}'; }
# shellcheck disable=SC2329 # invoked by name through wait_until
reopened() { is_tree "$(client_pane)" && [ -f "$XDG_STATE_HOME/tmux-session-swap/armed" ]; }
# answer_until <tty> <key> <cmd...> -- press <key> on the client until <cmd>
# holds. Nothing tells a test that the kill prompt is up (no format
# shows a client's prompt), and a y with no prompt open only reaches the idle
# pane, so repeating it is harmless.
# shellcheck disable=SC2329 # invoked by name through assert_status
answer_until() {
  local tty=$1 key=$2
  shift 2
  # shellcheck disable=SC2317 # called indirectly by wait_until
  press_then() {
    tmux send-keys -K -c "$tty" "$key"
    "$@"
  }
  wait_until 5 press_then "$@"
}

place "$ttyA" alpha
place "$ttyB" bravo
tmux new-session -d -s victim "$IDLE"
"$SCRIPT" arm "$ttyA"
paneA=$(tmux display-message -p -t "$ttyA" '#{pane_id}')
open_tree "$paneA" victim
"$SCRIPT" pick-kill "$paneA" "$ttyA"
assert_status "x on a session row: the chooser is gone before anything is killed" 0 \
  wait_until 5 not_tree "$paneA"
# Once `go` has taken the pending kill and exited, its prompt is up:
# the CLI returns only after the server has opened the prompt. That is the
# positive event the n below waits for, so it lands on the prompt.
# shellcheck disable=SC2329 # invoked by name through wait_until
go_done() {
  [ ! -f "$XDG_STATE_HOME/tmux-session-swap/kill" ] &&
    ! pgrep -f "tmux-session-swap go" >/dev/null
}
assert_status "x on a session row: go has asked" 0 wait_until 5 go_done
tmux send-keys -K -c "$ttyA" n
# A wrong kill would come from a run-shell -b, with nothing to wait for but its
# effect, so this absence gets a bounded wait of its own: one second, paid on
# every green run, instead of a snapshot a late kill would slip past.
assert_status "x on a session row: n kills nothing" 1 wait_until 1 gone victim
assert_eq "x on a session row: n leaves no kill pending" "none" \
  "$([ -f "$XDG_STATE_HOME/tmux-session-swap/kill" ] && echo pending || echo none)"
# A no is not the end of the chooser either: it comes back as after a y, on
# this client's pane. This is also the case that guards how kill_answer reads
# that pane (client_format, through list-clients): right after an n, tmux's own
# current pane is another session's, so reading it with display-message -c
# (expanded against that) reopened the chooser there.
assert_status "x on a session row: after n the chooser opens again" 0 wait_until 5 reopened
# The answer consumed the target either way: a later stray yes has nothing
# left to kill. An absence, so a bounded wait.
"$SCRIPT" kill 1
assert_status "x on a session row: after n, a later yes kills nothing" 1 wait_until 1 gone victim
# Any key but y is a no: the key is never the command, only compared.
open_tree "$paneA" victim
"$SCRIPT" pick-kill "$paneA" "$ttyA"
assert_status "x on a session row: go has asked again" 0 wait_until 5 go_done
tmux send-keys -K -c "$ttyA" q
assert_status "x on a session row: a key other than y kills nothing" 1 wait_until 1 gone victim
assert_status "x on a session row: after another key the chooser opens again" 0 wait_until 5 reopened

"$SCRIPT" arm "$ttyA"
open_tree "$paneA" victim
"$SCRIPT" pick-kill "$paneA" "$ttyA"
assert_status "x on a session row: y kills that session" 0 answer_until "$ttyA" y gone victim
assert_eq "x on a session row: the picker did not move" "alpha" "$(where "$ttyA")"
assert_eq "x on a session row: the other client is left alone" "bravo" "$(where "$ttyB")"
# The chooser comes back after the kill, so rows can be killed one after
# another without w each time. It is armed like any other: its Enter reaches
# `go` (the template names the script that is running), which consumes the arm.
assert_status "after y the chooser opens again on that client" 0 wait_until 5 is_tree "$paneA"
assert_eq "and it is armed for that client" "$ttyA" \
  "$(cat "$XDG_STATE_HOME/tmux-session-swap/armed" 2>/dev/null)"
tmux send-keys -t "$paneA" Enter
assert_status "and its Enter reaches go" 0 wait_until 5 armed_gone

tmux new-session -d -s victim "$IDLE"
tmux split-window -d -t '=victim:' "$IDLE"
vwin=$(tmux display-message -p -t '=victim:' '#{window_index}')
vpane=$(tmux list-panes -t '=victim:' -F '#{pane_id}' | head -1)
"$SCRIPT" arm "$ttyA"
open_tree "$paneA" victim
tmux send-keys -t "$paneA" Down Down
"$SCRIPT" pick-kill "$paneA" "$ttyA"
# shellcheck disable=SC2329 # invoked by name through answer_until
pane_gone() { ! grep -qx "$vpane" <<<"$(tmux list-panes -a -F '#{pane_id}')"; }
assert_status "x on a pane row: y kills that pane" 0 answer_until "$ttyA" y pane_gone
assert_status "fixture: the chooser reopened after the pane kill" 0 wait_until 5 reopened
assert_eq "x on a pane row: its window and session survive" "1" \
  "$(tmux list-panes -t "=victim:$vwin" -F x | wc -l | tr -d ' ')"

# A second window, so a window kill and a session kill leave different states.
tmux new-window -d -t '=victim:' "$IDLE"
# shellcheck disable=SC2329 # invoked by name through answer_until
window_gone() { ! grep -qx "$vwin" <<<"$(tmux list-windows -t '=victim:' -F '#{window_index}')"; }
"$SCRIPT" arm "$ttyA"
open_tree "$paneA" victim
tmux send-keys -t "$paneA" Down
"$SCRIPT" pick-kill "$paneA" "$ttyA"
assert_status "x on a window row: y kills that window" 0 answer_until "$ttyA" y window_gone
assert_status "fixture: the chooser reopened after the window kill" 0 wait_until 5 reopened
assert_eq "x on a window row: the session keeps its other window" "1" \
  "$(tmux list-windows -t '=victim:' -F x | wc -l | tr -d ' ')"

# pick-kill outside a chooser does nothing: an Enter sent into an ordinary pane
# would run whatever is typed at its prompt.
tmux new-session -d -s calm "$IDLE"
calm_pane=$(tmux display-message -p -t '=calm:' '#{pane_id}')
"$SCRIPT" pick-kill "$calm_pane" "$ttyA"
assert_eq "pick-kill outside a chooser: leaves no kill pending" "none" \
  "$([ -f "$XDG_STATE_HOME/tmux-session-swap/kill" ] && echo pending || echo none)"

# A kill left pending by a chooser that never reached `go` -- here one whose
# template is something else -- must not turn the next ordinary pick into a
# kill. `arm` runs before every chooser, so it is where the stale one dies.
"$SCRIPT" arm "$ttyA"
open_tree "$paneA" calm "display-message %%"
"$SCRIPT" pick-kill "$paneA" "$ttyA"
wait_until 5 not_tree "$paneA"
"$SCRIPT" arm "$ttyA"
"$SCRIPT" go '=calm:'
assert_eq "stale kill: the next pick switches" "calm" "$(where "$ttyA")"
assert_eq "stale kill: and kills nothing" "alive" "$(gone calm && echo gone || echo alive)"

# The target reaches `kill` through a file, never through the command tmux and
# then a shell parse, so a name either would act on is killed as written. Both
# names below break that command if spliced in: the quote ends the shell's
# quoting, and tmux expands $HOME inside its double quotes. Through the binding
# a quoted name never gets this far -- it already breaks the template's own
# run-shell, so `go` does not run -- which is why `go` is called directly here,
# with a kill left pending the way the stale case above leaves one.
# shellcheck disable=SC2016 # the literal $HOME is the odd name under test
for odd in "it's" 'cost$HOME'; do
  tmux new-session -d -s "$odd" "$IDLE"
  "$SCRIPT" arm "$ttyA"
  open_tree "$paneA" calm "display-message %%"
  "$SCRIPT" pick-kill "$paneA" "$ttyA"
  wait_until 5 not_tree "$paneA"
  "$SCRIPT" go "=$odd:"
  assert_status "an odd name ($odd): y kills that session" 0 answer_until "$ttyA" y gone "$odd"
  assert_status "fixture: the chooser reopened after killing $odd" 0 wait_until 5 reopened
  # Not on paneA (the client is on calm since the stale case), so open_tree
  # would not close it: left open, it would count against the case below.
  tmux send-keys -t "$(client_pane)" q
  wait_until 5 not_tree "$(client_pane)"
done

# Not covered: pick-kill's branch for an Enter swallowed by the tree's own
# search or filter prompt. 3.8 draws those prompts inside the pane; the pinned
# 3.7c draws them on the status line, where the root x never sees the keys, so
# the branch cannot be reached here. The re-check it rests on is not a race:
# send-keys runs the tree's Enter, and the mode reset with it, before the CLI
# returns.

# The case this exists for: x on the session the chooser itself is drawn in.
# On 3.8 the native x took the server down here.
place "$ttyA" alpha
"$SCRIPT" arm "$ttyA"
paneA=$(tmux display-message -p -t "$ttyA" '#{pane_id}')
open_tree "$paneA" alpha
"$SCRIPT" pick-kill "$paneA" "$ttyA"
assert_status "x on the chooser's own session: y kills it" 0 answer_until "$ttyA" y gone alpha
assert_status "x on the chooser's own session: the server is still up" 0 \
  tmux has-session -t '=bravo'
# The client went with its session (detach-on-destroy is on here), so it has
# no pane for the chooser to come back on, and none is opened anywhere else.
# An absence, so a bounded wait of its own, as for the n above.
# shellcheck disable=SC2329 # invoked by name through wait_until
reopened_anywhere() {
  tmux list-panes -a -F '#{pane_mode}' | grep -qx tree-mode ||
    [ -f "$XDG_STATE_HOME/tmux-session-swap/armed" ]
}
assert_status "x on the chooser's own session: a client gone with it gets no chooser" 1 \
  wait_until 1 reopened_anywhere

test_summary
