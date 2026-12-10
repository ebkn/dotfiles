#!/usr/bin/env bash
# Tests for bin/agent-sidebar — the always-on tab and agent list wezterm.lua
# splits off the left of every tab. See bin/agent-sidebar.md.
#
# What is pinned is the contract a user sees, and every way of breaking it is
# quiet — the sidebar still draws a list, just the wrong one:
#
#   * which tab an agent sits under. The join is WezTerm pane tty → tmux client
#     → session; get it wrong and an agent shows under a neighbour, or nowhere.
#     A remote agent sits under the ssh tab whose title names a window of its
#     session, and only when exactly one session on that host has one.
#   * that nothing running is hidden: an agent in a session no tab shows, and
#     a remote agent no ssh tab is matched to, still get a row.
#   * the order: blocked first, then the most recently changed, for agents
#     inside a tab and for tabs inside a window (by their newest agent), with
#     agent-less tabs last in tab bar order.
#   * that agents sharing a directory within one group (a tab, a host, "no tab")
#     are one row, shown as the one the order puts first, with +N for the rest;
#     never across groups, and never for agents with no directory.
#   * that a sidebar never lists itself or another sidebar.
#   * that enter goes where the row says — the tab raised, focus on its pane,
#     an agent's own tmux window brought forward — and refuses where it cannot.
#   * that the expensive half runs once per tick however many sidebars ask.
#   * that the sidebar does not exit on enter or esc, which is what makes it a
#     sidebar rather than a picker.
#
# Real tmux, real tmux-agents, real fzf; `wezterm` and `ssh` are stubs (there is
# no GUI in a container, and no remote).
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
# directory is the seam — no variable in either.
bin="$work/bin"
mkdir -p "$bin"
ln -s "$repo/bin/agent-sidebar" "$bin/agent-sidebar"
ln -s "$repo/bin/tmux-agents" "$bin/tmux-agents"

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

# ssh: what the remote tmux would print for `box`. remote-sess is the session
# the ssh tab shows: its window remote-title is what the tab title names. In
# it, a blocked agent and a busy one in one directory, which are one row as
# local ones are; then two with no directory, which tmux leaves empty when it
# cannot tell: each is a row of its own, never one bundle of "no directory".
# other-sess is shown by no tab, so its agent stays under the host heading.
# The rows are a file the stub prints, so a case can add to them.
now=$(date +%s)
remote_rows="$work/remote.rows"
{
  printf 'box\tremote-sess\t@9\t%%9\tremote-title\tasking\t%s\twhich one?\t\t\t/srv/work\n' "$((now - 30))"
  printf 'box\tother-sess\t@13\t%%13\tfar-win\tbusy\t%s\t\t\t\t/srv/far\n' "$((now - 45))"
  printf 'box\tremote-sess\t@10\t%%10\tremote-twin\tbusy\t%s\t\t\t\t/srv/work\n' "$((now - 60))"
  printf 'box\tremote-sess\t@11\t%%11\tremote-a\tbusy\t%s\t\t\t\t\n' "$((now - 90))"
  printf 'box\tremote-sess\t@12\t%%12\tremote-b\tstalled\t%s\t\t\t\t\n' "$((now - 3 * 86400 - 7200))"
} >"$remote_rows"
cp "$remote_rows" "$remote_rows.orig"
cat >"$bin/ssh" <<STUB
#!/bin/sh
cat "$remote_rows"
STUB
chmod +x "$bin/wezterm" "$bin/ssh"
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

# Every agent pane works in a directory of its own, as panes in separate
# worktrees do: agents sharing one are a single row, so panes left in the same
# directory would all fold together. The exceptions are the bundling cases,
# each named where it is set up.
dirs="$work/dirs"
mkdir -p "$dirs"/a-main "$dirs"/a-other "$dirs"/d-old "$dirs"/d-new "$dirs"/e-new "$dirs"/g-main

# alpha: two agents in two windows, the blocked one in the window NOT shown.
tmux -f /dev/null new-session -d -s alpha -n a-main -c "$dirs/a-main" "$IDLE"
agent alpha:a-main busy 60
tmux new-window -d -t alpha -n a-other -c "$dirs/a-other" "$IDLE"
agent alpha:a-other waiting 300 "needs permission"
# A second agent on a-other's directory, changed more recently than it: one
# row with it, and the row is still a-other, because blocked comes first.
tmux new-window -d -t alpha -n a-twin -c "$dirs/a-other" "$IDLE"
agent alpha:a-twin busy 30
# beta: a tab with no agent.
tmux new-session -d -s beta -n b-main "$IDLE"
# delta: nothing blocked, but changed more recently than anything in alpha.
# Its newest agent is the stalled one, which the old rank (busy above stalled,
# oldest first) put last.
tmux new-session -d -s delta -n d-old -c "$dirs/d-old" "$IDLE"
agent delta:d-old busy 600
# And a subagent in that pane, newer than its conversation: one directory, so
# one row, and the row is the subagent, as the newer of the two.
RS=$'\036'
US=$'\037'
tmux set-option -p -t "$(pane_of delta:d-old)" @claude_agents \
  "busy${US}$((now - 600))${US}${US}${RS}busy${US}$((now - 300))${US}Explore${US}${RS}"
