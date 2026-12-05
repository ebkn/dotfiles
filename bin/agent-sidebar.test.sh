#!/usr/bin/env bash
# Tests for bin/agent-sidebar — the always-on tab and agent list wezterm.lua
# splits off the left of every tab. See bin/agent-sidebar.md.
#
# What is pinned is the contract a user sees, and every way of breaking it is
# quiet — the sidebar still draws a list, just the wrong one:
#
#   * which tab an agent sits under. The join is WezTerm pane tty → tmux client
#     → session; get it wrong and an agent shows under a neighbour, or nowhere.
#   * that nothing running is hidden: an agent in a session no tab shows, and
#     an agent on a remote host, still get a row.
#   * that a sidebar never lists itself or another sidebar.
#   * that enter goes where the row says — the tab raised, focus on its pane,
#     an agent's own tmux window brought forward — and refuses where it cannot.
#   * that ctrl-o answers only what tmux-agents agrees is blocked, on THIS tab's
#     client.
#   * that the expensive half runs once per tick however many sidebars ask.
#   * that the sidebar does not exit on enter or esc, which is what makes it a
#     sidebar rather than a picker.
#
# Real tmux, real tmux-agents, real fzf; `wezterm` and `ssh` are stubs (there is
# no GUI in a container, and no remote), and so is tmux-agent-view, whose own
# suite covers what it opens.
#
# Run: bin/test-in-docker bin/agent-sidebar.test.sh   (never on the host)
set -uo pipefail
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/tmux-test-guard.sh" || exit 2
# shellcheck source=bin/test-lib.sh
. "$(dirname "$0")/test-lib.sh" || exit 2

repo=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)

test_tmpdir
work=$TEST_TMPDIR

# The scripts reach tmux with no -L, as they do in real use, so the server is
# the default socket of a private TMUX_TMPDIR — and $TMUX is removed, because
# tmux prefers the socket named there over TMUX_TMPDIR.
unset TMUX
export TMUX_TMPDIR="$work/tmux"
mkdir -p "$TMUX_TMPDIR"
export TMPDIR="$work/tmp"
mkdir -p "$TMPDIR"
# shellcheck disable=SC2329 # invoked from the EXIT trap below
cleanup_server() { tmux kill-server 2>/dev/null || :; }

# The scripts resolve each other as siblings of $0, so linking them into one
# directory beside a stub tmux-agent-view is the seam — no variable in either.
bin="$work/bin"
mkdir -p "$bin"
ln -s "$repo/bin/agent-sidebar" "$bin/agent-sidebar"
ln -s "$repo/bin/tmux-agents" "$bin/tmux-agents"
cat >"$bin/tmux-agent-view" <<STUB
#!/bin/sh
printf '%s\n' "\$*" >>"$work/view.log"
STUB

# wezterm: `cli list` prints the fixture, every other call is logged.
cat >"$bin/wezterm" <<STUB
#!/bin/sh
shift 2   # cli --no-auto-start
printf '%s\n' "\$*" >>"$work/wez.log"
[ "\$1" = list ] && cat "$work/wez.json"
# What send-text was given on stdin, byte for byte: the ctrl-q case asserts
# that it is exactly C-q, not merely that send-text ran.
[ "\$1" = send-text ] && cat >>"$work/sent"
exit 0
STUB

# ssh: what the remote tmux would print for `box` — one blocked agent.
now=$(date +%s)
cat >"$bin/ssh" <<STUB
#!/bin/sh
printf 'box\tremote-sess\t@9\t%%9\tremote-win\tasking\t$((now - 30))\twhich one?\t\t\n'
STUB
chmod +x "$bin/tmux-agent-view" "$bin/wezterm" "$bin/ssh"
export PATH="$bin:$PATH"

IDLE="sleep 600"
pty_pids=""
trap 'cleanup_server; for p in $pty_pids; do kill "$p" 2>/dev/null; done; _tl_exit' EXIT

pane_of() { tmux list-panes -t "$1" -F '#{pane_id}' | head -1; }
agent() { # <target> <state> <age> [note]
  local p
  p=$(pane_of "$1")
  tmux set-option -p -t "$p" @claude_state "$2"
  tmux set-option -p -t "$p" @claude_since "$((now - $3))"
  [ -z "${4:-}" ] || tmux set-option -p -t "$p" @claude_note "$4"
}

