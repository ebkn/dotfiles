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
#   * that a click goes where the row says — the tab raised, focus on its pane,
#     an agent's own tmux window brought forward, a tab opened on a detached
#     session — and refuses where it cannot.
#   * that the expensive half runs once per tick however many sidebars ask.
#   * that no key does anything: the sidebar does not exit on any, which is
#     what makes it a sidebar rather than a picker, and no cursor is drawn.
#   * that a sidebar starts with its own tab in view, and keeps it in view as
#     rows come and go above it.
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
# A spawn fails while this file exists, as with no WezTerm to open a tab in.
[ "\$1" = spawn ] && [ -e "$work/spawn-fails" ] && exit 1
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
mkdir -p "$dirs"/a-main "$dirs"/a-other "$dirs"/d-old "$dirs"/d-new "$dirs"/e-new "$dirs"/g-main "$dirs"/i-main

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
# india: a tab with a single agent, which is one row with its tab. Its window
# is not the one in view, so the row is told to be the agent's by the click
# (below), and to be the tab's by the title it shows.
tmux new-session -d -s india -n i-shell "$IDLE"
tmux new-window -d -t india -n i-main -c "$dirs/i-main" "$IDLE"
agent india:i-main busy 50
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
for s in alpha beta delta echo india remote; do attach "$s"; done
assert_status "fixture: six clients attached" 0 wait_until 10 client_count 6

alpha_tty=$(tty_of alpha)
beta_tty=$(tty_of beta)
delta_tty=$(tty_of delta)
echo_tty=$(tty_of echo)
india_tty=$(tty_of india)
remote_tty=$(tty_of remote)
i_main_win=$(tmux display-message -p -t india:i-main '#{window_id}')
i_main_pane=$(pane_of india:i-main)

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
  {"window_id": 1, "tab_id": 8, "pane_id": 8, "title": "▶ india-title", "tty_name": "$india_tty"},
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
# The rule between groups runs past the edge too, and is shown as three cells.
shown=$(cut -f2 <<<"$plain" | sed -E 's/ +$//; s/^(─)+$/───/')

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
T|3|3|$remote_tty|||||t3
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|/srv/work|t3
W|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|/srv/work|t3
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|%11|t3
A|3|3|$remote_tty|box|$(tmux display-message -p -t "$ssh_pane" '#{window_id}')|$ssh_pane|%12|t3
H||||||||
T|8|8|$india_tty||$i_main_win|$i_main_pane|$dirs/i-main|t8
H||||||||
T|4|4|$plain_tty|||||t4
H||||||||
H||||box||||hbox
A||||box|||/srv/far|hbox
H||||||||
H||||~||||h~
A|||||$(tmux display-message -p -t gamma: '#{window_id}')|$(pane_of gamma:g-main)|$dirs/g-main|h~"
assert_eq "every tab of every window, each agent under the tab showing its session; tabs and agents blocked first, then the most recent" \
  "$want_keys" "$keys"
# fzf tracks the cursor by key (--id-nth 1): a note row sharing its agent's
# key would make two rows one.
assert_eq "no two rows share a key, a note's included" "" \
  "$(grep -v '^H' <<<"$keys" | sort | uniq -d)"
# A note row only under an agent with something to say: a-main has neither
# a note nor a what, so nothing follows it.
assert_eq "an agent with no note has no row under it" "0" \
  "$(grep -c "^W|.*|$(pane_of alpha:a-main)|" <<<"$keys" || true)"

# The whole screen, ages masked (they move with the clock): no row indented but the notes,
# one blank row between the tabs of a window, a rule between groups, none
# before the first. india's one agent is on its tab's row, under the tab's
# title, not the agent's window name (i-main).
want_shown="alpha-title
🛑 N a-other +1
▶ N a-main

delta-title
🟢 N d-new
▶ N Explore +1

echo-title
🟢 N e-new
▶ N e-old

beta-title

foxtrot-title
───
ssh remote-title
🛑 N remote-title +1
       which one?
▶ N remote-a
🟢 N remote-b

▶ N india-title

plain-title
───
ssh box
▶ N far-win
───
no tab
▶ N g-main +2"
assert_eq "every row as drawn: no indent, a blank row between tabs, a rule between groups" \
  "$want_shown" "$(sed -E 's/ *[0-9]+[smhd] / N /' <<<"$shown")"

assert_not_contains "a sidebar pane is never listed as a tab" "$shown" "agent-sidebar"
# Exact rows, so a glyph left anywhere in front of the name fails.
assert_eq "this tab's row drops the glyphs its agent rows show" \
  "alpha-title" "$(grep -F 'alpha-title' <<<"$shown")"
# No ▸ in front: the band says where you are. The row is bold, nothing more.
assert_contains "this tab's row is bold" "$(grep -F 'alpha-title' <<<"$rows")" $'\033[1malpha-title'
assert_not_contains "another tab's row is not" "$(grep -F 'beta-title' <<<"$rows")" $'\033[1m'
assert_eq "another tab is not marked" "beta-title" "$(grep -F 'beta-title' <<<"$shown")"
assert_eq "an ssh tab drops them too, behind its tag (below)" \
  "ssh remote-title" "$(grep -m1 -F 'remote-title' <<<"$shown")"
# The tag alone is in the colours wezterm.lua gives an ssh tab (SSH_TAB_ACTIVE:
# fg, then bg); the title after it is drawn as any other title is.
ssh_tag=$'\033[38;2;214;153;182;48;2;70;63;72mssh\033[0m '
assert_eq "an ssh tab is its title behind an ssh tag in the ssh tab's colours" \
  "${ssh_tag}remote-title" "$(grep -m1 -F 'remote-title' <<<"$rows" | cut -f2)"