tmux new-window -d -t delta -n d-new -c "$dirs/d-new" "$IDLE"
agent delta:d-new stalled 20
# echo: nothing blocked either. Its newest agent (100s) is older than delta's
# (20s), and its oldest (200s) newer than delta's (600s): ranked by the newest,
# as a tab is, it goes after delta; ranked by the oldest it would go before.
tmux new-session -d -s echo -n e-new -c "$dirs/e-new" "$IDLE"
agent echo:e-new stalled 100
# In a-other's directory, which bundles only within a tab: echo keeps it.
tmux new-window -d -t echo -n e-old -c "$dirs/a-other" "$IDLE"
agent echo:e-old busy 200
# remote: a myssh pane connected to `box`.
tmux new-session -d -s remote -n r-main "$IDLE"
ssh_pane=$(pane_of remote:r-main)
tmux set-option -p -t "$ssh_pane" @ssh_host box
tmux set-option -p -t "$ssh_pane" @ssh_my_machine 1
# What the remote tmux sets as this pane title: its set-titles-string, glyphs
# first. It names the remote window, which is how the tab finds its session.
tmux select-pane -t "$ssh_pane" -T "🛑remote-title"
# A second window, so going to the remote agent has a window to move away from.
tmux new-window -d -t remote -n r-other "$IDLE"
# gamma: an agent in a session no tab shows.
tmux new-session -d -s gamma -n g-main -c "$dirs/g-main" "$IDLE"
agent gamma:g-main busy 10
# An older agent in g-main's directory. tmux-agents lists it first (oldest
# first within a rank), so the row being g-main is the sidebar choosing the
# newest, not the input order showing through.
tmux new-window -d -t gamma -n g-old -c "$dirs/g-main" "$IDLE"
agent gamma:g-old busy 200
# And a third, so the count is counted: +2, not a flag that there are more.
tmux new-window -d -t gamma -n g-older -c "$dirs/g-main" "$IDLE"
agent gamma:g-older stalled 400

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
for s in alpha beta delta echo remote; do attach "$s"; done
assert_status "fixture: five clients attached" 0 wait_until 10 client_count 5

alpha_tty=$(tty_of alpha)
beta_tty=$(tty_of beta)
delta_tty=$(tty_of delta)
echo_tty=$(tty_of echo)
remote_tty=$(tty_of remote)

# Two WezTerm windows. Tab 1 carries a sidebar (pane 10) beside its real pane,
# listed FIRST, so "the first pane of the tab" alone would pick the sidebar.
# Tab 4 is a plain shell tab: no tmux client has its tty, which is a regular
# file here so that what --go writes to it can be read back. Titles 1 and 3 are
# spelled as set-titles-string spells them: every pane's glyph first, and for
# an ssh pane "≫ " and the remote's own title, glyphs included.
# The tab bar order is the opposite of the sidebar's in both windows, so that
# keeping it is a failure: beta (no agent), echo and delta (recent, echo less
# so) come before alpha (blocked), and the plain tab before the ssh tab whose
# remote session has a blocked agent. foxtrot is a second tab with no agent, after beta:
# those two tie, and a tie keeps the tab bar order.
plain_tty="$work/tty4"
: >"$plain_tty"
foxtrot_tty="$work/tty7"
: >"$foxtrot_tty"
cat >"$work/wez.json" <<JSON
[
  {"window_id": 0, "tab_id": 2, "pane_id": 2, "title": "beta-title", "tty_name": "$beta_tty"},
  {"window_id": 0, "tab_id": 6, "pane_id": 6, "title": "🟢▶ echo-title", "tty_name": "$echo_tty"},
  {"window_id": 0, "tab_id": 7, "pane_id": 7, "title": "foxtrot-title", "tty_name": "$foxtrot_tty"},
  {"window_id": 0, "tab_id": 5, "pane_id": 5, "title": "▶ 🟢delta-title", "tty_name": "$delta_tty"},
  {"window_id": 0, "tab_id": 1, "pane_id": 10, "title": "agent-sidebar", "tty_name": "/dev/null"},
  {"window_id": 0, "tab_id": 1, "pane_id": 1, "title": "🛑▶ alpha-title", "tty_name": "$alpha_tty"},
  {"window_id": 1, "tab_id": 4, "pane_id": 4, "title": "plain-title", "tty_name": "$plain_tty"},
  {"window_id": 1, "tab_id": 3, "pane_id": 3, "title": "≫ 🛑remote-title", "tty_name": "$remote_tty"}
]
JSON

export WEZTERM_PANE=10 AGENT_SIDEBAR_TAB=1 AGENT_SIDEBAR_REFRESH=60

strip() { sed $'s/\033\\[[0-9;]*m//g'; }
rows=$(agent-sidebar --rows)
plain=$(strip <<<"$rows")
keys=$(cut -f1 <<<"$plain")
# Padding the band carries past the edge is not part of what is shown. The
# band itself is asserted only under "this tab's block on grey" below.
shown=$(cut -f2 <<<"$plain" | sed -E 's/ +$//')

# --- the list ----------------------------------------------------------------