# alpha: two agents in two windows, the blocked one in the window NOT shown.
tmux -f /dev/null new-session -d -s alpha -n a-main "$IDLE"
agent alpha:a-main busy 60
tmux new-window -d -t alpha -n a-other "$IDLE"
agent alpha:a-other waiting 300 "needs permission"
# beta: a tab with no agent.
tmux new-session -d -s beta -n b-main "$IDLE"
# remote: a myssh pane connected to `box`.
tmux new-session -d -s remote -n r-main "$IDLE"
ssh_pane=$(pane_of remote:r-main)
tmux set-option -p -t "$ssh_pane" @ssh_host box
tmux set-option -p -t "$ssh_pane" @ssh_my_machine 1
# A second window, so going to the remote agent has a window to move away from.
tmux new-window -d -t remote -n r-other "$IDLE"
# gamma: an agent in a session no tab shows.
tmux new-session -d -s gamma -n g-main "$IDLE"
agent gamma:g-main busy 10

a_other_win=$(tmux display-message -p -t alpha:a-other '#{window_id}')
a_other_pane=$(pane_of alpha:a-other)
a_main_win=$(tmux display-message -p -t alpha:a-main '#{window_id}')
tmux select-window -t alpha:a-main

# One pty client per tab-backed session (see tmux-agents.test.sh pty_attach
# for each flag). The client's tty is what the WezTerm fixture must name.
attach() {
  if [ "${OSTYPE:-}" != "${OSTYPE#darwin}" ]; then
    { sleep 120 | env -u SSH_CONNECTION TERM=xterm-256color script -q /dev/null tmux attach -t "$1"; } >/dev/null 2>&1 &
  else
    { sleep 120 | env -u SSH_CONNECTION TERM=xterm-256color script -q -c "tmux attach -t $1" /dev/null; } >/dev/null 2>&1 &
  fi
  pty_pids="$pty_pids $!"
}
tty_of() { tmux list-clients -F '#{client_session} #{client_tty}' | awk -v s="$1" '$1 == s { print $2 }'; }
# shellcheck disable=SC2329 # invoked by name through wait_until
client_count() { [ "$(tmux list-clients | wc -l)" -eq "$1" ]; }
for s in alpha beta remote; do attach "$s"; done
assert_status "fixture: three clients attached" 0 wait_until 10 client_count 3

alpha_tty=$(tty_of alpha)
beta_tty=$(tty_of beta)
remote_tty=$(tty_of remote)

beta_client=$(tmux list-clients -F '#{client_session} #{client_name}' | awk '$1 == "beta" { print $2 }')

# Two WezTerm windows. Tab 1 carries a sidebar (pane 10) beside its real pane,
# listed FIRST, so "the first pane of the tab" alone would pick the sidebar.
# Tab 4 is a plain shell tab: no tmux client has its tty, which is a regular
# file here so that what --go writes to it can be read back.
plain_tty="$work/tty4"
: >"$plain_tty"
cat >"$work/wez.json" <<JSON
[
  {"window_id": 0, "tab_id": 1, "pane_id": 10, "title": "agent-sidebar", "tty_name": "/dev/null"},
  {"window_id": 0, "tab_id": 1, "pane_id": 1, "title": "alpha-title", "tty_name": "$alpha_tty"},
  {"window_id": 0, "tab_id": 2, "pane_id": 2, "title": "beta-title", "tty_name": "$beta_tty"},
  {"window_id": 1, "tab_id": 3, "pane_id": 3, "title": "remote-title", "tty_name": "$remote_tty"},
  {"window_id": 1, "tab_id": 4, "pane_id": 4, "title": "plain-title", "tty_name": "$plain_tty"}
]
JSON

export WEZTERM_PANE=10 AGENT_SIDEBAR_TAB=1 AGENT_SIDEBAR_REFRESH=60

strip() { sed $'s/\033\\[[0-9;]*m//g'; }
rows=$(agent-sidebar --rows)
plain=$(strip <<<"$rows")
keys=$(cut -f1 <<<"$plain")
shown=$(cut -f2 <<<"$plain")

