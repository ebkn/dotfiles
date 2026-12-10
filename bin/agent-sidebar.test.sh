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
shown=$(cut -f2 <<<"$plain")

# --- the list ----------------------------------------------------------------

want_keys="T|1|1|$alpha_tty||||
A|1|1|$alpha_tty||$a_other_win|$a_other_pane|waiting
A|1|1|$alpha_tty||$a_main_win|$(pane_of alpha:a-main)|busy
H|||||||
T|5|5|$delta_tty||||
A|5|5|$delta_tty||$(tmux display-message -p -t delta:d-new '#{window_id}')|$(pane_of delta:d-new)|stalled
A|5|5|$delta_tty||$(tmux display-message -p -t delta:d-old '#{window_id}')|$(pane_of delta:d-old)|busy
H|||||||
T|6|6|$echo_tty||||
A|6|6|$echo_tty||$(tmux display-message -p -t echo:e-new '#{window_id}')|$(pane_of echo:e-new)|stalled
A|6|6|$echo_tty||$(tmux display-message -p -t echo:e-old '#{window_id}')|$(pane_of echo:e-old)|busy
H|||||||
T|2|2|$beta_tty||||
H|||||||
T|7|7|$foxtrot_tty||||
H|||||||
H|||||||
T|3|3|$remote_tty||||
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|asking
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|busy
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|stalled
H|||||||
T|4|4|$plain_tty||||
H|||||||
H|||||||
H|||||||
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|busy
H|||||||
H|||||||
H|||||||
A|||||$(tmux display-message -p -t gamma: '#{window_id}')|$(pane_of gamma:g-main)|busy"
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
assert_contains "the age is dimmed" "$(grep -F 'a-other' <<<"$rows")" $'🛑 \033[38;5;244m 5m\033[0m a-other'
# Hours past a day become days, so the age keeps to three cells.
assert_contains "an age of a day or more is shown in days" "$shown" " 3d remote-b"

# --- the window this sidebar is in comes first -----------------------------------

# Tab 4 is in the second WezTerm window: from there, that window's group is at
# the top, and the first window follows two blank rows later, its tabs in their
# own order. The hosts and "no tab" keep their place after the windows.
# Shared snapshot, so this reads the same build as above.
tabs_from() { # <tab> — the tab and heading rows of the list, in order
  AGENT_SIDEBAR_TAB=$1 agent-sidebar --rows | strip | awk -F'\t' '$1 ~ /^T/ || ($1 ~ /^H/ && $2 != "")' | cut -f2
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
  "T|4|4|$plain_tty||||
H|||||||
H|||||||
T|1|1|$alpha_tty||||" \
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
assert_contains "a tick reloads the list while the script is the one the sidebar started from" \
  "$(AGENT_SIDEBAR_STAMP=$started agent-sidebar --tick)" "reload-sync("
assert_eq "and ends fzf once the script has changed since" \
  "become(true)" "$(AGENT_SIDEBAR_STAMP=$((started - 1)) agent-sidebar --tick)"

# --- a wheel notch, headless ---------------------------------------------------

# The wheel moves the view (offset-down) and fzf pushes the cursor along when
# it would leave it; view is told the shift. A terminal's wheel report could
# not be delivered to fzf through tmux, so this is checked here, with the
# environment fzf would export: a view of 9 rows (FZF_LINES 11) over 31.
# From the top, one notch down puts the view at 1 and pushes the cursor to
# SCROLL_OFF rows below that (index 4, FZF_POS 5).
vstate="$work/view"
view_at() { # <offset before> <FZF_POS> <shift>: the labels, then the offset kept
  echo "$1" >"$vstate"
  AGENT_SIDEBAR_VIEW=$vstate FZF_LINES=11 FZF_MATCH_COUNT=31 FZF_POS=$2 \
    FZF_INPUT_STATE=hidden agent-sidebar --view "$3"
  cat "$vstate"
}
assert_eq "a notch down from the top scrolls the view one row" \
  "change-header-label( ⋯ 1 more above ⋯ )+change-border-label( ⋯ 21 more below ⋯ )
1" "$(view_at 0 5 1)"
# The focus event of that push can reach view before the shifted call does:
# then the shift must not be applied on top of a move already made.
assert_eq "the cursor push seen first does not move the view by itself" \
  "0" "$(view_at 0 5 0 | tail -1)"
assert_eq "a notch up from there scrolls it back" "0" "$(view_at 1 5 -1 | tail -1)"
assert_eq "a notch down at the bottom moves nothing" "22" "$(view_at 22 31 1 | tail -1)"
assert_eq "a notch up at the top moves nothing" "0" "$(view_at 0 1 -1 | tail -1)"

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
remote_key=$(awk -F'|' '$5 == "box" && $8 == "asking"' <<<"$keys")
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
  found { sub(/^▌ */, ""); print; if (++n == 4) exit }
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
# the same container. Its refresh tells two sidebars of this suite apart.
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

# --- the list continues past either edge ------------------------------------

# fzf does not say how far it has scrolled, so view works it out the way fzf
# does. These cases check that against the screen of a real fzf too short for
# the list: the labels must count exactly the rows the screen does not show,
# and the first row shown must be the one after those counted above. A wrong
# height (CHROME_LINES) shifts both counts; a wrong scroll-off model shows only
# after moving back up from the bottom, which is the last case.
# Its refresh (59) keeps fzf_pid from matching the other sidebars.
tmux new-session -d -s short -x 60 -y 12 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=10 AGENT_SIDEBAR_REFRESH=59 agent-sidebar"
short() { tmux capture-pane -p -t short; }
# shellcheck disable=SC2329 # invoked by name through wait_until
short_showing() {
  case "$(short)" in *"$1"*) return 0 ;; esac
  return 1
}
# One row as text to compare: the gutter, the indent fzf draws and the ages
# (which move with the clock) taken off.
norm() { sed -E 's/^▌//; s/^ +//; s/ *[0-9]+[smhd] / N /'; }
list=$(agent-sidebar --rows | strip | cut -f2 | norm)
total=$(wc -l <<<"$list" | tr -d ' ')
height=$((12 - 3)) # the pane, less the header and the rules over and under the list
# shellcheck disable=SC2329 # invoked by name through wait_until
labels_say() { # <above> <below> [pane]: both labels, as the screen shows them
  local s top bottom
  s=$(tmux capture-pane -p -t "${3:-short}")
  top=$(sed -n 2p <<<"$s")
  bottom=$(tail -1 <<<"$s")
  if [ "$1" -gt 0 ]; then
    case $top in *"⋯ $1 more above ⋯"*) ;; *) return 1 ;; esac
  else
    case $top in *more*) return 1 ;; esac
  fi
  if [ "$2" -gt 0 ]; then
    case $bottom in *"⋯ $2 more below ⋯"*) ;; *) return 1 ;; esac
  else
    case $bottom in *more*) return 1 ;; esac
  fi
}
first_shown() { short | sed -n 3p | norm; }
# The short pane finds its tab from WEZTERM_PANE=10 (tab 1), the same tab the
# exported AGENT_SIDEBAR_TAB names for `list` above: the two must agree for
# first_shown to be compared against the right order.