want_keys="T|1|1|$alpha_tty|||||t1
A|1|1|$alpha_tty||$a_other_win|$a_other_pane|$dirs/a-other|t1
A|1|1|$alpha_tty||$a_main_win|$(pane_of alpha:a-main)|$dirs/a-main|t1
H||||||||
T|5|5|$delta_tty|||||t5
A|5|5|$delta_tty||$(tmux display-message -p -t delta:d-new '#{window_id}')|$(pane_of delta:d-new)|$dirs/d-new|t5
A|5|5|$delta_tty||$(tmux display-message -p -t delta:d-old '#{window_id}')|$(pane_of delta:d-old)|$dirs/d-old|t5
H||||||||
T|6|6|$echo_tty|||||t6
A|6|6|$echo_tty||$(tmux display-message -p -t echo:e-new '#{window_id}')|$(pane_of echo:e-new)|$dirs/e-new|t6
A|6|6|$echo_tty||$(tmux display-message -p -t echo:e-old '#{window_id}')|$(pane_of echo:e-old)|$dirs/a-other|t6
H||||||||
T|2|2|$beta_tty|||||t2
H||||||||
T|7|7|$foxtrot_tty|||||t7
H||||||||
H||||||||
T|3|3|$remote_tty|||||t3
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|/srv/work|t3
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|%11|t3
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|%12|t3
H||||||||
T|4|4|$plain_tty|||||t4
H||||||||
H||||||||
H||||box||||hbox
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|/srv/far|hbox
H||||||||
H||||||||
H||||~||||h~
A|||||$(tmux display-message -p -t gamma: '#{window_id}')|$(pane_of gamma:g-main)|$dirs/g-main|h~"
assert_eq "every tab of every window, each agent under the tab showing its session; tabs and agents blocked first, then the most recent" \
  "$want_keys" "$keys"

# The whole screen, ages masked (they move with the clock): no row indented,
# one blank row between the tabs of a window, two between groups, none before
# the first.
want_shown="▸ alpha-title
🛑 N a-other +1  needs permission
▶ N a-main

delta-title
🟢 N d-new
▶ N Explore +1

echo-title
🟢 N e-new
▶ N e-old

beta-title

foxtrot-title


 ssh  remote-title
🛑 N remote-title +1  which one?
▶ N remote-a
🟢 N remote-b

plain-title


 ssh  box
▶ N far-win


no tab
▶ N g-main +2"
assert_eq "every row as drawn: no indent, a blank row between tabs, two between groups" \
  "$want_shown" "$(sed -E 's/ *[0-9]+[smhd] / N /' <<<"$shown")"

assert_not_contains "a sidebar pane is never listed as a tab" "$shown" "agent-sidebar"
# Exact rows, so a glyph left anywhere in front of the name fails.
assert_eq "this tab is marked, and its row drops the glyphs its agent rows show" \
  "▸ alpha-title" "$(grep -F 'alpha-title' <<<"$shown")"
assert_eq "another tab is not marked" "beta-title" "$(grep -F 'beta-title' <<<"$shown")"
assert_eq "an ssh tab drops them too, behind its tag (below)" \
  " ssh  remote-title" "$(grep -m1 -F 'remote-title' <<<"$shown")"
# The tag alone is in the colours wezterm.lua gives an ssh tab (SSH_TAB_ACTIVE:
# fg, then bg); the title after it is drawn as any other title is.
ssh_tag=$'\033[38;2;214;153;182;48;2;70;63;72m ssh \033[0m '
assert_eq "an ssh tab is its title behind an ssh tag in the ssh tab's colours" \
  "${ssh_tag}remote-title" "$(grep -m1 -F 'remote-title' <<<"$rows" | cut -f2)"
assert_eq "and so is the host its remote agents are listed under" \
  "${ssh_tag}box" "$(grep -F 'box' <<<"$rows" | grep -v '^A' | cut -f2)"
assert_not_contains "a local tab has no tag" "$(grep -F 'plain-title' <<<"$rows")" "$ssh_tag"
assert_contains "an agent row shows glyph, age, window and how many more agents share its directory" \
  "$shown" "🛑  5m a-other +1  needs permission"
# The age is dimmed, as the note is; the window name, which says what the agent
# is, is not.
# Read without a band (no tab of its own), which re-opens after each reset.
assert_contains "the age is dimmed" "$(AGENT_SIDEBAR_TAB='' agent-sidebar --rows | grep -F 'a-other' | head -1)" $'🛑 \033[38;5;244m 5m\033[0m a-other'
# Hours past a day become days, so the age keeps to three cells.
assert_contains "an age of a day or more is shown in days" "$shown" " 3d remote-b"

# --- the window this sidebar is in comes first -----------------------------------

# Tab 4 is in the second WezTerm window: from there, that window's group is at
# the top, and the first window follows two blank rows later, its tabs in their
# own order. The hosts and "no tab" keep their place after the windows.
# Shared snapshot, so this reads the same build as above.
tabs_from() { # <tab> — the tab and heading rows of the list, in order
  AGENT_SIDEBAR_TAB=$1 agent-sidebar --rows | strip | awk -F'\t' '$1 ~ /^T/ || ($1 ~ /^H/ && $2 != "")' | cut -f2 | sed -E 's/ +$//'
}
assert_eq "the WezTerm window this sidebar is in is listed first" \
  " ssh  remote-title
▸ plain-title
alpha-title
delta-title
echo-title
beta-title
foxtrot-title
 ssh  box
no tab" "$(tabs_from 4)"
assert_eq "and is spaced from the next by two blank rows, as any group is" \
  "T|4|4|$plain_tty|||||t4
H||||||||
H||||||||
T|1|1|$alpha_tty|||||t1" \
  "$(AGENT_SIDEBAR_TAB=4 agent-sidebar --rows | strip | cut -f1 | grep -A3 '^T|4|')"