# --- the list ----------------------------------------------------------------

want_keys="H|||||||
T|1|1|$alpha_tty||||
A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting
A|1|1|$alpha_tty||$a_main_win|$(pane_of alpha:a-main)|busy
T|2|2|$beta_tty||||
H|||||||
T|3|3|$remote_tty||||
T|4|4|$plain_tty||||
H|||||||
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|asking
H|||||||
A|||||$(tmux display-message -p -t gamma: '#{window_id}')|$(pane_of gamma:g-main)|busy"
assert_eq "every tab of every window, each agent under the tab showing its session, blocked first" \
  "$want_keys" "$keys"

assert_not_contains "a sidebar pane is never listed as a tab" "$shown" "agent-sidebar"
assert_contains "this tab is marked" "$shown" "▸ alpha-title"
assert_contains "another tab is not" "$shown" "  beta-title"
assert_contains "a heading per window when there is more than one" "$shown" "── window 2 ──"
assert_contains "a remote agent is listed under its host" "$shown" "≫ box"
assert_contains "an agent no tab shows is still listed" "$shown" "no tab"
assert_contains "an agent row shows glyph, age and window" "$shown" "🛑   5m a-other  needs permission"

# --- one build per tick, shared ----------------------------------------------

snap="$TMPDIR/agent-sidebar-$UID/snapshot"
lists() { awk '/^list/ { n++ } END { print n + 0 }' "$work/wez.log" 2>/dev/null; }
before=$(lists)
AGENT_SIDEBAR_TAB=2 agent-sidebar --rows >/dev/null
assert_eq "a second sidebar within the tick reads the snapshot, building nothing" "$before" "$(lists)"

sed -i.bak '1s/.*/0/' "$snap"
AGENT_SIDEBAR_TAB=2 agent-sidebar --rows >/dev/null
assert_eq "a stale snapshot is rebuilt" "$((before + 1))" "$(lists)"

lock="$TMPDIR/agent-sidebar-$UID/lock"
stale_snapshot() { sed -i.bak '1s/.*/'"$(($(date +%s) - 120))"'/' "$snap"; }
take_lock() { # <age in seconds>
  mkdir "$lock"
  echo "$(($(date +%s) - $1))" >"$lock/at"
}

stale_snapshot
take_lock 5
before=$(lists)
AGENT_SIDEBAR_TAB=2 agent-sidebar --rows >/dev/null
assert_eq "while another sidebar holds the lock, the old snapshot is served" "$before" "$(lists)"
assert_status "and that lock is left alone" 0 test -d "$lock"

# The lock is aged by its own stamp: 1000s is past ten ticks of 60s, and the
# snapshot (120s) is not -- judged by the snapshot, it would never be reaped.
rm -rf "$lock"
take_lock 1000
AGENT_SIDEBAR_TAB=2 agent-sidebar --rows >/dev/null
assert_status "a lock left by a builder that died is removed" 1 test -d "$lock"
before=$(lists)
AGENT_SIDEBAR_TAB=2 agent-sidebar --rows >/dev/null
assert_eq "so the next sidebar rebuilds" "$((before + 1))" "$(lists)"

rm -f "$snap"
take_lock 5
out=$(AGENT_SIDEBAR_TAB=2 agent-sidebar --rows)
assert_contains "with no snapshot at all, a held lock does not leave the list empty" "$out" "beta-title"
assert_status "and the unlocked build does not release the holder's lock" 0 test -d "$lock"
rm -rf "$lock"

# --- enter -------------------------------------------------------------------

: >"$work/wez.log"
out=$(agent-sidebar --go "T|2|2|$beta_tty||||")
wez=$(cat "$work/wez.log")
assert_contains "a tab row raises that tab" "$wez" "activate-tab --tab-id 2"
assert_contains "and focuses its pane, leaving the sidebar" "$wez" "activate-pane --pane-id 2"
assert_contains "and puts the hint back" "$out" "change-header(j/k ⏎ go"
assert_contains "and leaves the filter, so j/k move again" "$out" "hide-input+search()+rebind(j,k,g,G,o,/)"

: >"$work/wez.log"
agent-sidebar --go "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting" >/dev/null
assert_eq "an agent row brings its own tmux window forward" \
  "$a_other_win" "$(tmux display-message -p -t alpha: '#{window_id}')"