assert_status "a list that fits has no label on either rule" 0 wait_until 5 labels_say 0 0 side

assert_status "fixture: the short sidebar draws the list" 0 wait_until 10 short_showing "alpha-title"
assert_status "at the top, nothing is above and the rest is counted below" \
  0 wait_until 5 labels_say 0 $((total - height))
# The open filter takes two lines from the list (the input and the separator
# under it): two more rows are below. `/` alone matches every row, so only the
# height changes.
tmux send-keys -t short /
assert_status "with the filter open, the list is two rows shorter and the count follows" \
  0 wait_until 5 labels_say 0 $((total - height + 2))
tmux send-keys -t short Escape
assert_status "and closing it gives the row back" \
  0 wait_until 5 labels_say 0 $((total - height))
# The lit cursor: exactly one screen line carries the bg+ colour, and it is
# the one with the pointer. fzf colours the text of the cursor row even
# without --highlight-line; what that option adds is the colour running on to
# the pane's right edge (60 cells), which is what makes the row easy to find.
lit=$(tmux capture-pane -p -e -N -t short | grep -F $'\033[48;2;71;82;88m' | strip)
assert_eq "the cursor row, and only it, is lit" "1" "$(grep -c . <<<"$lit")"
assert_contains "and it is the pointer row" "$lit" "▌"
assert_eq "lit to the right edge of the pane, not just under its text" "60" "${#lit}"
tmux send-keys -t short G
assert_status "at the bottom, the rest is counted above and nothing below" \
  0 wait_until 5 labels_say $((total - height)) 0
# Back up from the bottom: fzf keeps three rows between the cursor and the top
# edge. From the last of nine rows, five presses bring the cursor to the
# fourth row and the view stays; each of the next three scrolls it by one.
tmux send-keys -t short k k k k k k k k
above=$((total - height - 3))
assert_status "after moving back up, the labels follow the view" \
  0 wait_until 5 labels_say "$above" 3
assert_eq "and the first row on screen is the one after those counted above" \
  "$(sed -n "$((above + 1))p" <<<"$list")" "$(first_shown)"
# Taller by four: the view (offset total-12, cursor nine rows from the end)
# can no longer reach past the last row, so fzf pulls it back to total-13 and
# nothing is left below. Only the resize event can tell view of the new height.
tmux resize-window -t short -y 16
tall=$((16 - 3))
assert_status "after the pane grows, the labels follow the new height" \
  0 wait_until 5 labels_say $((total - tall)) 0
assert_eq "and the first row on screen is still the one after those counted above" \
  "$(sed -n "$((total - tall + 1))p" <<<"$list")" "$(first_shown)"
tmux kill-session -t short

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