# A sidebar whose tab is not in the list (its tab could not be read) has no
# window to put first: every group keeps the shared order, nothing is marked.
assert_eq "a sidebar whose tab is not listed keeps the shared order" \
  "alpha-title
delta-title
echo-title
beta-title
foxtrot-title
 ssh  remote-title
plain-title
 ssh  box
no tab" "$(tabs_from 99)"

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

# --- which ssh tab a remote session belongs to --------------------------------

# The tab is matched by its ssh pane title naming a remote window with an agent
# in it. Each case below breaks or tests that match, rebuilding the list.
remote_shown() {
  rm -f "$snap"
  agent-sidebar --rows | strip | cut -f2 | sed -E 's/ *[0-9]+[smhd] / N /'
}
# The rows under a heading or tab, up to the next blank row.
under() { awk -v h="$1" '$0 == h { on = 1; next } on && $0 == "" { exit } on' <<<"$2"; }
box_all="🛑 N remote-title +1  which one?
▶ N far-win
▶ N remote-a
🟢 N remote-b"

# The remote window in view has no agent: nothing names a session, so the tab
# lists none, and none is guessed for it.
tmux select-pane -t "$ssh_pane" -T "🟢remote-idle"
out=$(remote_shown)
assert_eq "an ssh tab whose remote window has no agent lists no agents" \
  "" "$(under " ssh  remote-title" "$out")"
assert_eq "and its session's agents stay under the host" "$box_all" "$(under " ssh  box" "$out")"
tmux select-pane -t "$ssh_pane" -T "🛑remote-title"

# Two sessions with an agent in a window of that name: either could be the one
# in view, so the tab takes neither.
printf 'box\ttwin-sess\t@14\t%%14\tremote-title\tbusy\t%s\t\t\t\t/srv/twin\n' "$((now - 50))" >>"$remote_rows"
out=$(remote_shown)
assert_eq "an ssh tab whose window name two remote sessions share lists no agents" \
  "" "$(under " ssh  remote-title" "$out")"
assert_eq "and both sessions stay under the host" "🛑 N remote-title +1  which one?
▶ N far-win
▶ N remote-title
▶ N remote-a
🟢 N remote-b" "$(under " ssh  box" "$out")"
cp "$remote_rows.orig" "$remote_rows"

# Two agents behind the title, both in the tab's own session (a second pane in
# that window): one session, not two, so the tab still takes it.
printf 'box\tremote-sess\t@9\t%%16\tremote-title\tbusy\t%s\t\t\t\t/srv/side\n' "$((now - 40))" >>"$remote_rows"
out=$(remote_shown)
assert_eq "two agents in the window the title names, in one session, still match the tab" \
  "🛑 N remote-title +1  which one?
▶ N remote-title
▶ N remote-a
🟢 N remote-b" "$(under " ssh  remote-title" "$out")"
cp "$remote_rows.orig" "$remote_rows"

# A window of that name on another host is not a rival: the tab is connected
# to box, so only box is asked.
printf 'yonder\tfar-sess\t@15\t%%15\tremote-title\tbusy\t%s\t\t\t\t/srv/yonder\n' "$((now - 50))" >>"$remote_rows"
out=$(remote_shown)
assert_eq "a same-named window on another host does not unmatch the tab" \
  "🛑 N remote-title +1  which one?
▶ N remote-a
🟢 N remote-b" "$(under " ssh  remote-title" "$out")"
assert_eq "and that host keeps its own agent" "▶ N remote-title" "$(under " ssh  yonder" "$out")"
cp "$remote_rows.orig" "$remote_rows"
rm -f "$snap"

# --- the tick: reload, or restart for a changed script ------------------------

started=$(date -r "$bin/agent-sidebar" +%s)
assert_eq "and ends fzf once the script has changed since" \
  "become(true)" "$(AGENT_SIDEBAR_STAMP=$((started - 1)) agent-sidebar --tick)"
# Tracked by key across the rebuild (the pane case "an agent appearing above"
# shows it holds), and drawn for that key, whose row is left out of the band.
assert_eq "while the script is unchanged, a tick reloads, tracking the cursor's row and drawing for it" \
  "track-current+reload-sync($bin/agent-sidebar --rows {1})" \
  "$(AGENT_SIDEBAR_STAMP=$started agent-sidebar --tick)"

# --- this tab's block on grey ----------------------------------------------------