assert_contains "and raises the tab showing its session" "$(cat "$work/wez.log")" "activate-tab --tab-id 1"
tmux select-window -t alpha:a-main

# Tab 4 is in the other WezTerm window. activate-tab alone switches tabs inside
# that window without raising it; the user var written to its tty is what makes
# wezterm.lua raise the window.
: >"$work/wez.log"
agent-sidebar --go "T|4|4|$plain_tty||||" >/dev/null
assert_contains "a tab in another window is raised" "$(cat "$work/wez.log")" "activate-tab --tab-id 4"
assert_contains "and its window is asked to come forward" \
  "$(cat "$plain_tty")" $'\033]1337;SetUserVar=focus_window='

# The remote agent's row, exactly as the list built it.
remote_key=$(awk -F'|' '$5 == "box"' <<<"$keys")
ssh_win=$(tmux display-message -p -t "$ssh_pane" '#{window_id}')
tmux select-window -t remote:r-other
: >"$work/wez.log"
agent-sidebar --go "$remote_key" >/dev/null
assert_eq "a remote agent's row brings forward the local window holding its ssh connection" \
  "$ssh_win" "$(tmux display-message -p -t remote: '#{window_id}')"
assert_contains "in the tab showing that session" "$(cat "$work/wez.log")" "activate-tab --tab-id 3"

: >"$work/wez.log"
out=$(agent-sidebar --go "A|||||@1|%1|busy")
assert_contains "an agent no tab shows is refused, saying why" "$out" "no tab shows that session"
assert_eq "and nothing is raised" "" "$(cat "$work/wez.log")"

out=$(agent-sidebar --go "H|||||||")
assert_eq "a heading does nothing" "" "$out$(cat "$work/wez.log")"

# --- ctrl-o ------------------------------------------------------------------

: >"$work/wez.log"
out=$(agent-sidebar --answer "A|1|1|$alpha_tty||$a_main_win|$(pane_of alpha:a-main)|busy")
assert_contains "ctrl-o on a busy agent is refused with tmux-agents' reason" "$out" "not waiting on you"

out=$(agent-sidebar --answer "$remote_key")
assert_eq "ctrl-o on a remote agent is refused with tmux-agents' reason" \
  "change-header(ctrl-o: a remote agent cannot be answered here yet)" "$out"

out=$(agent-sidebar --answer "T|1|1|$alpha_tty||||")
assert_contains "ctrl-o on a tab row is refused" "$out" "^o answers an agent row"

out=$(WEZTERM_PANE=4 agent-sidebar --answer "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting")
assert_contains "ctrl-o from a tab with no tmux session is refused" "$out" "shows no tmux session"

# tmux-agents failing must not leave ctrl-o a dead key: an empty transform does
# nothing in fzf. A second sibling directory whose tmux-agents always fails.
broken="$work/broken"
mkdir -p "$broken"
ln -s "$repo/bin/agent-sidebar" "$broken/agent-sidebar"
ln -s "$bin/tmux-agent-view" "$broken/tmux-agent-view"
printf '#!/bin/sh\nexit 1\n' >"$broken/tmux-agents"
chmod +x "$broken/tmux-agents"
out=$("$broken/agent-sidebar" --answer "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting")
assert_eq "ctrl-o says so when tmux-agents cannot be asked" \
  "change-header(^o: could not ask tmux-agents whether that agent is blocked)" "$out"

# Asked from BETA's sidebar about an agent in ALPHA: the popup belongs on the
# client in front of you, not on the agent's own -- with both in one tab the
# two answers would be the same client and the case could not tell them apart.
out=$(WEZTERM_PANE=2 agent-sidebar --answer "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting")
assert_status "ctrl-o on a blocked agent opens the view" 0 wait_until 5 test -s "$work/view.log"
assert_contains "and leaves the filter, as going somewhere does" "$out" "hide-input+search()+rebind(j,k,g,G,o,/)"
# Exact, and the only line: the refusals above ran first, so a run-shell -b
# that one of them should not have started would be here too.
assert_eq "on this tab's client, at that agent, and nothing else was opened" \
  "open $beta_client $a_other_win $a_other_pane" "$(cat "$work/view.log")"