assert_eq "and so is the host its remote agents are listed under" \
  "${ssh_tag}box" "$(grep -F 'box' <<<"$rows" | grep '^H' | cut -f2)"
assert_not_contains "a local tab has no tag" "$(grep -F 'plain-title' <<<"$rows")" "$ssh_tag"
assert_contains "an agent row shows glyph, age, window and how many more agents share its directory" \
  "$shown" "🛑  5m a-other +1"
# a-other waits on a permission prompt: its note names the tool call, which is
# left out. remote-title asks a question (asking), which is the one note shown.
assert_not_contains "a permission prompt's note is not shown" "$shown" "needs permission"
# The age masked as above: the row was stamped 30 s before the render, and on a
# loaded runner the sessions and clients before it took past the next second,
# so an exact "30s" failed now and then with the row and its note both right.
assert_contains "a question is, on the line under its agent" \
  "$(sed -E 's/ *[0-9]+[smhd] / N /' <<<"$shown")" "🛑 N remote-title +1
       which one?"
# The age is dimmed, as the note is; the window name, which says what the agent
# is, is not.
# Read without a band (no tab of its own), which re-opens after each reset.
assert_contains "the age is dimmed" "$(AGENT_SIDEBAR_TAB='' agent-sidebar --rows | grep -F 'a-other' | head -1)" $'🛑 \033[38;5;244m 5m\033[0m a-other'
# Hours past a day become days, so the age keeps to three cells.
assert_contains "an age of a day or more is shown in days" "$shown" " 3d remote-b"
# The rule is dimmed, as the age is, and runs past the pane's edge for fzf to
# cut: no width is known here, and a short one would end mid-pane.
rule=$(awk -F'\t' '$2 ~ /─/ { print $2; exit }' <<<"$rows")
assert_contains "the rule between groups is dimmed" "$rule" $'\033[38;5;244m─'
assert_eq "and runs past the pane's edge" "1" \
  "$(strip <<<"$rule" | awk '{ print (gsub(/─/, "") >= 200) }')"

# --- a tab with one agent is one row -------------------------------------------

# The merged row is the tab's (its key is a T row, so it is marked and banded
# as a tab), and goes where the agent is (the click case below).
india_row=$(AGENT_SIDEBAR_TAB=8 agent-sidebar --rows | grep -F 'india-title')
assert_eq "its own sidebar marks it, glyph and all" \
  "▶ N india-title" "$(strip <<<"$india_row" | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')"
assert_contains "and draws it on the band" "$india_row" $'\033[48;2;79;88;94m'
# Bold re-opened after each reset inside it, or the dimmed age would end the
# mark's bold before the title.
assert_contains "and the title after the dimmed age is still bold" \
  "$india_row" $'\033[1m india-title'