# This sidebar is tab 1's (AGENT_SIDEBAR_TAB): alpha's tab row and its agents
# are on the band grey wherever the cursor is, padded past the pane's edge so
# the grey runs to it, and no row of another block is grey. Only the cursor's
# own row, when it is in that block, is left for fzf's bg+. The band is
# re-opened after every reset in a row, or the dimmed age would end it halfway.
band=$'\033[48;2;79;88;94m'
d_new_key=$(grep -F "$(pane_of delta:d-new)|" <<<"$keys")
a_other_key=$(grep -F "|$a_other_pane|" <<<"$keys")
alpha_block="▸ alpha-title
🛑 N a-other +1  needs permission
▶ N a-main"
banded=$(agent-sidebar --rows "$d_new_key")
grey_rows() { grep -F "$band" | strip | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /'; }
assert_eq "with the cursor elsewhere, this tab's whole block is on grey" \
  "$alpha_block" "$(grey_rows <<<"$banded")"
assert_eq "wherever else: under a heading, the same rows" "$alpha_block" \
  "$(agent-sidebar --rows "$(grep '|hbox$' <<<"$keys" | tail -1)" | grey_rows)"
assert_eq "and with no cursor at all" "$alpha_block" "$(agent-sidebar --rows | grey_rows)"
assert_eq "a sidebar with no tab of its own greys nothing" "" \
  "$(AGENT_SIDEBAR_TAB='' agent-sidebar --rows "$d_new_key" | grey_rows)"
assert_eq "nor does one whose tab is not listed" "" \
  "$(AGENT_SIDEBAR_TAB=99 agent-sidebar --rows "$d_new_key" | grey_rows)"
assert_eq "the grey runs past the pane's edge, for fzf to cut" "1" \
  "$(grep -F 'alpha-title' <<<"$banded" | strip | cut -f2 | awk '{ print (length($0) >= 200) }')"
assert_contains "and survives the reset after the dimmed age" \
  "$(grep -F 'a-other' <<<"$banded")" $'\033[0m'"$band a-other"
assert_eq "with the cursor on this tab's row, only its agents are grey" \
  "🛑 N a-other +1  needs permission
▶ N a-main" "$(agent-sidebar --rows "$(grep '^T|1|' <<<"$keys")" | grey_rows)"
assert_eq "with the cursor on one of its agents, the rest of the block is" \
  "▸ alpha-title
▶ N a-main" "$(agent-sidebar --rows "$a_other_key" | grey_rows)"
assert_eq "an ssh tab's sidebar greys its own block: the tab and its remote agents" \
  "▸  ssh  remote-title
🛑 N remote-title +1  which one?
▶ N remote-a
🟢 N remote-b" "$(AGENT_SIDEBAR_TAB=3 agent-sidebar --rows "$d_new_key" | grey_rows)"

# With no `shown` set, --band draws the snapshot as it is: it runs on cursor
# moves, and a rebuild there would cost a wezterm, tmux and agent read per
# keystroke. A
# crafted, stale snapshot shows both that nothing is rebuilt and what a
# repeated key does: only the first row is left plain for the cursor (the
# second then shows the band, not bg+). Real keys no longer repeat in practice
# (they end in the agent's directory or pane); this one is made to.
cp "$snap" "$snap.real"
TAB=$'\t'
printf '%s\n' 0 \
  "0${TAB}T|9|9|/dev/x|||||${TAB}nine" \
  "0${TAB}A|9|9|/dev/x||@1|%1|busy${TAB}dup-a" \
  "0${TAB}A|9|9|/dev/x||@1|%1|busy${TAB}dup-b" >"$snap"
before=$(lists)
assert_eq "with a repeated key, only its first row is left plain" \
  "▸ nine
dup-b" "$(AGENT_SIDEBAR_TAB=9 agent-sidebar --band 'A|9|9|/dev/x||@1|%1|busy|t9' | grey_rows)"
assert_eq "and --band rebuilt nothing, stale as the snapshot is" "$before" "$(lists)"
mv "$snap.real" "$snap"

# A sidebar redraws the band on the rows it shows, not on the shared snapshot:
# another sidebar may have rebuilt that, and the untracked redraw keeps the
# cursor's index, which on reordered rows is another row. The crafted rows
# stand for what this sidebar loaded before that rebuild.
shown_file="$work/shown"
printf '%s\n' 0 \
  "0${TAB}T|9|9|/dev/x|||||${TAB}nine" \
  "0${TAB}A|9|9|/dev/x||@1|%1|/w|${TAB}shown-a" >"$shown_file"
assert_eq "a band redraw draws the rows this sidebar shows" "nine
shown-a" "$(AGENT_SIDEBAR_SHOWN=$shown_file agent-sidebar --band | strip | cut -f2)"
AGENT_SIDEBAR_SHOWN=$shown_file agent-sidebar --rows >/dev/null
assert_eq "and loading a rebuild (--rows) makes those the snapshot's" \
  "$(tail -n +2 "$snap")" "$(tail -n +2 "$shown_file")"

# The tick reloads while the filter is open too; no band then, or `/` taking
# it off lasts only until the next tick.
assert_eq "with the filter open, no row is drawn on grey" "" \
  "$(FZF_INPUT_STATE=enabled agent-sidebar --rows "$d_new_key" | grey_rows)"

# A cursor move redraws only when it changes what is drawn: the cursor
# entering, leaving or moving inside this tab's block (its row is left out of
# the band). A list drawn for no key yet is drawn whatever the row. The reload
# keeps the cursor on its key and fzf reports focus again, which must not
# reload again.
export AGENT_SIDEBAR_FOCUS="$work/focus"
redraw="reload-sync($bin/agent-sidebar --band {1})"
: >"$AGENT_SIDEBAR_FOCUS"
assert_eq "the first focus redraws, wherever it is" "$redraw" "$(agent-sidebar --focus "$d_new_key")"
assert_eq "and the focus its reload brings redraws nothing" "" "$(agent-sidebar --focus "$d_new_key")"
assert_eq "a move between rows of other blocks redraws nothing" "" \
  "$(agent-sidebar --focus "$(grep '^T|5|' <<<"$keys")")"
assert_eq "a move into this tab's block redraws" "$redraw" "$(agent-sidebar --focus "$a_other_key")"
assert_eq "so does a move inside it" "$redraw" "$(agent-sidebar --focus "$(grep '^T|1|' <<<"$keys")")"
assert_eq "and a move out of it" "$redraw" "$(agent-sidebar --focus "$d_new_key")"
# A sidebar with no tab of its own has no block to redraw for: after its first
# draw, no move asks for another.
: >"$AGENT_SIDEBAR_FOCUS"
assert_eq "with no tab of its own, the first focus draws" "$redraw" \
  "$(AGENT_SIDEBAR_TAB='' agent-sidebar --focus "$d_new_key")"
assert_eq "and no move after it redraws" "" "$(AGENT_SIDEBAR_TAB='' agent-sidebar --focus "$a_other_key")"
# While the filter is open, no redraw: each letter typed moves the focus, and
# a redraw made fzf match the query again under an enter typed right after.
# In the order a person goes: `/`, a move while typing, then leaving on that
# same row. The move must not be remembered, or leaving would find its key
# already drawn and leave the band off.
assert_eq "opening the filter draws the list with no band" \
  "reload-sync($bin/agent-sidebar --band)" "$(agent-sidebar --unband)"
assert_eq "with the filter open, a cursor move redraws nothing" "" \
  "$(FZF_INPUT_STATE=enabled agent-sidebar --focus "$d_new_key")"
assert_eq "and leaving on that row redraws, the move not remembered" \
  "reload-sync($bin/agent-sidebar --band {1})" "$(agent-sidebar --focus "$d_new_key")"
assert_contains "leaving the filter redraws the band too" "$(FZF_INPUT_STATE=enabled agent-sidebar --esc)" \
  "+transform($bin/agent-sidebar --focus {1})"
unset AGENT_SIDEBAR_FOCUS

# --- enter -------------------------------------------------------------------

: >"$work/wez.log"
out=$(agent-sidebar --go "T|2|2|$beta_tty||||")
wez=$(cat "$work/wez.log")
assert_contains "a tab row raises that tab" "$wez" "activate-tab --tab-id 2"
assert_contains "and focuses its pane, leaving the sidebar" "$wez" "activate-pane --pane-id 2"
assert_contains "and puts the hint back" "$out" "change-header(j/k ⏎ go"
assert_contains "and leaves the filter, so j/k move again" "$out" "hide-input+search()+rebind(j,k,g,G,/)"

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
remote_key=$(awk -F'|' '$5 == "box" && $8 == "/srv/work"' <<<"$keys")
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

# --- ctrl-q, headless ----------------------------------------------------------

# A sidebar whose own pane cannot be found must send nothing anywhere, rather
# than a C-q to `--pane-id ""`.
: >"$work/wez.log"
assert_status "ctrl-q with no pane of its own exits cleanly" 0 env WEZTERM_PANE=99 agent-sidebar --prefix
assert_not_contains "and sends nothing" "$(cat "$work/wez.log")" "send-text"
assert_not_contains "and moves no focus" "$(cat "$work/wez.log")" "activate-pane"

# --- the sidebar itself: real fzf, in a pane ----------------------------------

# Run in a pane of its own session, so its screen can be read. remain-on-exit
# keeps a dead pane readable, which is how "it exited" is told apart. Tall
# enough for every row: the cases below look for rows at both ends of the
# list, and a scrolled list would hide one of them.
: >"$work/wez.log"
tmux new-session -d -s side -x 60 -y 80 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=10 AGENT_SIDEBAR_REFRESH=60 agent-sidebar"
tmux set-option -t side remain-on-exit on
# shellcheck disable=SC2329 # invoked by name through wait_until
showing() {
  case "$(tmux capture-pane -p -t side)" in *"$1"*) return 0 ;; esac
  return 1
}
assert_status "the sidebar draws the list" 0 wait_until 10 showing "beta-title"