assert_contains "and hands focus to this tab's pane, where the popup is" \
  "$(cat "$work/wez.log")" "activate-pane-direction --pane-id 2 Right"

# From tab 1, the one whose fixture lists its sidebar FIRST: taking "the first
# pane of this tab" without skipping sidebars would find the sidebar's tty,
# which no tmux client has, and refuse.
: >"$work/view.log"
alpha_client=$(tmux list-clients -F '#{client_session} #{client_name}' | awk '$1 == "alpha" { print $2 }')
WEZTERM_PANE=10 agent-sidebar --answer "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting" >/dev/null
assert_status "ctrl-o from a tab with a sidebar skips it to find the client" 0 wait_until 5 test -s "$work/view.log"
assert_eq "and opens on that tab's client" "open $alpha_client $a_other_win $a_other_pane" "$(cat "$work/view.log")"

# --- ctrl-q, headless ----------------------------------------------------------

# A sidebar whose own pane cannot be found must send nothing anywhere, rather
# than a C-q to `--pane-id ""`.
: >"$work/wez.log"
assert_status "ctrl-q with no pane of its own exits cleanly" 0 env WEZTERM_PANE=99 agent-sidebar --prefix
assert_not_contains "and sends nothing" "$(cat "$work/wez.log")" "send-text"
assert_not_contains "and moves no focus" "$(cat "$work/wez.log")" "activate-pane"

# --- the sidebar itself: real fzf, in a pane ----------------------------------

# Run in a pane of its own session, so its screen can be read. remain-on-exit
# keeps a dead pane readable, which is how "it exited" is told apart.
: >"$work/wez.log"
tmux new-session -d -s side -x 60 -y 20 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=10 AGENT_SIDEBAR_REFRESH=60 agent-sidebar"
tmux set-option -t side remain-on-exit on
# shellcheck disable=SC2329 # invoked by name through wait_until
showing() {
  case "$(tmux capture-pane -p -t side)" in *"$1"*) return 0 ;; esac
  return 1
}
assert_status "the sidebar draws the list" 0 wait_until 10 showing "beta-title"

# shellcheck disable=SC2329 # invoked by name through wait_until
logged() {
  case "$(cat "$work/wez.log")" in *"$1"*) return 0 ;; esac
  return 1
}
# The fzf process, not the pane: the script restarts fzf in a loop if it ever
# exits, so a live pane proves nothing about enter and esc. The same pid
# before and after does.
# Found by its arguments, which name this suite's linked script: the pane's
# pid is tmux's shell, not the script's, and other suites run their own fzf in
# the same container.
fzf_pid() {
  ps -A -o pid= -o args= | awk -v me="$bin/agent-sidebar --rows" '$2 == "fzf" && index($0, me) { print $1 }'
}
before_pid=$(fzf_pid)
tmux send-keys -t side Enter
assert_status "enter on the starting row raises this tab" 0 wait_until 5 logged "activate-tab --tab-id 1"
tmux send-keys -t side Escape
assert_status "esc hands focus back to this tab's pane" 0 wait_until 5 logged "activate-pane-direction --pane-id 10 Right"

# The keyboard: navigation first, typing only after `/`. Rows from the top:
# window heading, tab 1 (the start), alpha's blocked agent, alpha's busy one.
# shellcheck disable=SC2329 # invoked by name through wait_until
alpha_shows() { [ "$(tmux display-message -p -t alpha: '#{window_id}')" = "$1" ]; }
tmux select-window -t alpha:a-main
tmux send-keys -t side j Enter
assert_status "j moves down a row, and enter goes to that agent" 0 wait_until 5 alpha_shows "$a_other_win"
tmux select-window -t alpha:a-main

: >"$work/wez.log"
# Each key waits for the screen the last one produced, as a person does: fzf
# matches asynchronously, so an enter sent with the query lands on the row the
# cursor was on before the filter applied, and two escapes sent together can
# reach fzf as one escape sequence.
# shellcheck disable=SC2329 # invoked by name through wait_until
not_showing() { ! showing "$1"; }
tmux send-keys -t side / b e t a
assert_status "/ opens a filter that typing goes into" 0 wait_until 5 not_showing "alpha-title"
tmux send-keys -t side Enter
assert_status "and enter goes to what it matched" 0 wait_until 5 logged "activate-tab --tab-id 2"

