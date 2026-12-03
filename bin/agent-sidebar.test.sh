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
alpha_client=$(tmux list-clients -F '#{client_session} #{client_name}' | awk '$1 == "alpha" { print $2 }')

# Two WezTerm windows. Tab 1 carries a sidebar (pane 10) beside its real pane,
# listed FIRST, so "the first pane of the tab" alone would pick the sidebar.
cat >"$work/wez.json" <<JSON
[
  {"window_id": 0, "tab_id": 1, "pane_id": 10, "title": "agent-sidebar", "tty_name": "/dev/null"},
  {"window_id": 0, "tab_id": 1, "pane_id": 1, "title": "alpha-title", "tty_name": "$alpha_tty"},
  {"window_id": 0, "tab_id": 2, "pane_id": 2, "title": "beta-title", "tty_name": "$beta_tty"},
  {"window_id": 1, "tab_id": 3, "pane_id": 3, "title": "remote-title", "tty_name": "$remote_tty"}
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

sed -i.bak '1s/.*/'"$(($(date +%s) - 120))"'/' "$snap"
mkdir "$TMPDIR/agent-sidebar-$UID/lock"
before=$(lists)
AGENT_SIDEBAR_TAB=2 agent-sidebar --rows >/dev/null
assert_eq "while another sidebar holds the lock, the old snapshot is served" "$before" "$(lists)"
rmdir "$TMPDIR/agent-sidebar-$UID/lock"

# --- enter -------------------------------------------------------------------

: >"$work/wez.log"
out=$(agent-sidebar --go "T|2|2|$beta_tty||||")
wez=$(cat "$work/wez.log")
assert_contains "a tab row raises that tab" "$wez" "activate-tab --tab-id 2"
assert_contains "and focuses its pane, leaving the sidebar" "$wez" "activate-pane --pane-id 2"
assert_contains "and puts the hint back" "$out" "change-header(⏎ go"

: >"$work/wez.log"
agent-sidebar --go "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting" >/dev/null
assert_eq "an agent row brings its own tmux window forward" \
  "$a_other_win" "$(tmux display-message -p -t alpha: '#{window_id}')"
assert_contains "and raises the tab showing its session" "$(cat "$work/wez.log")" "activate-tab --tab-id 1"
tmux select-window -t alpha:a-main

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

out=$(agent-sidebar --answer "A|3|3|$remote_tty|box|@1|$ssh_pane|asking")
assert_contains "ctrl-o on a remote agent is refused" "$out" "remote"
assert_status "and neither opened a view" 1 test -s "$work/view.log"

agent-sidebar --answer "A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting" >/dev/null
assert_status "ctrl-o on a blocked agent opens the view" 0 wait_until 5 test -s "$work/view.log"
assert_eq "on this tab's client, at that agent" "open $alpha_client $a_other_win $a_other_pane" "$(cat "$work/view.log")"
assert_contains "and hands focus to this tab's pane, where the popup is" \
  "$(cat "$work/wez.log")" "activate-pane-direction --pane-id 10 Right"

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
tmux send-keys -t side Enter
assert_status "enter on the starting row raises this tab" 0 wait_until 5 logged "activate-tab --tab-id 1"
tmux send-keys -t side Escape
assert_status "esc hands focus back to this tab's pane" 0 wait_until 5 logged "activate-pane-direction --pane-id 10 Right"
assert_eq "and the sidebar is still running after both" "0" "$(tmux display-message -p -t side '#{pane_dead}')"

test_summary