# No empty screen line but the blank heading rows: a tab's agent is drawn on
# the line right under the tab (delta's tab and its newest agent are next to
# each other in the list), and the next tab one blank line further down.
after_tab=$(tmux capture-pane -p -t side | awk '
  found { sub(/^(▌| )*/, ""); print; if (++n == 4) exit }
  /delta-title/ { found = 1 }')
assert_eq "a tab's agents sit right under it, one blank line before the next tab" \
  "🟢 N d-new
▶ N Explore +1

echo-title" "$(sed -E 's/ *[0-9]+[smhd] / N /' <<<"$after_tab")"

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
# the same container. The sections run one sidebar at a time, each killing
# its session before the next starts; each still gets a refresh of its own,
# as a guard should an fzf outlive its session.
fzf_pid() { # [refresh]
  ps -A -o pid= -o args= | awk -v me="every(${1:-60}):transform($bin/agent-sidebar --tick)" '$2 == "fzf" && index($0, me) { print $1 }'
}
before_pid=$(fzf_pid)
tmux send-keys -t side Enter
assert_status "enter on the starting row raises this tab" 0 wait_until 5 logged "activate-tab --tab-id 1"
tmux send-keys -t side Escape
assert_status "esc hands focus back to this tab's pane" 0 wait_until 5 logged "activate-pane-direction --pane-id 10 Right"

# The keyboard: navigation first, typing only after `/`. Rows from the top:
# tab 1 (the start), alpha's blocked agent, alpha's busy one.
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
# bottom (gamma, no tab), k four times past the "no tab" heading and the two
# blank rows to the last remote agent, whose row goes to tab 3.
: >"$work/wez.log"
tmux send-keys -t side G k k k k Enter
assert_status "after esc, G and k move again (rebind)" 0 wait_until 5 logged "activate-tab --tab-id 3"

# A filter typed after the filter above closed: the letters must reach the
# query. Then, after enter left this filter, g and j move again: tab 1 at the
# top, then its two agents and the blank row, then delta (tab 5).
: >"$work/wez.log"
tmux send-keys -t side / r e m o t e
# The query as typed, not just what it matches: matching is fuzzy, so a query
# that lost a letter ("remte") still finds remote-title.
assert_status "the letters type into the filter" 0 wait_until 5 showing "/ remote"
assert_status "and match what they spell" 0 wait_until 5 not_showing "alpha-title"
tmux send-keys -t side Enter
assert_status "fixture: enter went to the match" 0 wait_until 5 logged "activate-tab --tab-id 3"
: >"$work/wez.log"
assert_status "fixture: the list is whole again" 0 wait_until 5 showing "alpha-title"
tmux send-keys -t side g j j j j Enter
assert_status "after enter, g and j move again (rebind)" 0 wait_until 5 logged "activate-tab --tab-id 5"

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

# --- the band and the cursor, in a pane -------------------------------------------

# The wiring the headless cases cannot show: fzf's focus event must reach
# --focus, and its reload must leave the cursor's row out of this tab's grey.
# Its refresh (2) is its own (see fzf_pid), and short enough for the tick case
# at the end.
# The first sidebar goes first: run on the same WEZTERM_PANE, it shares the
# file --focus keeps its last key in, and a focus of its own could make this
# one think the list already drawn.
tmux kill-session -t side
tmux new-session -d -s band -x 60 -y 80 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=10 AGENT_SIDEBAR_REFRESH=2 agent-sidebar"
band_screen() { tmux capture-pane -p -e -N -t band; }
# shellcheck disable=SC2329 # invoked by name through wait_until
grey_shows() { # <rows>: exactly these rows are on the band grey
  [ "$(band_screen | grep -F "$band" | strip | sed -E 's/^ +//; s/ +$//; s/ *[0-9]+[smhd] / N /')" = "$1" ]
}
cursor_bg=$'\033[48;2;58;81;93m' # CURSOR_BG
# shellcheck disable=SC2329 # invoked by name through wait_until
cursor_on() { grep -qF "$1" <<<"$(grep -F "$cursor_bg" <<<"$(band_screen)" | strip)"; }
assert_status "on start, the cursor is on this tab's row, its agents on grey" \
  0 wait_until 10 grey_shows "🛑 N a-other +1  needs permission
▶ N a-main"
cursor_row=$(band_screen | grep -F "$cursor_bg" | strip)
assert_eq "the cursor's own row is lit in its blue-grey, one row only" "1" "$(grep -c . <<<"$cursor_row")"
assert_contains "and it is this tab's row" "$cursor_row" "alpha-title"
assert_eq "lit to the right edge of the pane" "60" "${#cursor_row}"
assert_eq "and no gutter line runs down the other rows" "1" "$(band_screen | strip | grep -c '▌')"
# Four rows down: alpha's two agents, the blank row, delta's tab.
tmux send-keys -t band j j j j
assert_status "j moves the cursor's blue-grey to the next tab" 0 wait_until 5 cursor_on "delta-title"
assert_status "and this tab's whole block stays on grey, fixed" 0 wait_until 5 grey_shows "$alpha_block"

# An agent appearing above the cursor: the tick's rebuild adds a row to
# alpha's block, and track-current must keep the cursor on delta's tab, by its
# key, rather than on the row now at its old index (the blank row above it).
# shellcheck disable=SC2329 # invoked by name through wait_until
band_showing() {
  case "$(band_screen | strip)" in *"$1"*) return 0 ;; esac
  return 1
}
mkdir -p "$dirs/a-new"
tmux new-window -d -t alpha -n a-new -c "$dirs/a-new" "$IDLE"
agent alpha:a-new busy 1
assert_status "fixture: the tick shows the new agent" 0 wait_until 10 band_showing "a-new"
assert_status "the cursor stays on delta's tab" 0 wait_until 5 cursor_on "delta-title"
: >"$work/wez.log"
tmux send-keys -t band Enter
assert_status "and enter goes to delta's tab" 0 wait_until 5 logged "activate-tab --tab-id 5"
tmux kill-window -t alpha:a-new