# esc inside the filter leaves the filter, and only a second esc leaves the
# sidebar: one focus hand-back logged, after two presses.
: >"$work/wez.log"
assert_status "going somewhere clears the filter it was found with" 0 wait_until 5 showing "alpha-title"
# The second filter must start empty, not from the "beta" the first one left.
tmux send-keys -t side / x
assert_status "fixture: the filter is open" 0 wait_until 5 showing "/ x"
tmux send-keys -t side Escape
assert_status "esc in the filter closes it" 0 wait_until 5 not_showing "/ x"
assert_status "and shows every row again" 0 wait_until 5 showing "alpha-title"
tmux send-keys -t side Escape
assert_status "the next esc leaves the sidebar" 0 wait_until 5 logged "activate-pane-direction"
assert_eq "and only that second esc left it" "1" "$(grep -c 'activate-pane-direction' "$work/wez.log")"

# After esc closed the filter, the navigation keys are bound again: G to the
# bottom (gamma, no tab), k twice past the "no tab" heading to the remote
# agent, whose row goes to tab 3.
: >"$work/wez.log"
tmux send-keys -t side G k k Enter
assert_status "after esc, G and k move again (rebind)" 0 wait_until 5 logged "activate-tab --tab-id 3"

# A filter typed with navigation keys in it: o and e must reach the query, not
# answer an agent or move the cursor (unbind). Then, after enter left this
# filter, g and j move again: top heading, then tab 1.
: >"$work/wez.log"
: >"$work/view.log"
tmux send-keys -t side / r e m o t e
# The query as typed, not just what it matches: matching is fuzzy, so a query
# that lost its o ("remte") still finds remote-title.
assert_status "o and the other letters type into the filter (unbind)" 0 wait_until 5 showing "/ remote"
assert_status "and match what they spell" 0 wait_until 5 not_showing "alpha-title"
assert_status "o typed in the filter answers nothing" 1 test -s "$work/view.log"
tmux send-keys -t side Enter
assert_status "fixture: enter went to the match" 0 wait_until 5 logged "activate-tab --tab-id 3"
: >"$work/wez.log"
assert_status "fixture: the list is whole again" 0 wait_until 5 showing "alpha-title"
tmux send-keys -t side g j Enter
assert_status "after enter, g and j move again (rebind)" 0 wait_until 5 logged "activate-tab --tab-id 1"

# o on alpha's blocked agent (top heading, tab 1, then that agent) answers it
# on this tab's client.
: >"$work/view.log"
tmux send-keys -t side g j j o
assert_status "o answers the blocked agent under the cursor" 0 wait_until 5 test -s "$work/view.log"
assert_eq "on this tab's client" "open $alpha_client $a_other_win $a_other_pane" "$(cat "$work/view.log")"

# ctrl-c inside a filter: closes it and hands focus back, never ending fzf
# (whose own ctrl-c would abort; the pid check below is what tells).
: >"$work/wez.log"
tmux send-keys -t side / z
assert_status "fixture: a filter is open" 0 wait_until 5 showing "/ z"
tmux send-keys -t side C-c
assert_status "ctrl-c hands focus back" 0 wait_until 5 logged "activate-pane-direction"
assert_status "and closes the filter" 0 wait_until 5 showing "alpha-title"

# ctrl-q cannot be a chord in fzf, so it is handed to this tab's pane whole.
: >"$work/wez.log"
rm -f "$work/sent"
tmux send-keys -t side C-q
assert_status "ctrl-q sends to this tab's own pane" 0 wait_until 5 logged "send-text --no-paste --pane-id 1"
assert_eq "exactly one C-q byte" "$(printf '\021' | od -An -c)" "$(od -An -c <"$work/sent")"
assert_contains "and moves focus there" "$(cat "$work/wez.log")" "activate-pane --pane-id 1"

assert_status "fixture: fzf was found" 1 test -z "$before_pid"
assert_eq "and the same fzf is still running after all of it" "$before_pid" "$(fzf_pid)"

test_summary