# A second agent in that tab, in another directory: two rows, so the tab gets
# its own row back and the agents go under it.
mkdir -p "$dirs/i-two"
tmux new-window -d -t india -n i-two -c "$dirs/i-two" "$IDLE"
agent india:i-two busy 5
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"
assert_eq "a second agent splits it back into a tab row and its agents" "india-title
▶ N i-two
▶ N i-main" "$(agent-sidebar --rows | strip | awk -F'\t' '$1 ~ /^[TA]\|8\|/ { print $2 }' | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')"
tmux kill-window -t india:i-two
# One row, not one agent: a second agent in the same directory is one bundle,
# so the tab stays merged and says +1.
tmux new-window -d -t india -n i-twin -c "$dirs/i-main" "$IDLE"
agent india:i-twin busy 300
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"
assert_eq "two agents in one directory are one row, so the tab stays merged" "▶ N india-title +1" \
  "$(agent-sidebar --rows | strip | awk -F'\t' '$1 ~ /^[TA]\|8\|/ { print $2 }' | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')"
# The rest of the suite expects india with its one agent: put it back.
tmux kill-window -t india:i-twin
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"

# --- project:session names -------------------------------------------------------

# Names are <project>:<session> (agent-label.md). The session part is dropped
# from a project that only one session shows across every tab, as the tab bar
# does: beta and foxtrot show two sessions of proj, so both keep theirs; plain
# is the only tab on solo. A window name on an agent row follows the same
# count. (An ssh tab's title goes through the same collapse after its lead is
# split off; the remote fixture's window name has no ":", so it is not
# asserted here.) What an agent is doing follows its name,
# except while it asks a question (asking): any other note gives way to it.
cp "$work/wez.json" "$work/wez.json.orig"
sed -i.bak -e 's/"beta-title"/"proj:one"/' -e 's/"foxtrot-title"/"proj:two"/' \
  -e 's/"plain-title"/"solo:only"/' "$work/wez.json"
label_panes="$(pane_of alpha:a-main) $(pane_of alpha:a-other)"
for p in $label_panes; do
  tmux set-option -p -t "$p" @claude_session_id "sid-$p"
  tmux set-option -p -t "$p" @agent_label_sid "sid-$p"
  tmux set-option -p -t "$p" @agent_what 'fix the thing'
done
# By id: a ":" in the name would read as a session:window target.
a_main_win=$(tmux display-message -p -t alpha:a-main '#{window_id}')
tmux rename-window -t "$a_main_win" 'solo:only'
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"
names=$(agent-sidebar --rows | strip | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')
assert_contains "two sessions of a project keep their names" "$names" "proj:one"
assert_contains "the other one too" "$names" "proj:two"
assert_contains "a project one tab shows is its name alone" "$names" $'\nsolo\n'
assert_contains "an agent window on it too, then what it is doing on the line under it" "$names" "▶ N solo
       fix the thing"
# A permission prompt's note is the tool call: what the agent is doing is
# shown instead, as it would be were the agent not blocked.
assert_contains "a permission prompt's note gives way to what it is doing" "$names" "🛑 N a-other +1
       fix the thing"
assert_not_contains "and the note itself is not shown" "$names" "needs permission"
assert_contains "what it is doing is dimmed" "$(agent-sidebar --rows | grep -F 'fix the thing')" \
  $'\033[38;5;244mfix the thing'
# A question is the one note that wins over what the agent is doing: it is
# what to read before going there. With no question text, asking shows what
# it is doing, never an empty line.
# By id: the window is named solo:only here.
main_pane=$(pane_of "$a_main_win")
main_state=$(tmux show-options -p -v -t "$main_pane" @claude_state)
tmux set-option -p -t "$main_pane" @claude_state asking
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"
names=$(agent-sidebar --rows | strip | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')
assert_contains "asking with no question shows what it is doing" "$names" "solo
       fix the thing"
tmux set-option -p -t "$main_pane" @claude_note 'which branch?'
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"
names=$(agent-sidebar --rows | strip | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')
assert_contains "a question wins over what it is doing" "$names" "solo
       which branch?"
assert_eq "and what it is doing is not shown beside it" "1" \
  "$(grep -c 'fix the thing' <<<"$names")"
tmux set-option -p -t "$main_pane" @claude_state "$main_state"
tmux set-option -p -u -t "$main_pane" @claude_note
# The rest of the suite expects the names it had.
mv "$work/wez.json.orig" "$work/wez.json"
tmux rename-window -t "$a_main_win" a-main
for p in $label_panes; do
  for o in @claude_session_id @agent_label_sid @agent_what; do tmux set-option -p -u -t "$p" "$o"; done
done
rm -f "$TMPDIR/agent-sidebar-$UID/snapshot"

# --- the window this sidebar is in comes first -----------------------------------

# Tab 4 is in the second WezTerm window: from there, that window's group is at
# the top, and the first window follows a rule later, its tabs in their own
# order. The hosts and "no tab" keep their place after the windows.
tabs_from() { # <tab> — the tab and heading rows of the list, in order
  AGENT_SIDEBAR_TAB=$1 agent-sidebar --rows | strip |
    awk -F'\t' '$1 ~ /^T/ || ($1 ~ /^H/ && $2 != "" && $2 !~ /^─/)' | cut -f2 |
    sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /'
}
assert_eq "the WezTerm window this sidebar is in is listed first" \
  "ssh remote-title
▶ N india-title
plain-title
alpha-title
delta-title
echo-title
beta-title
foxtrot-title
ssh box
no tab" "$(tabs_from 4)"
assert_eq "and is set off from the next by a rule, as any group is" \
  "T|4|4|$plain_tty|||||t4
H||||||||
T|1|1|$alpha_tty|||||t1" \
  "$(AGENT_SIDEBAR_TAB=4 agent-sidebar --rows | strip | cut -f1 | grep -A2 '^T|4|')"
# A sidebar whose tab is not in the list (its tab could not be read) has no
# window to put first: every group keeps the shared order, nothing is marked.
assert_eq "a sidebar whose tab is not listed keeps the shared order" \
  "alpha-title
delta-title
echo-title
beta-title
foxtrot-title
ssh remote-title
▶ N india-title
plain-title
ssh box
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
# The rows under a heading or tab, up to the next blank row or rule.
under() { awk -v h="$1" '$0 == h { on = 1; next } on && ($0 == "" || $0 ~ /^─/) { exit } on' <<<"$2"; }
box_all="🛑 N remote-title +1
       which one?
▶ N far-win
▶ N remote-a
🟢 N remote-b"

# The remote window in view has no agent: nothing names a session, so the tab
# lists none, and none is guessed for it.
tmux select-pane -t "$ssh_pane" -T "🟢remote-idle"
out=$(remote_shown)
assert_eq "an ssh tab whose remote window has no agent lists no agents" \
  "" "$(under "ssh remote-title" "$out")"
assert_eq "and its session's agents stay under the host" "$box_all" "$(under "ssh box" "$out")"
tmux select-pane -t "$ssh_pane" -T "🛑remote-title"

# Two sessions with an agent in a window of that name: either could be the one
# in view, so the tab takes neither.
printf 'box\ttwin-sess\t@14\t%%14\tremote-title\tbusy\t%s\t\t\t\t/srv/twin\n' "$((now - 50))" >>"$remote_rows"
out=$(remote_shown)
assert_eq "an ssh tab whose window name two remote sessions share lists no agents" \
  "" "$(under "ssh remote-title" "$out")"
assert_eq "and both sessions stay under the host" "🛑 N remote-title +1
       which one?
▶ N far-win
▶ N remote-title
▶ N remote-a
🟢 N remote-b" "$(under "ssh box" "$out")"
cp "$remote_rows.orig" "$remote_rows"

# Two agents behind the title, both in the tab's own session (a second pane in
# that window): one session, not two, so the tab still takes it.
printf 'box\tremote-sess\t@9\t%%16\tremote-title\tbusy\t%s\t\t\t\t/srv/side\n' "$((now - 40))" >>"$remote_rows"
out=$(remote_shown)
assert_eq "two agents in the window the title names, in one session, still match the tab" \
  "🛑 N remote-title +1
       which one?
▶ N remote-title
▶ N remote-a
🟢 N remote-b" "$(under "ssh remote-title" "$out")"
cp "$remote_rows.orig" "$remote_rows"

# A window of that name on another host is not a rival: the tab is connected
# to box, so only box is asked.
printf 'yonder\tfar-sess\t@15\t%%15\tremote-title\tbusy\t%s\t\t\t\t/srv/yonder\n' "$((now - 50))" >>"$remote_rows"
out=$(remote_shown)
assert_eq "a same-named window on another host does not unmatch the tab" \
  "🛑 N remote-title +1
       which one?
▶ N remote-a
🟢 N remote-b" "$(under "ssh remote-title" "$out")"
assert_eq "and that host keeps its own agent" "▶ N remote-title" "$(under "ssh yonder" "$out")"
cp "$remote_rows.orig" "$remote_rows"

# An ssh tab whose remote session has a single agent row merges like a local
# one, and the row carries the LOCAL ssh pane, the only pane a click can focus.
head -2 "$remote_rows.orig" >"$remote_rows"
rm -f "$snap"
merged_key=$(agent-sidebar --rows | strip | cut -f1 | grep '^T|3|')
ssh_win=$(tmux display-message -p -t "$ssh_pane" '#{window_id}')
assert_eq "an ssh tab with one remote agent is one row, keyed to its ssh pane" \
  "T|3|3|$remote_tty|box|$ssh_win|$ssh_pane|/srv/work|t3" "$merged_key"
assert_eq "drawn as the agent under the tab's tagged title" \
  "🛑 N ssh remote-title" \
  "$(agent-sidebar --rows | strip | grep '^T|3|' | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /')"
tmux select-window -t remote:r-other
agent-sidebar --go "$merged_key" >/dev/null
assert_eq "and a click brings the ssh pane's window forward" \
  "$ssh_win" "$(tmux display-message -p -t remote: '#{window_id}')"
# The merged row's note is under it too, on a W row keyed as the row above,
# so a click on the note goes where the merged row goes.
note_row=$(agent-sidebar --rows | strip | grep '^W|3|')
assert_eq "a merged tab's note is on a row of its own under it" \
  "W|3|3|$remote_tty|box|$ssh_win|$ssh_pane|/srv/work|t3"$'\t'"       which one?" \
  "$(sed -E 's/ +$//' <<<"$note_row")"
tmux select-window -t remote:r-other
agent-sidebar --go "$(cut -f1 <<<"$note_row")" >/dev/null
assert_eq "and a click on that note brings the ssh pane's window forward" \
  "$ssh_win" "$(tmux display-message -p -t remote: '#{window_id}')"
cp "$remote_rows.orig" "$remote_rows"
rm -f "$snap"

# A local agent beside the ssh pane: the tab holds both kinds, so the tag moves
# off the tab title onto each remote agent row, and the rows are one list in
# the usual order (the blocked remote one before the newer local one).
mkdir -p "$dirs/r-local"
tmux new-window -d -t remote -n r-local -c "$dirs/r-local" "$IDLE"
agent remote:r-local busy 10
out=$(remote_shown)
assert_eq "a tab with local and ssh agents tags the remote rows, not the tab" \
  "🛑 N ssh remote-title +1
       which one?
▶ N r-local
▶ N ssh remote-a
🟢 N ssh remote-b" "$(under "remote-title" "$out" | sed -E 's/ +$//')"
assert_status "and the tab title has no tag" 1 grep -qx "ssh remote-title" <<<"$out"
tmux kill-window -t remote:r-local
rm -f "$snap"

# A local pane beside the ssh pane, in the window in view, with no agent in it:
# the window mixes them though the agents do not. tmux-pane-titles would name
# it by its pane labels, "≫" for the ssh one. The tab is the local name alone,
# untagged, and the remote agents carry the tag.
local_pane=$(tmux split-window -d -P -F '#{pane_id}' -t "$ssh_pane" "$IDLE")
tmux rename-window -t remote:r-main "≫,r-loc"
mixed_all="🛑 N ssh remote-title +1
       which one?
▶ N ssh remote-a
🟢 N ssh remote-b"
out=$(remote_shown)
assert_eq "a window mixing ssh and local panes is its local name, its remote rows tagged" \
  "$mixed_all" "$(under "r-loc" "$out" | sed -E 's/ +$//')"
assert_not_contains "and nothing shows the window name raw" "$out" "≫,r-loc"
# With the local pane active the tab title is that window name itself, the
# case first seen drawn as "ssh ≫,dotfiles".
sed -i.bak 's/"≫ 🛑remote-title"/"≫,r-loc"/' "$work/wez.json"
out=$(remote_shown)
assert_eq "the same with the local pane active, whose tab title is the window name" \
  "$mixed_all" "$(under "r-loc" "$out" | sed -E 's/ +$//')"
assert_not_contains "and the window name is not drawn raw there either" "$out" "≫,r-loc"
mv "$work/wez.json.bak" "$work/wez.json"
# The ssh pane matches no remote agent: the tab is the local name alone, with
# no row for the ssh pane, and the agents stay under their host.
tmux select-pane -t "$ssh_pane" -T "🟢remote-idle"
out=$(remote_shown)
assert_status "an unmatched ssh pane in a mixed window leaves the local name" 0 grep -qx "r-loc" <<<"$out"
assert_eq "and no row under it" "" "$(under "r-loc" "$out")"
# A local agent in the local pane is then the one row, merged into the tab as
# any tab with one agent is: only a remote one is kept apart.
tmux set-option -p -t "$local_pane" @claude_state busy
tmux set-option -p -t "$local_pane" @claude_since "$((now - 15))"
out=$(remote_shown)
assert_status "a mixed window with one local agent still merges it into the tab" \
  0 grep -qx "▶ N r-loc" <<<"$(sed -E 's/ +$//' <<<"$out")"
tmux set-option -p -t "$local_pane" -u @claude_state
tmux set-option -p -t "$local_pane" -u @claude_since
tmux select-pane -t "$ssh_pane" -T "🛑remote-title"
# One remote agent: merged into the tab it would be drawn as the local name,
# untagged, so it stays a row of its own under the tab, with its tag.
head -2 "$remote_rows.orig" >"$remote_rows"
out=$(remote_shown)
assert_eq "a mixed window with one remote agent keeps it a tagged row under the tab" \
  "🛑 N ssh remote-title
       which one?" "$(under "r-loc" "$out" | sed -E 's/ +$//')"
cp "$remote_rows.orig" "$remote_rows"
tmux kill-pane -t "$local_pane"
tmux rename-window -t remote:r-main r-main
rm -f "$snap"

# --- the tick: reload, or restart for a changed script ------------------------

started=$(date -r "$bin/agent-sidebar" +%s)
# Tracked by key across the rebuild: the undrawn cursor stays on its row, so
# the view stays where it was however rows come and go above it.
assert_eq "while the script is unchanged, a tick reloads, tracking the cursor's row" \
  "track-current+reload-sync($bin/agent-sidebar --rows)" \
  "$(AGENT_SIDEBAR_STAMP=$started agent-sidebar --tick)"
assert_eq "and ends fzf once the script has changed since" \
  "become(true)" "$(AGENT_SIDEBAR_STAMP=$((started - 1)) agent-sidebar --tick)"

# --- this tab's block on grey ----------------------------------------------------

# This sidebar is tab 1's (AGENT_SIDEBAR_TAB): alpha's tab row and its agents
# are on the band grey, padded past the pane's edge so the grey runs to it, and
# no row of another block is grey. The band is re-opened after every reset in
# a row, or the dimmed age would end it halfway.
band=$'\033[48;2;79;88;94m'
grey_rows() { grep -F "$band" | strip | cut -f2 | sed -E 's/ +$//; s/ *[0-9]+[smhd] / N /'; }
assert_eq "this tab's whole block is on grey, and nothing else" "alpha-title
🛑 N a-other +1
▶ N a-main" "$(grey_rows <<<"$rows")"
assert_eq "the grey runs past the pane's edge, for fzf to cut" "1" \
  "$(grep -F 'alpha-title' <<<"$rows" | strip | cut -f2 | awk '{ print (length($0) >= 200) }')"
assert_contains "and survives the reset after the dimmed age" \
  "$(grep -F 'a-other' <<<"$rows" | head -1)" $'\033[0m'"$band a-other"
assert_eq "an ssh tab's sidebar greys its own block: the tab and its remote agents" \
  "ssh remote-title
🛑 N remote-title +1
       which one?
▶ N remote-a
🟢 N remote-b" "$(AGENT_SIDEBAR_TAB=3 agent-sidebar --rows | grey_rows)"
assert_eq "a sidebar with no tab of its own greys nothing" "" \
  "$(AGENT_SIDEBAR_TAB='' agent-sidebar --rows | grey_rows)"
assert_eq "nor does one whose tab is not listed" "" \
  "$(AGENT_SIDEBAR_TAB=99 agent-sidebar --rows | grey_rows)"

# --- a click -------------------------------------------------------------------

: >"$work/wez.log"
out=$(agent-sidebar --go "$(grep "^T|2|" <<<"$keys")")
wez=$(cat "$work/wez.log")
assert_contains "a tab row raises that tab" "$wez" "activate-tab --tab-id 2"
assert_contains "and focuses its pane, leaving the sidebar" "$wez" "activate-pane --pane-id 2"
# The footer, not the header: the header holds the keys, and must keep them.
assert_eq "and clears a refusal left in the footer" "change-footer()" "$out"

: >"$work/wez.log"
agent-sidebar --go "$(grep -F "|$a_other_pane|" <<<"$keys" | grep '^A')" >/dev/null
assert_eq "an agent row brings its own tmux window forward" \
  "$a_other_win" "$(tmux display-message -p -t alpha: '#{window_id}')"
assert_contains "and raises the tab showing its session" "$(cat "$work/wez.log")" "activate-tab --tab-id 1"
tmux select-window -t alpha:a-main

# The note under an agent is part of its row: a click on it goes there too.
# remote-title's question is the one note under an agent row.
: >"$work/wez.log"
tmux select-window -t remote:r-other
agent-sidebar --go "$(grep '^W|3|' <<<"$keys")" >/dev/null
assert_eq "a click on the note under an agent goes to that agent" \
  "$ssh_win" "$(tmux display-message -p -t remote: '#{window_id}')"
assert_contains "and raises its tab" "$(cat "$work/wez.log")" "activate-tab --tab-id 3"

# india's one row stands for its agent as well as its tab: a click goes to the
# agent's window, not to whatever window the session was showing.
: >"$work/wez.log"
agent-sidebar --go "$(grep "^T|8|" <<<"$keys")" >/dev/null
assert_eq "a tab merged with its one agent brings the agent's window forward" \
  "$i_main_win" "$(tmux display-message -p -t india: '#{window_id}')"
assert_contains "and raises its tab" "$(cat "$work/wez.log")" "activate-tab --tab-id 8"
tmux select-window -t india:i-shell

# Tab 4 is in the other WezTerm window. activate-tab alone switches tabs inside
# that window without raising it; the user var written to its tty is what makes
# wezterm.lua raise the window.
: >"$work/wez.log"
agent-sidebar --go "$(grep "^T|4|" <<<"$keys")" >/dev/null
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

# gamma is detached: its row opens a tab on it, in this sidebar's window, with
# the agent's window in view. The window is moved away first, so that is seen.
gamma_key=$(grep "|h~$" <<<"$keys" | tail -1)
g_main_win=$(tmux display-message -p -t gamma:g-main '#{window_id}')
tmux select-window -t gamma:g-old
: >"$work/wez.log"
out=$(agent-sidebar --go "$gamma_key")
assert_eq "an agent in a detached session opens a tab on that session" \
  "spawn --pane-id 10 -- $(command -v tmux) attach -t =gamma" "$(grep '^spawn' "$work/wez.log")"
assert_eq "with the agent's window in view" "$g_main_win" "$(tmux display-message -p -t gamma: '#{window_id}')"
assert_eq "and clears a refusal left in the footer" "change-footer()" "$out"

: >"$work/spawn-fails"
assert_eq "a tab that could not be opened is said, not passed over" \
  "change-footer(could not open a tab)" "$(agent-sidebar --go "$gamma_key")"
rm -f "$work/spawn-fails"

# prefix + A shows an agent through a mirror session (_agent_*) sharing its
# windows, so the pane is in two sessions: the tab must get the real one.
tmux new-session -d -t gamma -s _agent_0
: >"$work/wez.log"
agent-sidebar --go "$gamma_key" >/dev/null
assert_contains "never on a popup's mirror of it" "$(cat "$work/wez.log")" "attach -t =gamma"
tmux kill-session -t _agent_0

# The row is up to a tick old. A client that attached since must not get a
# second one beside it: go to its tab if it has one, else refuse.
attach gamma
assert_status "fixture: gamma has a client" 0 wait_until 10 client_count 7
: >"$work/wez.log"
out=$(agent-sidebar --go "$gamma_key")
assert_eq "a session a client outside WezTerm shows is refused" \
  "change-footer(open outside this WezTerm)" "$out"
assert_not_contains "and gets no second client" "$(cat "$work/wez.log")" "spawn"
cp "$work/wez.json" "$work/wez.json.orig"
jq --arg tty "$(tty_of gamma)" \
  '. + [{window_id: 1, tab_id: 9, pane_id: 9, title: "gamma-title", tty_name: $tty}]' \
  "$work/wez.json.orig" >"$work/wez.json"
: >"$work/wez.log"
agent-sidebar --go "$gamma_key" >/dev/null
assert_contains "a session given a tab since the row was drawn raises that tab" \
  "$(cat "$work/wez.log")" "activate-tab --tab-id 9"
assert_not_contains "and opens no other" "$(cat "$work/wez.log")" "spawn"
# Two clients, one in a tab and one not, whichever tmux lists first: the tab
# is found either way, since it is given to each client in turn.
attach gamma
assert_status "fixture: gamma has two clients" 0 wait_until 10 client_count 8
for tty in $(tty_of gamma); do
  jq --arg tty "$tty" \
    '. + [{window_id: 1, tab_id: 9, pane_id: 9, title: "gamma-title", tty_name: $tty}]' \
    "$work/wez.json.orig" >"$work/wez.json"
  : >"$work/wez.log"
  agent-sidebar --go "$gamma_key" >/dev/null
  assert_contains "a tab is found beside a client outside WezTerm ($tty)" \
    "$(cat "$work/wez.log")" "activate-tab --tab-id 9"
done
mv "$work/wez.json.orig" "$work/wez.json"
tmux detach-client -s =gamma
assert_status "fixture: gamma is detached again" 0 wait_until 10 client_count 6

# other-sess runs on box and no local pane shows it. The remote tab is on box
# too, but is not where this agent is: raising it would be a wrong answer.
far_key=$(grep -F '|/srv/far|' <<<"$keys")
: >"$work/wez.log"
out=$(agent-sidebar --go "$far_key")
assert_eq "a remote agent no local pane shows is refused, short enough for the pane" \
  "change-footer(no tab found for this agent)" "$out"
assert_eq "and nothing is raised" "" "$(cat "$work/wez.log")"
assert_contains "and its name is dimmed, as a click on it goes nowhere" \
  "$(grep -F 'far-win' <<<"$rows")" $'\033[38;5;244mfar-win\033[0m'
assert_not_contains "which a row that opens a tab is not" \
  "$(grep -F 'g-main' <<<"$rows")" $'\033[38;5;244mg-main'

# The tab that showed it was closed: its tmux session and ssh connection live
# on, detached, and the pane's title still names the remote window.
tmux new-session -d -s parked -n p-main "$IDLE"
parked_pane=$(pane_of parked:p-main)
tmux set-option -p -t "$parked_pane" @ssh_host box
tmux select-pane -t "$parked_pane" -T "▶ far-win"
rm -f "$snap"
far_key=$(agent-sidebar --rows | strip | cut -f1 | grep -F '|/srv/far|')
assert_eq "a remote agent in a detached ssh session is keyed to that session's pane" \
  "A||||box|$(tmux display-message -p -t "$parked_pane" '#{window_id}')|$parked_pane|/srv/far|hbox" "$far_key"
: >"$work/wez.log"
agent-sidebar --go "$far_key" >/dev/null
assert_contains "and a click opens a tab on it" "$(cat "$work/wez.log")" "attach -t =parked"
tmux kill-session -t parked

# The same pane in a popup's session: a popup never gets a tab, so it is no
# match, and the row stays one with nowhere to go.
tmux new-session -d -s _popup_box -n p-box "$IDLE"
popup_pane=$(pane_of _popup_box:p-box)
tmux set-option -p -t "$popup_pane" @ssh_host box
tmux select-pane -t "$popup_pane" -T "▶ far-win"
rm -f "$snap"
assert_eq "an ssh pane in a popup is never what a remote agent's row goes to" \
  "A||||box|||/srv/far|hbox" "$(agent-sidebar --rows | strip | cut -f1 | grep -F '|/srv/far|')"
tmux kill-session -t _popup_box

# A second ssh pane in a session a tab shows. The tab lists only its first
# one's agents, so this agent stays under the host, but a click goes to the tab.
tmux new-window -d -t remote -n r-far "$IDLE"
r_far_pane=$(pane_of remote:r-far)
r_far_win=$(tmux display-message -p -t "$r_far_pane" '#{window_id}')
tmux set-option -p -t "$r_far_pane" @ssh_host box
tmux select-pane -t "$r_far_pane" -T "▶ far-win"
rm -f "$snap"
far_key=$(agent-sidebar --rows | strip | cut -f1 | grep -F '|/srv/far|')
assert_eq "a remote agent in a tab's second ssh pane is keyed to that tab and pane" \
  "A|3|3|$remote_tty|box|$r_far_win|$r_far_pane|/srv/far|hbox" "$far_key"
: >"$work/wez.log"
agent-sidebar --go "$far_key" >/dev/null
assert_contains "and a click raises the tab" "$(cat "$work/wez.log")" "activate-tab --tab-id 3"
assert_not_contains "opening no other" "$(cat "$work/wez.log")" "spawn"
tmux kill-window -t remote:r-far
rm -f "$snap"

: >"$work/wez.log"
out=$(agent-sidebar --go "$(grep "|hbox$" <<<"$keys" | head -1)")
assert_eq "a heading does nothing" "" "$out$(cat "$work/wez.log")"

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

# The keys for the sidebar and the tabs it lists, at the top and off the list (a
# header, not a row: nothing to click, and it stays put while the list
# scrolls), then one blank line, then the first row.
assert_eq "the keys head the sidebar, a blank line under them" \
  "⌘b hide · C-q w switch session

alpha-title" "$(tmux capture-pane -p -t side | head -3 | sed -E 's/^ +//; s/ +$//')"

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

# The fzf process, not the pane: the script restarts fzf in a loop if it ever
# exits, so a live pane proves nothing about the keys below. The same pid
# before and after does.
# Found by its arguments, which name this suite's linked script: the pane's
# pid is tmux's shell, not the script's, and other suites run their own fzf in
# the same container. The sections run one sidebar at a time, each killing
# its session before the next starts; each still gets a refresh of its own,
# as a guard should an fzf outlive its session.
fzf_pid() { # [refresh]
  ps -A -o pid= -o args= | awk -v me="every(${1:-60}):transform($bin/agent-sidebar --tick)" '$2 == "fzf" && index($0, me) { print $1 }'
}

# Mouse only: a click into the sidebar leaves the keyboard there, so no key
# may end fzf. Those fzf ends on by default (enter accepts; esc, ctrl-c,
# ctrl-g, ctrl-q abort; ctrl-d aborts on an empty query) are each sent on
# their own and checked on their own, with a pause after each, since an esc
# with more bytes right behind it reaches fzf as one escape sequence (esc
# then ctrl-c read as ctrl-alt-c). The pauses are not waits for a state:
# nothing is meant to happen, so there is none. The keys that would move the
# cursor are checked below, in a pane short enough for a move to show.
before_pid=$(fzf_pid)
assert_status "fixture: fzf was found" 1 test -z "$before_pid"
: >"$work/wez.log"
for key in Enter Escape C-c C-g C-q C-d; do
  tmux send-keys -t side "$key"
  sleep 0.4
  assert_eq "$key does not end the sidebar: the same fzf is still running" "$before_pid" "$(fzf_pid)"
done
assert_eq "nor does any go anywhere" "" "$(cat "$work/wez.log")"

# No cursor is drawn: no pointer, no gutter, and no background but this tab's
# band (exactly its three rows) and the ssh tags' purple.
side_screen=$(tmux capture-pane -p -e -N -t side)
assert_eq "this tab's band is drawn on its three rows" \
  "alpha-title
🛑 N a-other +1
▶ N a-main" "$(grep -F "$band" <<<"$side_screen" | strip | sed -E 's/^ +//; s/ +$//; s/ *[0-9]+[smhd] / N /')"
other_bg=$(sed -e "s/$(printf '\033')\[48;2;79;88;94m//g" -e "s/$(printf '\033')\[48;2;70;63;72m//g" <<<"$side_screen" |
  grep -c "$(printf '\033')\[48;" || true)
assert_eq "and no other background: no row is drawn as the cursor's" "0" "$other_bg"
assert_not_contains "nor a pointer or gutter line" "$(strip <<<"$side_screen")" "▌"

# A click and a double click cannot be sent through tmux (a mouse report
# written into the pane reached fzf as nothing), so their bindings are read
# off the running fzf: a click goes to the row, and a double click, fzf's
# default accept, is one of the keys bound to nothing. The wheel, which
# cannot be sent either, must be left to fzf: rebinding it was tried twice
# and dropped twice (bin/agent-sidebar.md).
side_args=$(ps -o args= -p "$(fzf_pid)")
dead_bind=$(tr ' ' '\n' <<<"$side_args" | grep -E ':ignore$')
dead_bind=",${dead_bind#--bind=}"
dead_bind="${dead_bind%:ignore},"
assert_contains "a click goes to the clicked row (binding read, click not driven)" \
  "$side_args" "left-click:transform($bin/agent-sidebar --go {1})"
assert_contains "and a double click does nothing (binding read)" "$dead_bind" ",double-click,"
assert_not_contains "the wheel is not rebound (binding read, wheel not driven)" \
  "$(tr -s ' ,=' '\n' <<<"$side_args")" $'\nscroll-up'
tmux kill-session -t side

# --- the start and the tick keep this tab in view ------------------------------

# The cursor is not drawn, but fzf keeps it on screen, so where it sits decides
# what is in view. A pane too short for the list (a line of header room and
# five rows), as tab 7's sidebar: foxtrot is the fifteenth row, below the
# first screen. It must start in view (start:pos puts the cursor on this
# tab's row), and stay in view when a tick's rebuild adds a row above it
# (track-current, by the key that --id-nth picks: tracked by whole lines, the
# ages and the band would change it and lose the row).
# Its refresh (2) is its own (see fzf_pid), short enough for the tick case.
tmux new-session -d -s low -x 60 -y 6 \
  "env PATH='$PATH' TMPDIR='$TMPDIR' WEZTERM_PANE=7 AGENT_SIDEBAR_REFRESH=2 agent-sidebar"
# shellcheck disable=SC2329 # invoked by name through wait_until
low_showing() { grep -qF "$1" <<<"$(tmux capture-pane -p -t low)"; }
assert_status "a sidebar starts with its own tab in view, however far down" \
  0 wait_until 10 low_showing "foxtrot-title"
assert_status "fixture: the first rows are scrolled out of view" 1 low_showing "alpha-title"

# The keys that would move fzf's cursor, and so the view, since fzf keeps the
# cursor on screen: here any move shows, the list being longer than the pane.
# Each must leave the screen as it was.
low_before=$(tmux capture-pane -p -t low)
for key in Down PgDn C-n C-j Tab Up PgUp C-p C-k BTab C-l; do
  tmux send-keys -t low "$key"
  sleep 0.3 # nothing is meant to happen, so there is no state to wait for
  assert_eq "$key does not move the view" "$low_before" "$(tmux capture-pane -p -t low)"
done

# Four rows above (four agents, each in a directory of its own, so not one
# bundle): more than the rows below foxtrot on screen, so a view that stayed
# at its index would lose it.
for n in 1 2 3 4; do
  mkdir -p "$dirs/a-new$n"
  tmux new-window -d -t alpha -n "a-new$n" -c "$dirs/a-new$n" "$IDLE"
  agent "alpha:a-new$n" busy 1
done
# The new agents are off screen above, so the tick that adds them shows
# nowhere here; the rebuilt snapshot is what can be waited for.
# shellcheck disable=SC2329 # invoked by name through wait_until
snapshot_has_new() { grep -qF 'a-new4' "$snap"; }
low_pid=$(fzf_pid 2)
assert_status "fixture: a tick rebuilt the list with the new agents" 0 wait_until 10 snapshot_has_new
# The tick that rebuilt the snapshot is the reload that loads it; the pause
# only lets fzf draw what it has loaded.
sleep 1
assert_status "and rows added above it keep its own tab in view" 0 low_showing "foxtrot-title"
# A restarted fzf would put it back in view through start:pos, passing the
# case above without the tracking; it must be the same fzf.
assert_eq "kept by the same fzf, not a restarted one" "$low_pid" "$(fzf_pid 2)"
for n in 1 2 3 4; do tmux kill-window -t "alpha:a-new$n"; done
tmux kill-session -t low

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
# Its mark on this tab's row differs, so what comes up can be told to be the
# new script: render draws that mark in each sidebar, not in the shared
# snapshot an older build may still hold.
sed 's/"\\033\[1m" d/"\\033[1mNEW " d/' "$repo/bin/agent-sidebar" >"$newer"
assert_contains "fixture: the copy marks this tab differently" "$(cat "$newer")" 'NEW " d'
chmod +x "$newer"
touch -d "@$(($(date +%s) + 120))" "$newer"
ln -sfn "$newer" "$bin/agent-sidebar"
assert_status "after the script changes, the next tick starts a new fzf" 0 wait_until 10 side2_fzf_other_than "$old_pid"
assert_status "which is the new script's" 0 wait_until 10 side2_showing "NEW alpha-title"
assert_status "and draws the list" 0 wait_until 10 side2_showing "beta-title"
assert_eq "in the same pane, not a dead one" "0" "$(tmux display-message -p -t side2 '#{pane_dead}')"
new_pid=$(fzf_pid 1)
sleep 2.5 # more than two ticks of REFRESH=1
assert_eq "and, the script unchanged since, it keeps running" "$new_pid" "$(fzf_pid 1)"

test_summary