# The agent under the cursor changing state, the commonest rebuild: its key
# must not change with it (it once ended in the state), or the tick's tracking
# loses the row and the cursor lands on whatever row keeps its old index.
tmux send-keys -t band j
assert_status "fixture: the cursor on d-new" 0 wait_until 5 cursor_on "d-new"
tmux set-option -p -t "$(pane_of delta:d-new)" @claude_state busy
# shellcheck disable=SC2329 # invoked by name through wait_until
d_new_busy() { grep -q '▶ .*d-new' <<<"$(band_screen | strip)"; }
assert_status "fixture: the tick shows the new state" 0 wait_until 10 d_new_busy
assert_status "the cursor stays on d-new" 0 wait_until 5 cursor_on "d-new"
tmux select-window -t delta:d-old
: >"$work/wez.log"
tmux send-keys -t band Enter
# shellcheck disable=SC2329 # invoked by name through wait_until
delta_shows() { [ "$(tmux display-message -p -t delta: '#{window_name}')" = "$1" ]; }
assert_status "and enter still goes to that agent" 0 wait_until 5 delta_shows d-new
tmux set-option -p -t "$(pane_of delta:d-new)" @claude_state stalled

tmux kill-session -t band

# The filter, in a real fzf: `/` must take the grey off the screen, and esc
# must bring it back. That return runs through a transform nested in the
# transform esc is bound to, which only a running fzf can show it executes.
# A session of its own with a refresh (57) far past the waits: in the band
# pane (2) the next tick took the grey off anyway, so a `/` that left it on
# would pass unseen. (Running --unband before show-input, which this was
# written to catch, still passes it on fzf 0.74.3: fzf starts the reload only
# after the rest of the chain.)
tmux new-session -d -s filt -x 60 -y 80 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=10 AGENT_SIDEBAR_REFRESH=57 agent-sidebar"
# shellcheck disable=SC2329 # invoked by name through wait_until
grey_any() { grep -qF "$band" <<<"$(tmux capture-pane -p -e -t filt)"; }
# shellcheck disable=SC2329 # invoked by name through wait_until
grey_none() { ! grey_any; }
assert_status "fixture: the sidebar draws this tab's band" 0 wait_until 10 grey_any
# `/` alone: an empty query keeps every row, this tab's included, so a band
# drawn back would show (a typed letter could filter those rows away).
tmux send-keys -t filt /
assert_status "opening the filter takes the band off" 0 wait_until 5 grey_none
tmux send-keys -t filt Escape
assert_status "and leaving it puts the band back" 0 wait_until 5 grey_any
tmux kill-session -t filt

# --- the edge of the view: j/k move the cursor, the wheel the screen ----------

# A pane too short for the list: a header line and nine rows of it. With
# --scroll-off=0 the cursor reaches the ninth row before the view moves, so
# the first row stays on screen; fzf's default of 3 scrolled three rows early,
# and it is the same margin at which a wheel scroll starts carrying the cursor.
# Its refresh (58) is its own (see fzf_pid).
tmux new-session -d -s edge -x 60 -y 10 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=11 AGENT_SIDEBAR_REFRESH=58 agent-sidebar"
edge_screen() { tmux capture-pane -p -t edge; }
# shellcheck disable=SC2329 # invoked by name through wait_until
edge_cursor_on() { grep -q "▌.*$1" <<<"$(edge_screen)"; }
assert_status "fixture: the short sidebar draws the list" 0 wait_until 10 edge_cursor_on "alpha-title"
# Rows from the top: alpha, its two agents, blank, delta and its two, blank,
# echo: the ninth, the last on screen.
tmux send-keys -t edge j j j j j j j j
assert_status "fixture: j walks the cursor to the last row on screen" 0 wait_until 5 edge_cursor_on "echo-title"
assert_contains "and the view has not moved: the first row is still shown" "$(edge_screen)" "alpha-title"

# The wheel itself cannot be driven here (a wheel report sent into the pane
# reached fzf as nothing), so its binding is read off the running fzf. Each
# direction on its own, so how the --bind is spelt does not matter.
edge_args=$(ps -o args= -p "$(fzf_pid 58)")
assert_contains "the running fzf binds the wheel up to offset-up (wheel not driven)" \
  "$edge_args" "scroll-up:offset-up"
assert_contains "and the wheel down to offset-down (wheel not driven)" \
  "$edge_args" "scroll-down:offset-down"
tmux kill-session -t edge

# --- a changed script restarts a running sidebar -----------------------------

# A sidebar lives for days; its fzf options are fixed when it starts. Edit the
# script under it (a newer file behind the same path) and the next tick must
# bring the new one up in the same pane, then leave it running.
tmux new-session -d -s side2 -x 60 -y 80 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=10 AGENT_SIDEBAR_REFRESH=1 agent-sidebar"
tmux set-option -t side2 remain-on-exit on
# shellcheck disable=SC2329 # invoked by name through wait_until
side2_showing() {
  case "$(tmux capture-pane -p -t side2)" in *"$1"*) return 0 ;; esac
  return 1
}
# shellcheck disable=SC2329 # invoked by name through wait_until
side2_fzf_other_than() {
  local p
  p=$(fzf_pid 1)
  [ -n "$p" ] && [ "$p" != "$1" ]
}
assert_status "fixture: a second sidebar draws the list" 0 wait_until 10 side2_showing "beta-title"
old_pid=$(fzf_pid 1)
newer="$work/agent-sidebar.newer"
# Its hint differs, so what comes up can be told to be the new script.
sed 's/⏎ go /⏎ GO /' "$repo/bin/agent-sidebar" >"$newer"
chmod +x "$newer"
touch -d "@$(($(date +%s) + 120))" "$newer"
ln -sfn "$newer" "$bin/agent-sidebar"
assert_status "after the script changes, the next tick starts a new fzf" 0 wait_until 10 side2_fzf_other_than "$old_pid"
assert_status "which is the new script's" 0 wait_until 10 side2_showing "⏎ GO "
assert_status "and draws the list" 0 wait_until 10 side2_showing "beta-title"
assert_eq "in the same pane, not a dead one" "0" "$(tmux display-message -p -t side2 '#{pane_dead}')"
new_pid=$(fzf_pid 1)
sleep 2.5 # more than two ticks of REFRESH=1
assert_eq "and, the script unchanged since, it keeps running" "$new_pid" "$(fzf_pid 1)"

test_summary
