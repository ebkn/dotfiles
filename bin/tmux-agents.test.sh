#!/usr/bin/env bash
# Tests for bin/tmux-agents — the agent listing (--actors, read by the
# sidebar), its correction written back onto the panes (--sync), and prefix + A
# (--answer-first).
#
# The listing is two halves: collect pane options from tmux, then rank and
# render them. The second half is what has logic worth pinning, and every
# mistake in it is quiet — the sidebar still shows a list, just the wrong one:
#
#   * rank order. Sessions blocked on a human must come first; prefix + A
#     answers the first one, so get it wrong and the key opens the wrong agent.
#   * the age sort inside a rank, which is what floats the longest-untouched
#     session to the top.
#   * excluding `_*` sessions, i.e. the popups this repo opens. Without it the
#     answer view lists itself.
#   * the glyphs and their padding. Each emoji glyph is two cells and the narrow
#     ▶ is padded to two, so a reader's columns line up. agent-state.sh has to
#     agree with this, and nothing enforces that but a test on each side.
#
# No seam is added to the script for this. It reads panes from a real tmux
# server, which a throwaway one provides; `claude`, `ssh` and the hook are
# stubbed as programs on PATH or under a fixture $HOME. Nothing is stubbed that
# the script actually owns.
#
# Requires tmux; fails rather than skips without it.
#
# Run: bash bin/tmux-agents.test.sh   (exit 0 = pass)
set -uo pipefail
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/tmux-test-guard.sh" || exit 2

cd "$(dirname "$(readlink -f "$0")")/.." || exit 1

if ! command -v tmux >/dev/null 2>&1; then
  echo "tmux-agents.test: tmux is required" >&2
  exit 1
fi

socket="agents-test-$$"
work=$(mktemp -d)
pty_pids=""

# A server on the DEFAULT socket of a private TMUX_TMPDIR, reached the way a
# client with no $TMUX reaches the real one -- launchd, an ssh exec. $TMUX is
# removed here rather than trusted to be unset: with no -L/-S, tmux prefers the
# socket named in $TMUX over TMUX_TMPDIR, so one inherited value would send a
# fixture's new-session, and its kill-server, to some other server.
bare_tmux() { # $1 private TMUX_TMPDIR, then tmux arguments
  local dir=$1
  shift
  env -u TMUX TMUX_TMPDIR="$dir" tmux "$@"
}

cleanup() {
  # shellcheck disable=SC2086 # deliberate word splitting: pty_pids is a list
  [ -n "$pty_pids" ] && kill $pty_pids 2>/dev/null
  tmux -L "$socket" kill-server 2>/dev/null
  # Any bare_tmux server, should its case die before its own kill-server.
  for d in "$work"/*-tmpdir; do
    [ -d "$d" ] && bare_tmux "$d" kill-server 2>/dev/null
  done
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
fail() {
  printf 'FAIL %s\n' "$1"
  shift
  for l in "$@"; do printf '  %s\n' "$l"; done
  failures=$((failures + 1))
}
pass() { printf 'ok   %s\n' "$1"; }

mkdir -p "$work/stub"

now=$(date +%s)

# Every pane runs `sleep`, never a shell. The shell these dotfiles install
# renames the window from its precmd hook (zsh/directory.zsh -> tmux-pane-titles),
# and this test identifies rows BY window name -- so a real shell renames the
# fixtures out from under the assertions a few hundred milliseconds in, which
# shows up as an intermittent failure that looks like a ranking bug.
IDLE="sleep 300"

# One pane per state. @claude_since is set relative to now so the age column and
# the oldest-first sort within a rank are both exercised.
#   name          state     age
add_pane() {
  local name=$1 state=$2 age=$3 note=${4:-}
  # In a directory of its own, not the server's: the dir field (14) must be the
  # pane's, and every pane sharing the server's would prove nothing.
  mkdir -p "$work/dirs/$name"
  tmux -L "$socket" new-window -t work -n "$name" -c "$work/dirs/$name" "$IDLE"
  local pane
  pane=$(tmux -L "$socket" list-panes -t "work:$name" -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$pane" @claude_state "$state"
  tmux -L "$socket" set-option -p -t "$pane" @claude_since "$((now - age))"
  [ -n "$note" ] && tmux -L "$socket" set-option -p -t "$pane" @claude_note "$note"
}

base_fixtures() {
  tmux -L "$socket" -f /dev/null new-session -d -s work "$IDLE"
  add_pane busy-new busy 10
  add_pane stalled-old stalled 7200
  add_pane asking-new asking 30 "which one?"
  add_pane waiting-old waiting 600 "needs permission"
  add_pane needs-input needs_input 120 "reviewer needs your input"
  # 400000s renders as "111h": hours are never rolled up into days.
  add_pane busy-old busy 400000

  # A pane with no agent at all must not appear.
  tmux -L "$socket" new-window -t work -n plain-pane "$IDLE"

  # A popup session, named the way bin/tmux-popup names them, carrying state.
  # The list must skip it.
  tmux -L "$socket" new-session -d -s _popup_0 "$IDLE"
  local popup_pane
  popup_pane=$(tmux -L "$socket" list-panes -t _popup_0 -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$popup_pane" @claude_state busy
  tmux -L "$socket" set-option -p -t "$popup_pane" @claude_since "$now"
}

# fresh_server [bare] -- a new server for the next phase, holding the base
# fixtures (or, with `bare`, one empty session). Each phase of this file starts
# from one, rather than from whatever the phase before it added, renamed or
# killed: the suite used to run every case on one server kept consistent by
# hand, and two silent false passes came out of state it leaked
# (tmux-agents.md). Waits for the old server to be gone, or the new-session
# could land on the dying one.
fresh_server() {
  tmux -L "$socket" kill-server 2>/dev/null
  for _ in $(seq 1 50); do
    tmux -L "$socket" list-sessions >/dev/null 2>&1 || break
    sleep 0.1
  done
  if [ "${1:-}" = bare ]; then
    tmux -L "$socket" -f /dev/null new-session -d -s bare "$IDLE"
  else
    base_fixtures
  fi
}

fresh_server

# run_actors — the listing as its reader gets it: `tmux-agents --actors`, one
# row per actor, as tab-separated fields (tmux-agents.md, `--actors`). Through
# run-shell, which returns once the script has exited, so the file is complete
# when it is read.
run_actors() {
  rm -f "$work/list"
  tmux -L "$socket" run-shell \
    "cd $PWD && PATH=$work/stub:$PWD/bin:\$PATH tmux-agents --actors >$work/list 2>$work/out"
  [ -s "$work/list" ]
}

# The fields of an --actors row, numbered for awk and cut: 1 key, 2 glyph,
# 3 age, 4 host, 5 session, 6 window id, 7 window name, 8 label, 9 note,
# 10 pane id, 11 state, 12 since, 13 blocked, 14 dir, 15 what.
#
# rows_of <window name> — every row of that window, whole.
rows_of() { awk -F'\t' -v w="$1" '$7 == w' "$work/list"; }
# field_of <window name> <field> [label] — one field of that window's row: the
# row with that label, or with none. awk -F'\t' keeps the glyph's trailing pad,
# which is significant, where default field splitting would eat it.
field_of() {
  awk -F'\t' -v w="$1" -v n="$2" -v l="${3-}" '$7 == w && $8 == l { print $n; exit }' "$work/list"
}

if ! run_actors; then
  fail "--actors produces a list" "output: $(cat "$work/out" 2>/dev/null)"
  printf '\n%d test(s) failed\n' "$failures"
  exit 1
fi
window_order=$(cut -f7 "$work/list")

# --- what is listed ----------------------------------------------------------

check_absent() {
  local desc=$1 needle=$2
  if grep -q "$needle" "$work/list"; then
    fail "$desc" "found: $(grep "$needle" "$work/list")"
  else
    pass "$desc"
  fi
}
check_absent "a pane with no agent is not listed" 'plain-pane'
check_absent "a _popup_ session is not listed" '_popup_'

listed=$(wc -l <"$work/list" | tr -d ' ')
if [ "$listed" -eq 6 ]; then
  pass "lists exactly the six panes that have state"
else
  fail "lists exactly the six panes that have state" "got $listed" "$(cat "$work/list")"
fi

# --- ranking -----------------------------------------------------------------

# Every state blocked on the human -- asking, waiting and needs_input -- shares
# the top rank, and within it the one blocked longest comes first: prefix + A
# answers all three where you are, so none of them is "somewhere you have to
# go" any more. Then busy, oldest first; then everything else.
expected_order='waiting-old
needs-input
asking-new
busy-old
busy-new
stalled-old'
if [ "$window_order" = "$expected_order" ]; then
  pass "blocked first, then busy, oldest first inside each rank"
else
  fail "blocked first, then busy, oldest first inside each rank" \
    "want: $(tr '\n' ' ' <<<"$expected_order")" \
    "got : $(tr '\n' ' ' <<<"$window_order")"
fi

# --- the fields --------------------------------------------------------------

# Compared exactly, trailing space included: the glyph field carries its own
# padding to two cells, so a reader lines its columns up without knowing which
# glyph is narrow. The emoji ones already occupy two cells and carry none; the
# narrow ▶ carries one space. Anything that normalised them here would stop
# testing the thing that keeps the columns aligned.
check_glyph() {
  local desc=$1 window=$2 want=$3 got
  got=$(field_of "$window" 2)
  if [ "$got" = "$want" ]; then pass "$desc"; else fail "$desc" "want [$want] got [$got]"; fi
}
# asking, waiting and needs_input deliberately print the SAME glyph: which kind
# of block it is does not change the answer to the question the indicator is
# asked. All three are asserted anyway — "they happen to agree" and "they are
# meant to agree" are different claims, and only the second survives someone
# changing one of them.
check_glyph "asking is the stop sign" asking-new '🛑'
check_glyph "waiting is the stop sign" waiting-old '🛑'
check_glyph "stalled is the green circle" stalled-old '🟢'
check_glyph "needs_input is the same stop sign" needs-input '🛑'
check_glyph "busy is ▶ padded out to the same two cells" busy-old '▶ '

# Ages are rendered in the largest unit that fits, so the column stays narrow.
check_age() {
  local desc=$1 window=$2 want=$3 got
  got=$(field_of "$window" 3)
  if [ "$got" = "$want" ]; then pass "$desc"; else fail "$desc" "want $want got $got"; fi
}
# The seconds case is a range, not a value. @claude_since is fixed against the
# $now captured at the top of this file, but the script calls date(1) again when
# it renders -- and the wall clock advances by a second or two while the
# fixtures are being built. The minute and hour cases are immune because their
# fixtures sit far from a unit boundary, so a few seconds of drift cannot change
# what they print; a ten-second age changes on every tick.
secs=$(field_of busy-new 3)
case "$secs" in
  1[0-9]s) pass "an age under a minute is shown in seconds ($secs)" ;;
  *) fail "an age under a minute is shown in seconds" "want 1Xs, got $secs" ;;
esac
check_age "an age under an hour is shown in minutes" waiting-old '10m'
check_age "an age over an hour is shown in hours" stalled-old '2h'
check_age "an age of many hours is not abbreviated" busy-old '111h'

# The raw epoch beside the rendered age: the sidebar orders by it, and reading
# "10m" back would lose the order inside a unit.
if [ "$(field_of waiting-old 12)" = "$((now - 600))" ]; then
  pass "since is the raw epoch the age was rendered from"
else
  fail "since is the raw epoch the age was rendered from" \
    "want $((now - 600)) got [$(field_of waiting-old 12)]"
fi

# blocked is BLOCKED_STATES as a field, so the sidebar needs no copy of the list.
# Every state is checked, both ways: a field that said 1 for everything would
# pass on the blocked rows alone.
blocked_by_window=$(awk -F'\t' '{ print $7 "=" $13 }' "$work/list" | sort | tr '\n' ' ')
want_blocked='asking-new=1 busy-new= busy-old= needs-input=1 stalled-old= waiting-old=1 '
if [ "$blocked_by_window" = "$want_blocked" ]; then
  pass "blocked is 1 for exactly the states blocked on you"
else
  fail "blocked is 1 for exactly the states blocked on you" \
    "want: $want_blocked" "got : $blocked_by_window"
fi

# The directory is what the sidebar bundles agents by. Two panes, so a field
# that held the server's directory, or one pane's for every row, fails. -P: tmux
# reports the resolved path, and $work may sit under a symlink.
want_dir_new=$(cd -P "$work/dirs/busy-new" && pwd)
want_dir_old=$(cd -P "$work/dirs/waiting-old" && pwd)
if [ "$(field_of busy-new 14)" = "$want_dir_new" ] && [ "$(field_of waiting-old 14)" = "$want_dir_old" ]; then
  pass "dir is the pane's own working directory"
else
  fail "dir is the pane's own working directory" \
    "want $want_dir_new and $want_dir_old" "got [$(field_of busy-new 14)] and [$(field_of waiting-old 14)]"
fi

# What the session is doing (agent-label) is the last field, and only for the
# session it was said of: a pane whose session has changed since keeps the
# option, and must not show the old session's work. The other fields stay
# where they were, which the dir case above has just checked.
pane_busy_new=$(tmux -L "$socket" list-panes -t work:busy-new -F '#{pane_id}' | head -1)
pane_stalled=$(tmux -L "$socket" list-panes -t work:stalled-old -F '#{pane_id}' | head -1)
for p in "$pane_busy_new" "$pane_stalled"; do
  tmux -L "$socket" set-option -p -t "$p" @agent_what 'fix the thing'
  tmux -L "$socket" set-option -p -t "$p" @agent_label_sid sid-a
done
tmux -L "$socket" set-option -p -t "$pane_busy_new" @claude_session_id sid-a
tmux -L "$socket" set-option -p -t "$pane_stalled" @claude_session_id sid-b
run_actors
if [ "$(field_of busy-new 15)" = 'fix the thing' ] && [ "$(field_of stalled-old 15)" = '' ] &&
  [ "$(field_of busy-new 14)" = "$want_dir_new" ]; then
  pass "what is the last field, for the session it was said of only"
else
  fail "what is the last field, for the session it was said of only" \
    "busy-new: [$(field_of busy-new 15)] stalled-old: [$(field_of stalled-old 15)]"
fi
for p in "$pane_busy_new" "$pane_stalled"; do
  tmux -L "$socket" set-option -p -u -t "$p" @agent_what
  tmux -L "$socket" set-option -p -u -t "$p" @agent_label_sid
  tmux -L "$socket" set-option -p -u -t "$p" @claude_session_id
done
run_actors

# The note is what tells you why a session is blocked.
if [ "$(field_of waiting-old 9)" = 'needs permission' ] && [ "$(field_of asking-new 9)" = 'which one?' ]; then
  pass "the pending note is carried into the row"
else
  fail "the pending note is carried into the row" "$(cat "$work/list")"
fi

# A local pane has no host, which is what tells it from a remote row.
if [ "$(cut -f4 "$work/list" | sort -u)" = "" ]; then
  pass "local panes carry no host"
else
  fail "local panes carry no host" "$(cut -f4 "$work/list" | sort -u)"
fi

# The key is what prefix + A is driven from, and the state rides along in it.
# It answers only a session that is blocked on the human, and deriving that from
# the glyph after the fact would mean reading the rendering back -- so if the
# state stops reaching the key, prefix + A silently stops working on exactly the
# rows it exists for.
check_key_state() {
  local desc=$1 window=$2 want=$3 got
  got=$(field_of "$window" 1)
  case "$got" in
    *"|$want") pass "$desc" ;;
    *) fail "$desc" "want a key ending in |$want, got: $got" ;;
  esac
}
check_key_state "the key carries the state, for the answer gate" asking-new asking
check_key_state "the key carries the state for a waiting row" waiting-old waiting
check_key_state "the key carries the state for a busy row" busy-new busy

# --- one row per actor ---------------------------------------------------------

# A pane running subagents holds several states at once, and agent-state.sh
# publishes them as @claude_agents alongside the aggregate. Expanding that into
# a row each is what makes the list worth having in a world with subagents:
# with only the aggregate, three agents where one is blocked look exactly like
# three agents where none is, and the tab glyph already told you that much.
RS=$'\036'
US=$'\037'

tmux -L "$socket" new-window -t work -n multi-win "$IDLE"
multi_pane=$(tmux -L "$socket" list-panes -t work:multi-win -F '#{pane_id}' | head -1)
# The aggregate, as the hook would publish it: the blocked subagent wins.
tmux -L "$socket" set-option -p -t "$multi_pane" @claude_state waiting
tmux -L "$socket" set-option -p -t "$multi_pane" @claude_since "$((now - 300))"
multi_listing="busy${US}$((now - 5))${US}${US}${RS}"
multi_listing+="waiting${US}$((now - 300))${US}Explore${US}needs permission${RS}"
multi_listing+="busy${US}$((now - 20))${US}Plan${US}${RS}"
# A record with no state is not an actor, and must be skipped rather than
# rendered as a plausible grey circle with no age. Only the hook writes this
# option, so the way one arrives is truncation or a stray writer -- but the row
# it produces looks exactly like a real agent, which is why it is pinned.
multi_listing+="${US}$((now - 10))${US}${US}${RS}"
tmux -L "$socket" set-option -p -t "$multi_pane" @claude_agents "$multi_listing"

if run_actors; then
  rows=$(rows_of multi-win | grep -c . || true)
  if [ "$rows" -eq 3 ]; then
    pass "a pane with three actors contributes three rows, and the state-less record none"
  else
    fail "a pane with three actors contributes three rows, and the state-less record none" \
      "got $rows" "$(rows_of multi-win)"
  fi

  # The aggregate must not be emitted on top of the listing: it is derived from
  # exactly those records, so a fourth row would be one of them counted twice.
  agg=$(rows_of multi-win | grep -c 'needs permission' || true)
  if [ "$agg" -eq 1 ]; then
    pass "the aggregate is not listed again beside the actors it summarises"
  else
    fail "the aggregate is not listed again beside the actors it summarises" "got $agg rows"
  fi

  # The key carries the *actor's* state, not the pane's aggregate: a busy
  # subagent's row must not inherit the right to answer a dialog belonging to a
  # different actor in the same pane.
  blocked_key=$(field_of multi-win 1 Explore)
  case "$blocked_key" in
    *'|waiting') pass "an actor row's key carries that actor's state" ;;
    *) fail "an actor row's key carries that actor's state" "key: ${blocked_key:-<missing>}" ;;
  esac
  running_key=$(field_of multi-win 1 Plan)
  case "$running_key" in
    *'|busy') pass "a running actor's row is not keyed as blocked" ;;
    *) fail "a running actor's row is not keyed as blocked" "key: ${running_key:-<missing>}" ;;
  esac

  if [ "$(field_of multi-win 2 Explore)" = '🛑' ]; then
    pass "the blocked subagent keeps its own glyph, not the pane's"
  else
    fail "the blocked subagent keeps its own glyph, not the pane's" "row: $(rows_of multi-win)"
  fi
  # field_of matched the label, so the note is the one thing left to check.
  if [ "$(field_of multi-win 9 Explore)" = 'needs permission' ]; then
    pass "the row names which subagent it is and carries its note"
  else
    fail "the row names which subagent it is and carries its note" "row: $(rows_of multi-win)"
  fi

  # Ranking is per actor too: the blocked subagent sorts above every busy row,
  # including the two from its own pane. prefix + A answers the first blocked
  # row, so a subagent ranked by its pane's aggregate would be skipped.
  first=$(head -1 "$work/list" | cut -f7)
  if [ "$first" = "waiting-old" ]; then
    pass "actor rows join the same ranking as pane rows"
  else
    fail "actor rows join the same ranking as pane rows" "first row is $first"
  fi
  explore_pos=$(awk -F'\t' '$8 == "Explore" { print NR; exit }' "$work/list")
  busy_pos=$(awk -F'\t' '$7 == "busy-old" { print NR; exit }' "$work/list")
  if [ "${explore_pos:-999}" -lt "${busy_pos:-0}" ]; then
    pass "a blocked subagent outranks a busy pane"
  else
    fail "a blocked subagent outranks a busy pane" "Explore at $explore_pos, busy-old at $busy_pos"
  fi

  # since and blocked are the ACTOR's, not the pane's: the sidebar orders
  # subagent rows by them. The pane's aggregate is waiting since now-300, so a
  # field taken from the pane would read 300 and 1 on the busy Plan row.
  if [ "$(field_of multi-win 12 Plan)" = "$((now - 20))" ] &&
    [ "$(field_of multi-win 13 Plan)" = "" ] &&
    [ "$(field_of multi-win 12 Explore)" = "$((now - 300))" ] &&
    [ "$(field_of multi-win 13 Explore)" = 1 ]; then
    pass "an actor row's since and blocked are that actor's, not the pane's"
  else
    fail "an actor row's since and blocked are that actor's, not the pane's" "rows: $(rows_of multi-win)"
  fi
else
  fail "the per-actor path produces a list" "output: $(cat "$work/out" 2>/dev/null)"
fi

# A state the hooks publish that this script has never heard of is still
# listed, with the last-rank glyph. Dropping it would let an older copy of this
# script hide an agent a newer hook has learned to describe -- and a hidden
# blocked session is the one failure this list exists to prevent.
tmux -L "$socket" new-window -t work -n new-state "$IDLE"
tmux -L "$socket" set-option -p -t "$(tmux -L "$socket" list-panes -t work:new-state -F '#{pane_id}' | head -1)" \
  @claude_state teleporting
# --actors pays for no `claude agents --json`: the sidebar runs it every tick,
# forever. A stub that logs each call stands where the CLI would be found, and
# the pane is bound to a session, so a correction would have a reason to ask.
tmux -L "$socket" set-option -p -t "$(tmux -L "$socket" list-panes -t work:new-state -F '#{pane_id}' | head -1)" \
  @claude_session_id sid-new
cat >"$work/stub/claude" <<STUB
#!/bin/sh
echo called >>"$work/claude-actors.log"
echo '[]'
STUB
chmod +x "$work/stub/claude"
rm -f "$work/claude-actors.log"
if run_actors && [ "$(field_of new-state 2)" = '🟢' ]; then
  pass "a state this script does not know is still listed"
else
  fail "a state this script does not know is still listed" "row: $(rows_of new-state)"
fi
if [ -s "$work/claude-actors.log" ]; then
  fail "--actors never runs the CLI" "$(wc -l <"$work/claude-actors.log" | tr -d ' ') call(s)"
else
  pass "--actors never runs the CLI"
fi
rm -f "$work/stub/claude"
tmux -L "$socket" kill-window -t work:new-state

# --- a listing that arrived escaped, as an older tmux hands it over ------------
#
# The separators are ASCII RS/US, and an older tmux does not store them: measured
# on 3.4, `set-option` rewrites each one as the four literal characters \036 /
# \037, and they come back that way out of `show-options` as well as out of a
# format -- so it is the option store, not the format expansion. 3.7c, the pinned
# version, round-trips them untouched.
#
# That matters over ssh, where the REMOTE tmux expands the format, so the version
# under the rows is not the version this suite runs. The listing then arrives as
# one record where it plainly held several, the list shows one garbled row, and
# the blocked subagent inside it is invisible -- the one failure this list exists
# to prevent. The aggregate options carry no control characters and were never
# affected, which is exactly why nothing noticed.
#
# Written here as the literal escaped text rather than by installing an old tmux:
# what the consumer has to cope with is the bytes that arrive, and those are
# measured above. The real 3.4 is checked by hand, not from CI, which has one
# pinned version by design.
tmux -L "$socket" new-window -t work -n esc-win "$IDLE"
esc_pane=$(tmux -L "$socket" list-panes -t work:esc-win -F '#{pane_id}' | head -1)
tmux -L "$socket" set-option -p -t "$esc_pane" @claude_state waiting
tmux -L "$socket" set-option -p -t "$esc_pane" @claude_since "$((now - 300))"
esc_listing='busy\037'"$((now - 20))"'\037Plan\037\036'
esc_listing+='waiting\037'"$((now - 300))"'\037Explore\037needs permission\036'
tmux -L "$socket" set-option -p -t "$esc_pane" @claude_agents "$esc_listing"

if run_actors; then
  rows=$(rows_of esc-win | grep -c . || true)
  if [ "$rows" -eq 2 ]; then
    pass "an escaped listing still contributes one row per actor"
  else
    fail "an escaped listing still contributes one row per actor" \
      "got $rows" "$(rows_of esc-win)"
  fi

  # Not just the count: the fields inside a record are separated by US, which is
  # escaped the same way. A row that split on RS but not US would still be one
  # row per actor, with the whole record as its state and no label or note.
  if [ "$(field_of esc-win 2 Explore)" = '🛑' ] &&
    [ "$(field_of esc-win 9 Explore)" = 'needs permission' ]; then
    pass "and its fields are separated, not shown as one blob"
  else
    fail "and its fields are separated, not shown as one blob" "rows: $(rows_of esc-win)"
  fi

  # The escaped text must not survive into any field. A row reading `\037` is a
  # visible artefact even when the split happened to work.
  case $(rows_of esc-win) in
    *'\03'*) fail "no escape sequence is left in the row" "$(rows_of esc-win)" ;;
    *) pass "no escape sequence is left in the row" ;;
  esac
else
  fail "the escaped-listing path produces a list" "output: $(cat "$work/out" 2>/dev/null)"
fi

# A row the CURRENT tmux wrote, whose note happens to contain that escape as
# literal text. Normalising it would turn the note's own characters into a record
# separator and split the record in half -- the exact confusion the raw bytes were
# chosen to avoid, arriving from the other direction. A listing written by a tmux
# that stores the bytes always carries at least one real RS, because every record
# ends with one, so that is what tells the two apart. Per row and not per run:
# a local pane on the pinned tmux and a remote one on an older tmux appear in the
# same listing, and each needs the opposite treatment.
tmux -L "$socket" new-window -t work -n lit-win "$IDLE"
lit_pane=$(tmux -L "$socket" list-panes -t work:lit-win -F '#{pane_id}' | head -1)
tmux -L "$socket" set-option -p -t "$lit_pane" @claude_state waiting
tmux -L "$socket" set-option -p -t "$lit_pane" @claude_since "$((now - 60))"
tmux -L "$socket" set-option -p -t "$lit_pane" @claude_agents \
  "waiting${US}$((now - 60))${US}Explore${US}what is \\036 for${RS}busy${US}$((now - 5))${US}${US}${RS}"

if run_actors; then
  lit_rows=$(rows_of lit-win | grep -c . || true)
  if [ "$lit_rows" -eq 2 ]; then
    pass "a listing with real separators is left alone though its note holds the escape"
  else
    fail "a listing with real separators is left alone though its note holds the escape" \
      "got $lit_rows" "$(rows_of lit-win)"
  fi
  lit_note=$(field_of lit-win 9 Explore)
  if [ "$lit_note" = 'what is \036 for' ]; then
    pass "and the note keeps the escape as the text it is"
  else
    fail "and the note keeps the escape as the text it is" "note: ${lit_note:-<missing>}"
  fi
else
  fail "the literal-escape-in-note path produces a list" "output: $(cat "$work/out" 2>/dev/null)"
fi

# --- corrected against the session's own view ---------------------------------

fresh_server

# The pane options are transitions reported by hooks, and three transitions have
# no hook at all: a permission prompt being answered, a dialog being dismissed,
# and a turn being interrupted. So the options go stale in exactly the cases
# this list exists to show, and correct_rows merges in what `claude agents
# --json` says. --sync writes that correction back onto the panes, which is
# where these fixtures are checked, below; prefix + A picks from it, further
# down.

# A stub `claude`, because the real one would answer about the sessions this
# developer has open, which are not the fixtures.
stub_claude() { # $1 json array, or "fail" for a CLI that cannot answer
  if [ "$1" = fail ]; then
    printf '#!/bin/sh\nexit 1\n' >"$work/stub/claude"
  else
    {
      printf '#!/bin/sh\n'
      printf "cat <<'JSON'\n%s\nJSON\n" "$1"
    } >"$work/stub/claude"
  fi
  chmod +x "$work/stub/claude"
}

add_bound_pane() { # $1 window name, $2 state, $3 note, $4 session id
  local pane
  tmux -L "$socket" new-window -t work -n "$1" "$IDLE"
  pane=$(tmux -L "$socket" list-panes -t "work:$1" -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$pane" @claude_state "$2"
  tmux -L "$socket" set-option -p -t "$pane" @claude_since "$now"
  [ -n "$3" ] && tmux -L "$socket" set-option -p -t "$pane" @claude_note "$3"
  [ -n "$4" ] && tmux -L "$socket" set-option -p -t "$pane" @claude_session_id "$4"
}

# corr-stale also carries a per-actor listing, because that is the path that
# would otherwise put the stale rows straight back: the listing is derived from
# the same records the CLI has just contradicted.
add_bound_pane corr-stale waiting "needs permission" sid-stale
stale_pane=$(tmux -L "$socket" list-panes -t work:corr-stale -F '#{pane_id}' | head -1)
tmux -L "$socket" set-option -p -t "$stale_pane" @claude_agents \
  "waiting${US}${now}${US}Explore${US}needs permission${RS}busy${US}${now}${US}${US}${RS}"
add_bound_pane corr-late busy "" sid-late
# needs_input is the third blocked state, and it reaches red by a different
# route (a worker agent, not a dialog here). A correction that only knew about
# asking and waiting would leave exactly this one stuck.
add_bound_pane corr-needs needs_input "a worker needs you" sid-needs
# asking is the first blocked state, and without a fixture of its own a rule
# that hard-coded `waiting|needs_input` instead of reading BLOCKED_STATES would
# leave it stuck red -- the drift between copies that list exists to prevent.
add_bound_pane corr-asking asking "which approach?" sid-asking
add_bound_pane corr-unknown waiting "needs permission" sid-unknown
# `shell` is NOT the example of an unknown status any more, because it is not one:
# the CLI's own bundle derives it as `status === "idle" && <in a shell> ? "shell"
# : status`, so it is a flavour of idle and belongs in the recognised set. A value
# that is genuinely outside the vocabulary is needed to keep pinning the rule, and
# it has to stay outside it -- so something no CLI would emit.
add_bound_pane corr-shell waiting "needs permission" sid-shell
add_bound_pane corr-nobind waiting "needs permission" ""
# A binding whose session the CLI does not list: the session ended while the
# pane stayed open. Absence is not evidence that it is unblocked.
add_bound_pane corr-gone waiting "needs permission" sid-gone
# Running versus idle, neither one blocked. Hooks miss both directions: an
# interrupted subagent fires no SubagentStop, so its `busy` record holds the pane
# at ▶ after the session has gone idle; and a turn can start without
# UserPromptSubmit (woken by a background task), leaving 🟢 on a running session.
#
# Each carries the listing the hook really publishes, because render_list builds
# rows from the listing whenever there is one: corr-idle is the reported pane
# (main stalled, an interrupted subagent busy), so the correction must drop the
# listing here too, or its ▶ row is drawn regardless of the corrected aggregate.
add_bound_pane corr-idle busy "" sid-idle
tmux -L "$socket" set-option -p -t "$(tmux -L "$socket" list-panes -t work:corr-idle -F '#{pane_id}' | head -1)" \
  @claude_agents "stalled${US}${now}${US}${US}${RS}busy${US}${now}${US}general-purpose${US}${RS}"
add_bound_pane corr-running stalled "" sid-running
tmux -L "$socket" set-option -p -t "$(tmux -L "$socket" list-panes -t work:corr-running -F '#{pane_id}' | head -1)" \
  @claude_agents "stalled${US}${now}${US}${US}${RS}"
# `shell` is idle, so a busy pane under it goes green, not left as running.
add_bound_pane corr-shellbusy busy "" sid-shellbusy
# What the running/idle rule must NOT reach, with the CLI saying busy so that
# reaching it would show. A blank pane is routine on a running session -- `start`
# clears the pane after every auto-compaction, mid-turn -- and must not light up.
# A state the hooks publish that this script does not know is not its to guess.
add_bound_pane corr-blankbusy "" "" sid-blankbusy
add_bound_pane corr-newbusy compacting "" sid-newbusy

# --- the same correction, written back onto the panes -------------------------

# The WezTerm tab glyph and the sidebar are read from the pane options --
# @claude_glyph by set-titles-string -- so they stay wrong until something writes
# the option. --sync is that something, run from launchd, and it applies the
# SAME rule -- which is why it is a mode of this script rather than a second one
# that would drift from it.
#
# It writes through the hook's `correct` mode rather than setting the options
# itself, so what is asserted here is the end state of that whole path.

socket_path=$(tmux -L "$socket" display-message -p '#{socket_path}')
pane_of() { tmux -L "$socket" list-panes -t "work:$1" -F '#{pane_id}' | head -1; }
opt_of() { tmux -L "$socket" show-options -p -t "$(pane_of "$1")" -qv "$2"; }

# A bound pane the hooks have published nothing for. The CLI calls it idle, and
# nothing may appear on it: every idle Claude session on the machine lighting up
# is the failure mode a poller invites, and "agree = leave alone" is what
# prevents it.
add_bound_pane corr-blank "" "" sid-blank

# --sync calls the hook at $HOME/.claude/hooks/agent-state.sh, so the fixture is
# a $HOME rather than a variable pointing the script somewhere else: the script
# keeps no seam that exists only for this test, which is the same rule that kept
# claude and ssh stubbed as programs on PATH.
mkdir -p "$work/home/.claude/hooks"
ln -sf "$PWD/root/.claude/hooks/agent-state.sh" "$work/home/.claude/hooks/agent-state.sh"

# $1, when given, replaces the hook with that program -- used by the cost cases,
# which count invocations rather than looking at what they did.
run_sync() {
  rm -f "$work/sync.err"
  if [ -n "${1:-}" ]; then
    ln -sf "$1" "$work/home/.claude/hooks/agent-state.sh"
  else
    ln -sf "$PWD/root/.claude/hooks/agent-state.sh" "$work/home/.claude/hooks/agent-state.sh"
  fi
  HOME="$work/home" \
    XDG_STATE_HOME="$work/state" \
    TMUX="$socket_path,0,0" \
    PATH="$work/stub:$PWD/bin:$PATH" \
    tmux-agents --sync 2>"$work/sync.err"
}

# When the two sides AGREE that a session is blocked, the hook's data is kept
# whole: its note names the tool, and its per-actor listing names which
# subagent is blocked -- the CLI knows neither. A correction that rewrote every
# bound row would replace both with the CLI's vaguer waitingFor.
add_bound_pane sync-agree waiting "Bash: rm -rf build" sid-agree
tmux -L "$socket" set-option -p -t "$(pane_of sync-agree)" @claude_agents \
  "waiting${US}${now}${US}Explore${US}Bash: rm -rf build${RS}busy${US}${now}${US}${US}${RS}"

stub_claude '[{"sessionId":"sid-stale","status":"busy"},
              {"sessionId":"sid-needs","status":"busy"},
              {"sessionId":"sid-asking","status":"busy"},
              {"sessionId":"sid-agree","status":"waiting","waitingFor":"permission prompt"},
              {"sessionId":"sid-blank","status":"idle"},
              {"sessionId":"sid-late","status":"waiting","waitingFor":"permission prompt"},
              {"sessionId":"sid-unknown","status":"teleporting"},
              {"sessionId":"sid-shell","status":"shell"},
              {"sessionId":"sid-idle","status":"idle"},
              {"sessionId":"sid-running","status":"busy"},
              {"sessionId":"sid-shellbusy","status":"shell"},
              {"sessionId":"sid-blankbusy","status":"busy"},
              {"sessionId":"sid-newbusy","status":"busy"}]'

if ! run_sync; then
  fail "--sync runs" "stderr: $(cat "$work/sync.err" 2>/dev/null)"
else
  # The reported symptom, on the surface the user actually looks at.
  if [ "$(opt_of corr-stale @claude_state)" = busy ] &&
    [ "$(opt_of corr-stale @claude_glyph)" = '▶ ' ]; then
    pass "a stale 🛑 is cleared off the pane itself"
  else
    fail "a stale 🛑 is cleared off the pane itself" \
      "state: [$(opt_of corr-stale @claude_state)] glyph: [$(opt_of corr-stale @claude_glyph)]"
  fi

  if [ "$(opt_of corr-needs @claude_state)" = busy ]; then
    pass "a stale needs_input is cleared too"
  else
    fail "a stale needs_input is cleared too" "state: [$(opt_of corr-needs @claude_state)]"
  fi
  # asking is the first blocked state: a rule that hard-coded the other two
  # instead of reading BLOCKED_STATES would leave exactly this one stuck red.
  if [ "$(opt_of corr-asking @claude_state)" = busy ]; then
    pass "a stale asking is cleared too"
  else
    fail "a stale asking is cleared too" "state: [$(opt_of corr-asking @claude_state)]"
  fi

  if [ "$(opt_of sync-agree @claude_state)" = waiting ] &&
    [ "$(opt_of sync-agree @claude_note)" = "Bash: rm -rf build" ]; then
    pass "agreement keeps the hook's note, not the CLI's waitingFor"
  else
    fail "agreement keeps the hook's note, not the CLI's waitingFor" \
      "state: [$(opt_of sync-agree @claude_state)] note: [$(opt_of sync-agree @claude_note)]"
  fi
  case "$(opt_of sync-agree @claude_agents)" in
    *Explore*) pass "and its per-actor listing" ;;
    *) fail "and its per-actor listing" "listing: [$(opt_of sync-agree @claude_agents)]" ;;
  esac

  if [ "$(opt_of corr-late @claude_state)" = waiting ] &&
    [ "$(opt_of corr-late @claude_note)" = "permission prompt" ]; then
    pass "a dialog the hooks have not reported yet reaches the pane"
  else
    fail "a dialog the hooks have not reported yet reaches the pane" \
      "state: [$(opt_of corr-late @claude_state)] note: [$(opt_of corr-late @claude_note)]"
  fi

  # On the pane itself: `shell` is where the poller is the only
  # thing that could ever clear the glyph, since no hook reports the transition
  # into it either.
  if [ "$(opt_of corr-shell @claude_state)" = stalled ]; then
    pass "a shell session's stale red is cleared off the pane too"
  else
    fail "a shell session's stale red is cleared off the pane too" \
      "state: [$(opt_of corr-shell @claude_state)]"
  fi

  # The reported symptom of the busy/idle half: a tab stuck at ▶ on an idle
  # session, for as long as the tab stayed open.
  if [ "$(opt_of corr-idle @claude_state)" = stalled ] &&
    [ "$(opt_of corr-idle @claude_glyph)" = '🟢' ]; then
    pass "a stale ▶ is cleared off the pane itself"
  else
    fail "a stale ▶ is cleared off the pane itself" \
      "state: [$(opt_of corr-idle @claude_state)] glyph: [$(opt_of corr-idle @claude_glyph)]"
  fi
  if [ "$(opt_of corr-running @claude_state)" = busy ]; then
    pass "a running session's stale 🟢 is replaced on the pane"
  else
    fail "a running session's stale 🟢 is replaced on the pane" \
      "state: [$(opt_of corr-running @claude_state)]"
  fi
  if [ "$(opt_of corr-shellbusy @claude_state)" = stalled ]; then
    pass "a busy pane whose session is at a shell is set to stalled"
  else
    fail "a busy pane whose session is at a shell is set to stalled" \
      "state: [$(opt_of corr-shellbusy @claude_state)]"
  fi
  if [ -z "$(opt_of corr-blankbusy @claude_state)" ]; then
    pass "a blank pane on a running session stays blank"
  else
    fail "a blank pane on a running session stays blank" \
      "state: [$(opt_of corr-blankbusy @claude_state)]"
  fi
  if [ "$(opt_of corr-newbusy @claude_state)" = compacting ]; then
    pass "a hook state this script does not know is left on the pane"
  else
    fail "a hook state this script does not know is left on the pane" \
      "state: [$(opt_of corr-newbusy @claude_state)]"
  fi

  if [ -z "$(opt_of corr-blank @claude_state)" ]; then
    pass "an idle session with nothing published stays blank"
  else
    fail "an idle session with nothing published stays blank" \
      "state: [$(opt_of corr-blank @claude_state)]"
  fi

  for w in corr-unknown corr-nobind corr-gone; do
    if [ "$(opt_of "$w" @claude_state)" = waiting ]; then
      pass "$w is left as the hooks published it"
    else
      fail "$w is left as the hooks published it" "state: [$(opt_of "$w" @claude_state)]"
    fi
  done
fi

# The binding is the join key, and it has to outlive every correction: losing it
# would make the pane permanently uncorrectable, which no glyph would show.
if [ "$(opt_of corr-stale @claude_session_id)" = sid-stale ]; then
  pass "a correction leaves @claude_session_id bound"
else
  fail "a correction leaves @claude_session_id bound" \
    "binding: [$(opt_of corr-stale @claude_session_id)]"
fi

# The per-actor listing has to be corrected on the pane too, not just the
# aggregate. The option left on the pane is what the NEXT reader sees -- the
# sidebar on its next tick, `prefix + A` counting reds off the tab titles. A pane whose @claude_state says busy while @claude_agents still holds a
# waiting record is a pane that goes red again the moment anything expands the
# listing, and nothing here noticed that until this case.
#
# Asserted in both directions, because "no longer says waiting" is also what an
# empty option says, and clearing the listing would be a different bug wearing
# the same result.
#
# What this case CAN see is the end state of the option: the correction is
# republished, and the waiting record is not in it. It cannot see the hook's
# unblock_actors at work. The fixture wrote @claude_agents with set-option, so
# the hook's own record store never held the waiting Explore record, and the
# republish comes out clean whether or not that function ran. Turning a stale
# record in the STORE into busy is pinned by agent-state.test.sh, which drives
# the hook through its events.
stale_listing=$(opt_of corr-stale @claude_agents)
case $stale_listing in
  *waiting*)
    fail "a corrected pane's republished listing holds no blocked record" \
      "listing: [$stale_listing]"
    ;;
  *busy*) pass "a corrected pane's republished listing holds no blocked record" ;;
  *)
    fail "a corrected pane's republished listing holds no blocked record" \
      "the listing was cleared rather than rebuilt: [$stale_listing]"
    ;;
esac

# Idempotent: the second pass agrees with the CLI everywhere, so it must find
# nothing to do. A poller that rewrites the same options every tick would also
# call `refresh-client -S` every tick, forever.
before=$(tmux -L "$socket" list-panes -a -F '#{pane_id} #{@claude_state} #{@claude_since}')
run_sync
if [ "$before" = "$(tmux -L "$socket" list-panes -a -F '#{pane_id} #{@claude_state} #{@claude_since}')" ]; then
  pass "a second pass changes nothing"
else
  fail "a second pass changes nothing" "the options moved on a no-op pass"
fi

# Cost, not output. A pane the CLI agrees with must not be written to at all,
# and no assertion above can tell the difference: re-applying a state a pane
# already holds is a no-op by the time it reaches the options, because the hook
# short-circuits on its own last-published record. What it is NOT free of is the
# process -- one per pane, every tick, forever -- and dropping the comparison
# that produces `changes` is therefore invisible except here.
cat >"$work/stub/hook" <<STUB
#!/bin/sh
printf '%s %s\n' "\$TMUX_PANE" "\$2" >>"$work/hook.log"
STUB
chmod +x "$work/stub/hook"
rm -f "$work/hook.log"
touch "$work/hook.log"
run_sync "$work/stub/hook"
called=$(grep -c . "$work/hook.log")
# Nothing is wrong any more -- the panes were corrected above -- so the CLI now
# agrees with every one of them.
if [ "$called" -eq 0 ]; then
  pass "a tick with nothing to correct spawns no hook at all"
else
  fail "a tick with nothing to correct spawns no hook at all" \
    "$called calls: $(tr '\n' ' ' <"$work/hook.log")"
fi

# ...and the panes that DO disagree are the only ones it reaches. Rewinding one
# pane to a stale 🛑 is enough to show both halves at once.
tmux -L "$socket" set-option -p -t "$(pane_of corr-stale)" @claude_state waiting
rm -f "$work/hook.log"
touch "$work/hook.log"
run_sync "$work/stub/hook"
if [ "$(cat "$work/hook.log")" = "$(pane_of corr-stale) busy" ]; then
  pass "only the pane that disagrees is written to"
else
  fail "only the pane that disagrees is written to" \
    "log: [$(tr '\n' ' ' <"$work/hook.log" 2>/dev/null)]"
fi
rm -f "$work/stub/hook"
run_sync

# launchd starts the job with no LANG, LC_ALL or LC_CTYPE and no $TMUX, and a
# tmux client with neither prints every control character in a -F format as `_`
# -- the TAB separators included. The whole listing then parses as one field per
# row, no pane appears bound to a session, and the tick returns early having
# corrected nothing: green list, red tab, exit 0, empty log.
#
# BOTH have to be missing, which is why every case above is blind to it: a
# client that finds $TMUX set assumes UTF-8 whatever the locale says, and
# run_sync sets $TMUX to reach this suite's server. So this case runs against a
# bare_tmux server, which a client with no $TMUX finds on its own -- exactly how
# the launchd job finds the real one.
#
# Everything else it needs is its own too -- $HOME with the real hook, state
# dir, CLI stub -- so it holds wherever it sits in this file: the shared ones
# are rewired by the cases around it.
lt_dir="$work/launchd-tmpdir"
mkdir -p "$lt_dir" "$work/lt-home/.claude/hooks" "$work/lt-stub"
ln -sf "$PWD/root/.claude/hooks/agent-state.sh" "$work/lt-home/.claude/hooks/agent-state.sh"
printf '#!/bin/sh\necho %s\n' "'[{\"sessionId\":\"sid-launchd\",\"status\":\"busy\"}]'" \
  >"$work/lt-stub/claude"
chmod +x "$work/lt-stub/claude"
bare_tmux "$lt_dir" -f /dev/null new-session -d -s launchd "$IDLE"
lt_sock=$(bare_tmux "$lt_dir" display-message -p '#{socket_path}')
lt_pane=$(bare_tmux "$lt_dir" list-panes -t launchd -F '#{pane_id}' | head -1)
bare_tmux "$lt_dir" set-option -p -t "$lt_pane" @claude_session_id sid-launchd
lt_opt() { bare_tmux "$lt_dir" show-options -p -t "$lt_pane" -qv "$1"; }
# Published through the hook, not with set-option: an option written behind the
# hook's back leaves its records matching `.published`, so the correction would
# derive nothing new and skip the very write asserted here.
HOME="$work/lt-home" XDG_STATE_HOME="$work/lt-state" \
  TMUX="$lt_sock,0,0" TMUX_PANE="$lt_pane" \
  "$PWD/root/.claude/hooks/agent-state.sh" correct waiting "permission prompt"
# Without this the case passes vacuously whenever the setup fails to publish,
# since "busy afterwards" is also what an untouched pane says.
if [ "$(lt_opt @claude_state)" != waiting ]; then
  fail "a stale 🛑 is cleared with no locale and no \$TMUX, as under launchd" \
    "setup did not publish waiting: [$(lt_opt @claude_state)]"
elif ! env -u TMUX -u LANG -u LC_ALL -u LC_CTYPE \
  TMUX_TMPDIR="$lt_dir" \
  HOME="$work/lt-home" \
  XDG_STATE_HOME="$work/lt-state" \
  PATH="$work/lt-stub:$PWD/bin:$PATH" \
  tmux-agents --sync 2>"$work/sync.err"; then
  fail "--sync runs with no locale and no \$TMUX" "stderr: $(cat "$work/sync.err" 2>/dev/null)"
# The glyph as well as the state: @claude_glyph is what set-titles-string puts
# on the tab, which is where the symptom was seen.
elif [ "$(lt_opt @claude_state)" = busy ] && [ "$(lt_opt @claude_glyph)" = '▶ ' ]; then
  pass "a stale 🛑 is cleared with no locale and no \$TMUX, as under launchd"
else
  fail "a stale 🛑 is cleared with no locale and no \$TMUX, as under launchd" \
    "state: [$(lt_opt @claude_state)] glyph: [$(lt_opt @claude_glyph)]"
fi
bare_tmux "$lt_dir" kill-server 2>/dev/null

# A background timer may not open an ssh connection, and `collect_rows local` is
# the only thing stopping it. Without this the guarantee is untested: the remote
# fixtures live further down the file, so at this point there is no @ssh_my_machine
# pane for a missing `local` to fan out to, and dropping the argument would pass
# every other case here.
tmux -L "$socket" new-window -t work -n sync-ssh "$IDLE"
sync_ssh_pane=$(pane_of sync-ssh)
tmux -L "$socket" set-option -p -t "$sync_ssh_pane" @ssh_my_machine 1
tmux -L "$socket" set-option -p -t "$sync_ssh_pane" @ssh_host somehost
cat >"$work/stub/ssh" <<STUB
#!/bin/sh
echo "\$@" >>"$work/ssh.log"
STUB
chmod +x "$work/stub/ssh"
rm -f "$work/ssh.log"
run_sync
if [ ! -s "$work/ssh.log" ]; then
  pass "a sync pass never opens an ssh connection"
else
  fail "a sync pass never opens an ssh connection" "$(cat "$work/ssh.log")"
fi
rm -f "$work/stub/ssh"
tmux -L "$socket" kill-window -t work:sync-ssh 2>/dev/null

# A CLI that cannot answer must leave every pane exactly as it is, for the same
# reason the listing degrades to the hook state: an indicator that vanishes when a
# CLI is renamed is worse than one that is late.
stub_claude fail
before=$(tmux -L "$socket" list-panes -a -F '#{pane_id} #{@claude_state}')
if ! run_sync; then
  fail "--sync survives a CLI that fails" "stderr: $(cat "$work/sync.err" 2>/dev/null)"
elif [ "$before" = "$(tmux -L "$socket" list-panes -a -F '#{pane_id} #{@claude_state}')" ]; then
  pass "a failing CLI leaves every pane untouched"
else
  fail "a failing CLI leaves every pane untouched" "the options moved"
fi

# The quieter break: a CLI that exits 0 with something that is not JSON -- a
# changed output format, a warning on stdout. jq failing must degrade the same
# way, not turn into an empty correction map that is then applied.
stub_claude 'Warning: agents is now "claude sessions" {'
if ! run_sync; then
  fail "--sync survives a CLI that answers with non-JSON" "stderr: $(cat "$work/sync.err" 2>/dev/null)"
elif [ "$before" = "$(tmux -L "$socket" list-panes -a -F '#{pane_id} #{@claude_state}')" ]; then
  pass "non-JSON from the CLI leaves every pane untouched"
else
  fail "non-JSON from the CLI leaves every pane untouched" "the options moved"
fi

tmux -L "$socket" kill-window -t work:corr-blank 2>/dev/null
tmux -L "$socket" kill-window -t work:sync-agree 2>/dev/null
for w in corr-stale corr-late corr-needs corr-asking corr-unknown corr-shell corr-nobind corr-gone corr-idle corr-running corr-shellbusy corr-blankbusy corr-newbusy; do
  tmux -L "$socket" kill-window -t "work:$w" 2>/dev/null
done

# With the bound panes gone, no pane on this server carries a session id -- and
# that is the guard which makes a 5-second timer affordable, since `claude
# agents --json` is the only expensive part of a tick. Asserted here because the
# fixtures have just been removed, and asserted at all because nothing about the
# result differs: the CLI would simply be asked a question with no use for the
# answer.
cat >"$work/stub/claude" <<STUB
#!/bin/sh
echo called >>"$work/claude.log"
echo '[]'
STUB
chmod +x "$work/stub/claude"
rm -f "$work/claude.log"
run_sync
if [ ! -s "$work/claude.log" ]; then
  pass "a tick with no pane bound to a session does not run the CLI"
else
  fail "a tick with no pane bound to a session does not run the CLI" \
    "$(wc -l <"$work/claude.log") calls"
fi
rm -f "$work/stub/claude"

# The state a launchd job spends most of its life in: tmux is not running at
# all. It must exit 0 and say nothing, or the log named in the plist grows by a
# line every five seconds forever.
sync_out=$(HOME="$work/home" XDG_STATE_HOME="$work/state" \
  TMUX="$work/no-such-socket,0,0" PATH="$work/stub:$PWD/bin:$PATH" \
  tmux-agents --sync 2>&1)
sync_status=$?
if [ "$sync_status" -eq 0 ] && [ -z "$sync_out" ]; then
  pass "a tick with no tmux server at all is silent and succeeds"
else
  fail "a tick with no tmux server at all is silent and succeeds" \
    "exit $sync_status, output: [$sync_out]"
fi

# --- remote hosts -------------------------------------------------------------

fresh_server

# The remote path had no coverage while it was an awk pass over a second pane
# listing. It is now a shell loop over the rows already in hand, and its failure
# is the quiet kind: remote agents simply stop appearing, on a machine where you
# rarely have a remote pane open to notice.
#
# Two things are asserted that the local cases cannot reach. The host is carried
# into the row by the *remote* tmux, through the format string this script hands
# it -- there is no longer a local sed adding the column -- so the stub derives
# the prefix from the -F argument it was given rather than hard-coding it; get
# the format wrong and the host column comes out empty and the row reads
# "local". And a host is queried once however many panes are connected to it,
# which is the dedup the `case` in that loop exists for.
cat >"$work/stub/ssh" <<STUB
#!/bin/sh
# Stands in for the remote tmux. The last argument is the remote command; the
# text between "-F '" and the first #{ is the host column this script asked the
# far end to prefix, which is exactly what is under test here.
printf '%s\n' "\$@" >"$work/ssh-argv"
for a in "\$@"; do cmd=\$a; done
echo "\$cmd" >>"$work/ssh-calls"
fmt=\${cmd#*-F \'}
prefix=\${fmt%%#\{*}
printf '%s%s\t@9\t%%9\tremote-win\tasking\t%s\tremote note\n' "\$prefix" remote-sess $((now - 900))
# A second remote pane, running subagents. The per-actor listing has to survive
# the format expansion done by the *remote* tmux and the ssh transport, which is
# the one thing no local case can check -- and its separators are control
# characters, so a transport that scrubbed them would fail here and nowhere else.
# The separators live in the *format*, never in an argument: printf expands
# escapes in the format string only, so a '\037' passed as %s arrives as four
# literal characters and the record silently keeps its separator as text.
printf '%s%s\t@8\t%%8\tremote-multi\twaiting\t%s\tremote block\tbusy\037%s\037\037\036waiting\037%s\037Explore\037remote block\036\n' \\
  "\$prefix" remote-sess $((now - 120)) $((now - 60)) $((now - 120))
STUB
chmod +x "$work/stub/ssh"

# Two panes on the same host, so the dedup has something to collapse.
: >"$work/ssh-calls"
for w in ssh-pane-a ssh-pane-b; do
  tmux -L "$socket" new-window -t work -n "$w" "$IDLE"
  p=$(tmux -L "$socket" list-panes -t "work:$w" -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$p" @ssh_my_machine 1
  tmux -L "$socket" set-option -p -t "$p" @ssh_host bakery
done

if run_actors; then
  if [ "$(field_of remote-win 4)" = bakery ]; then
    pass "a remote agent is listed against its host, not as local"
  else
    fail "a remote agent is listed against its host, not as local" "row: $(rows_of remote-win)"
  fi

  if [ "$(field_of remote-win 9)" = "remote note" ]; then
    pass "the remote row keeps every column, note included"
  else
    fail "the remote row keeps every column, note included" "row: $(rows_of remote-win)"
  fi

  # The per-actor listing over ssh. Its separators are control characters, so
  # this is also the only case that would notice a transport scrubbing them.
  multi_rows=$(rows_of remote-multi | grep -c . || true)
  if [ "$multi_rows" = 2 ]; then
    pass "a remote pane's actors are expanded into a row each"
  else
    fail "a remote pane's actors are expanded into a row each" "got $multi_rows row(s)" \
      "$(rows_of remote-multi)"
  fi
  if [ "$(field_of remote-multi 2 Explore)" = '🛑' ] &&
    [ "$(field_of remote-multi 4 Explore)" = bakery ] &&
    [ "$(field_of remote-multi 9 Explore)" = 'remote block' ]; then
    pass "the remote subagent keeps its glyph, host and note"
  else
    fail "the remote subagent keeps its glyph, host and note" "rows: $(rows_of remote-multi)"
  fi

  calls=$(wc -l <"$work/ssh-calls" | tr -d ' ')
  if [ "$calls" = 1 ]; then
    pass "two panes on one host are queried once, not twice"
  else
    fail "two panes on one host are queried once, not twice" "ssh ran $calls time(s)"
  fi

  # The bounds every reader's latency depends on. tmux-agents.md counts on a host
  # that is asleep costing at most ConnectTimeout, and on no prompt ever being
  # able to block the listing (BatchMode); the socket must be this script's own,
  # never myssh's. The stub fails at once, so none of this is otherwise seen.
  for opt in BatchMode=yes ConnectTimeout=3 "ControlPath=$HOME/.ssh/cm-agents-%r@%h:%p"; do
    if grep -qxF -- "$opt" "$work/ssh-argv"; then
      pass "the remote query runs with $opt"
    else
      fail "the remote query runs with $opt" "argv: [$(tr '\n' ' ' <"$work/ssh-argv")]"
    fi
  done
else
  fail "the remote path produces a list" "output: $(cat "$work/out" 2>/dev/null)"
fi

# The `-u` on the remote command, which the stub above cannot see: it never runs
# the remote tmux, so dropping the flag passed every case. An ssh exec is the
# other place the launchd bug lives -- sshd starts the command with no $TMUX,
# and with a locale only if SendEnv and AcceptEnv happen to agree -- and there
# the failure is the quiet kind again: every remote row parses as one field and
# is dropped, so remote agents are simply gone. This stub runs the command for
# real, against a bare_tmux server, with the locale stripped.
rt_dir="$work/remote-tmpdir"
mkdir -p "$rt_dir/far-dir"
bare_tmux "$rt_dir" -f /dev/null new-session -d -s far -n bare-remote-win -c "$rt_dir/far-dir" "$IDLE"
rt_pane=$(bare_tmux "$rt_dir" list-panes -t far -F '#{pane_id}' | head -1)
bare_tmux "$rt_dir" set-option -p -t "$rt_pane" @claude_state asking
bare_tmux "$rt_dir" set-option -p -t "$rt_pane" @claude_since "$now"
cat >"$work/stub/ssh" <<STUB
#!/bin/sh
for a in "\$@"; do cmd=\$a; done
exec env -u TMUX -u LANG -u LC_ALL -u LC_CTYPE TMUX_TMPDIR="$rt_dir" sh -c "\$cmd"
STUB
chmod +x "$work/stub/ssh"
if run_actors &&
  [ "$(field_of bare-remote-win 2)" = '🛑' ] && [ "$(field_of bare-remote-win 4)" = bakery ]; then
  pass "a remote agent is listed when the remote shell has no locale"
else
  fail "a remote agent is listed when the remote shell has no locale" \
    "row: $(rows_of bare-remote-win)" "output: $(cat "$work/out" 2>/dev/null)"
fi
# The remote tmux expands FMT, so dir is the path on that machine: the sidebar
# bundles remote agents by it like local ones.
want_far_dir=$(cd -P "$rt_dir/far-dir" && pwd)
if [ "$(field_of bare-remote-win 14)" = "$want_far_dir" ]; then
  pass "a remote row carries the remote pane's directory"
else
  fail "a remote row carries the remote pane's directory" \
    "want $want_far_dir" "row: $(rows_of bare-remote-win)"
fi
bare_tmux "$rt_dir" kill-server 2>/dev/null

# Which hosts are asked at all. @ssh_my_machine marks a myssh pane -- a machine
# running these dotfiles, with a tmux this script can query. A pane that is
# merely ssh'd somewhere carries @ssh_host alone, and querying it would open a
# connection to a machine with no such tmux, on every listing.
tmux -L "$socket" new-window -t work -n ssh-plain "$IDLE"
plain_ssh_pane=$(tmux -L "$socket" list-panes -t work:ssh-plain -F '#{pane_id}' | head -1)
tmux -L "$socket" set-option -p -t "$plain_ssh_pane" @ssh_host plainhost
# And a myssh host that does not answer: ssh failing outright, as it does for a
# host that is asleep. Its rows are absent; everything local must still be there.
cat >"$work/stub/ssh" <<STUB
#!/bin/sh
echo "\$@" >>"$work/ssh-calls"
exit 255
STUB
chmod +x "$work/stub/ssh"
: >"$work/ssh-calls"
if run_actors; then
  if grep -q plainhost "$work/ssh-calls"; then
    fail "a pane ssh'd somewhere without myssh is never queried" "$(cat "$work/ssh-calls")"
  else
    pass "a pane ssh'd somewhere without myssh is never queried"
  fi
  if grep -q bakery "$work/ssh-calls"; then
    pass "while a myssh host is"
  else
    fail "while a myssh host is" "ssh calls: [$(tr '\n' '|' <"$work/ssh-calls")]"
  fi
  if [ -n "$(rows_of waiting-old)" ]; then
    pass "an unreachable host leaves the local rows in place"
  else
    fail "an unreachable host leaves the local rows in place" "$(cat "$work/list")"
  fi
else
  fail "an unreachable host leaves the local rows in place" "output: $(cat "$work/out" 2>/dev/null)"
fi
rm -f "$work/stub/ssh"

fresh_server bare

# --- prefix + A against a real client ------------------------------------------

# prefix + A opens the answer view on the first blocked agent with no list in
# between, so the only thing standing between the key and the wrong agent is
# the loop that chooses the row. Every way that can be wrong is silent: choose a
# busy row and the view opens on an agent that is not blocked, choose none and
# the key is dead, choose a remote one and display-popup is handed a window id
# from another server. So the assertions are on WHICH window the mirror is
# showing, never merely that one exists. None of it is reachable without an
# attached client: opening the view needs display-popup, and display-popup
# needs a client.
#
# The client is a pty from script(1), whose argument order differs between BSD
# and GNU; both spellings are tried. Inside the popup tmux sets $TMUX, so a bare
# `tmux` in the script under test reaches this server with no shim.
# `sleep` on stdin, deliberately: script(1) copies its own stdin into the pty it
# creates and exits when that stdin reaches EOF, taking the tmux client with it.
# Run from a test whose stdin is an exhausted pipe that is immediate, and the
# client never appears -- which is the intermittent "no pty client" failure this
# suite used to show about once in ten runs. A pipe nobody ever writes to keeps
# the pty open for as long as the test needs it.
pty_attach() {
  # Output kept, not discarded: when this fails the reason is in it, and a
  # failure with no diagnostic is what made this flake take three sittings.
  #
  # The BSD/GNU split is decided from $OSTYPE, NOT by running `script` and
  # seeing whether it succeeds. That probe was the flake: it spawns a pty of its
  # own, and when it failed -- which it did about one run in ten, under load or
  # with the caller's stdin already closed -- the code fell through to the GNU
  # spelling on a BSD script(1), which answers "illegal option -- c" and leaves
  # no client behind. A platform is not something to discover by trial.
  #
  # $TMUX is cleared for the attach. The suite is normally run from inside tmux,
  # and tmux then refuses the attach as nested ("sessions should be nested with
  # care") even though this is a different socket -- silently, since the client
  # simply never appears. Nothing here wants nesting semantics: the throwaway
  # server is not the one the test is being typed into.
  #
  # SSH_CONNECTION is cleared as well, and with `env -u` rather than an empty
  # value: it is in tmux's default update-environment, so an attaching client
  # that has it makes the session look like an ssh login to the jump -- which is
  # true of every client attached from a suite run over ssh, and would make the
  # WezTerm cases below unreachable on exactly the machines they matter least to
  # break on. `-u` removes it from the session environment; SSH_CONNECTION= would
  # set it to the empty string, which still reads as present.
  #
  # TERM is supplied, and unconditionally. A GitHub runner provides none, and
  # tmux then refuses the pty outright -- "open terminal failed: terminal does
  # not support clear" -- which reaches the test only as a client that never
  # appears and a timeout after the wait loop. Reproduced in an ubuntu:24.04
  # container: identical failure with TERM unset, green with it set. The value is
  # not a property of the developer's terminal, because the client being attached
  # is tmux's own and not theirs.
  if [ "${OSTYPE:-}" != "${OSTYPE#darwin}" ]; then
    { sleep 120 | env -u TMUX -u SSH_CONNECTION TERM=xterm-256color script -q /dev/null tmux -L "$socket" attach -t "$1"; } >"$work/pty.log" 2>&1 &
  else
    { sleep 120 | env -u TMUX -u SSH_CONNECTION TERM=xterm-256color script -q -c "tmux -L $socket attach -t $1" /dev/null; } >"$work/pty.log" 2>&1 &
  fi
  # Remembered so cleanup can end it: the sleep outlives the test otherwise, and
  # anything inheriting its stdout would wait two minutes for the pipe to close.
  pty_pids="${pty_pids:-} $!"
}

# Defined out here, not inside the block that uses it: when the pty client could
# not be attached that block is skipped, and a helper defined inside it would
# take out every later section with "command not found" -- turning one honest
# failure into three misleading ones.
mirrors() { tmux -L "$socket" list-sessions -F '#{session_name}' | grep -c '^_agent_' || true; }

tmux -L "$socket" new-session -d -s tabA "$IDLE"
tmux -L "$socket" new-session -d -s tabB -n busy-win "$IDLE"
tmux -L "$socket" new-window -t tabB -n ask-win "$IDLE"
for wn in busy-win:busy ask-win:asking; do
  p=$(tmux -L "$socket" list-panes -t "tabB:${wn%%:*}" -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$p" @claude_state "${wn##*:}"
  tmux -L "$socket" set-option -p -t "$p" @claude_since "$(date +%s)"
done

# The attach is retried once: script(1) backgrounded from here occasionally
# never gets going at all, which showed up as roughly one run in ten failing
# with no client rather than as anything to do with the code under test.
client=""
for _ in 1 2; do
  pty_attach tabA
  for _ in $(seq 1 120); do
    client=$(tmux -L "$socket" list-clients -F '#{client_name}' | head -1)
    [ -n "$client" ] && break
    sleep 0.05
  done
  [ -n "$client" ] && break
done

if [ -z "$client" ]; then
  fail "a pty client can be attached for the prefix + A cases" \
    "script(1) produced no client; the cases below are untested" \
    "script output: [$(tr -d '\r' <"$work/pty.log" 2>/dev/null | head -3 | tr '\n' '|')]" \
    "sessions: $(tmux -L "$socket" list-sessions -F '#{session_name}' 2>&1 | tr '\n' ' ')"
else
  # What the key said, read out of the server's command log -- which records
  # every command with its arguments, `display-message "..."` included. This is
  # the only observable the refusals have: msg() writes to a status line that
  # nothing headless can capture, and a case asserting merely "no view opened"
  # would pass just as well for a script that died on line one.
  #
  # Server-wide and not `-t "$client"`: the per-client log holds only what was
  # actually rendered on that client's status line, which depends on it being
  # attached and on the message not having been superseded. The command log
  # answers the question the test is really asking -- which branch ran.
  msg_log() { tmux -L "$socket" show-messages 2>/dev/null | grep -F 'display-message'; }
  said_count() { msg_log | grep -cF "$1" || true; }
  # wait_said <count before> <sentence> — wait for the sentence to be logged
  # once more than it had been. Its mere presence proves nothing: two prefix + A
  # cases refuse with the same sentence, so the second was satisfied by the
  # first one's line whether or not its own run got as far as deciding. What it
  # settles is WHICH branch ran, and an absence the script would have produced
  # before logging.
  wait_said() {
    for _ in $(seq 1 100); do
      [ "$(said_count "$2")" -gt "$1" ] && return 0
      sleep 0.05
    done
    return 1
  }
  # A mirror is open once a CLIENT is attached to it, not once its session
  # exists. tmux-agent-view creates the session and attaches after, and under
  # load that gap outlasted the check: a case read the clients, found none ("the
  # view is showing []"), and the late attach then outlived drop_mirrors and
  # failed the next case as well. Pinned by delaying that attach by 3s, which
  # failed four cases here before this and none after.
  wait_mirror() {
    for _ in $(seq 1 100); do
      grep -q '^_agent_' <<<"$(tmux -L "$socket" list-clients -F '#{client_session}')" && return 0
      sleep 0.05
    done
    return 1
  }
  # Detaching a mirror is asynchronous -- the popup, its client and its session
  # all go away after the detach returns -- so this WAITS for the count to reach
  # zero. Without the wait, a case inherits the mirror the one before it left on
  # ask-win: wait_mirror returns instantly and the window name is already the
  # one the assertion expects, so the case passes in full without
  # --answer-first having run at all. The detach is repeated inside the wait,
  # because a mirror whose attach is still on its way has no client to detach
  # yet; detaching once and waiting left exactly that one behind.
  drop_mirrors() {
    for _ in $(seq 1 100); do
      for m in $(tmux -L "$socket" list-clients -F '#{client_name} #{client_session}' |
        awk '$2 ~ /^_agent_/ { print $1 }'); do
        tmux -L "$socket" detach-client -t "$m" 2>/dev/null
      done
      [ "$(mirrors)" = 0 ] && return 0
      sleep 0.05
    done
    return 1
  }
  # answer_first [extra PATH entry] — what the binding runs, with the client
  # passed in the way `run-shell` lets the binding pass it.
  answer_first() {
    tmux -L "$socket" run-shell -b \
      "cd $PWD && PATH=${1:+$1:}$PWD/bin:\$PATH tmux-agents --answer-first $client >$work/first 2>&1"
  }

  # tabB holds one busy window and one asking window. Only the second may be
  # opened, and the mirror's current window is what says which one it picked.
  answer_first
  if wait_mirror; then
    shown=$(tmux -L "$socket" list-clients -F '#{client_session} #{window_name}' |
      awk '$1 ~ /^_agent_/ { print $2; exit }')
    if [ "$shown" = ask-win ]; then
      pass "prefix + A opens the view on the blocked agent, not the busy one"
    else
      fail "prefix + A opens the view on the blocked agent, not the busy one" \
        "the view is showing [$shown]"
    fi
    # The view must be INSET. Sized to the terminal it is indistinguishable from
    # having jumped -- "the whole screen changed" -- which a percentage geometry
    # cannot express and only a measurement catches. Both sizes come out of one
    # list-clients, matched by name: `display-message -p -c <client>` answered
    # with the popup's size while one was open, which compared the mirror
    # against itself and passed for the wrong reason.
    clients=$(tmux -L "$socket" list-clients -F '#{client_name} #{client_session} #{client_width} #{client_height}')
    read -r cli_w cli_h < <(awk -v c="$client" '$1 == c { print $3, $4; exit }' <<<"$clients")
    read -r mir_w mir_h < <(awk '$2 ~ /^_agent_/ { print $3, $4; exit }' <<<"$clients")
    if [ "${mir_w:-999}" -lt "$cli_w" ] && [ "${mir_h:-999}" -lt "$cli_h" ]; then
      pass "the view is inset, not the whole terminal (${mir_w}x${mir_h} in ${cli_w}x${cli_h})"
    else
      fail "the view is inset, not the whole terminal" \
        "view ${mir_w:-?}x${mir_h:-?}, terminal ${cli_w}x${cli_h}"
    fi
  else
    fail "prefix + A opens the view on the blocked agent, not the busy one" \
      "no mirror session appeared" "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors

  # With nothing blocked it must open nothing at all. A key that falls back to
  # "the most interesting row" would take you to a busy agent you were not
  # asking about.
  ask_pane=$(tmux -L "$socket" list-panes -t tabB:ask-win -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -pu -t "$ask_pane" @claude_state
  refused=$(said_count "nothing is waiting on you")
  answer_first
  if wait_said "$refused" "nothing is waiting on you" && [ "$(mirrors)" = 0 ]; then
    pass "prefix + A opens nothing when no agent is blocked, and says so"
  else
    fail "prefix + A opens nothing when no agent is blocked, and says so" \
      "sessions: $(tmux -L "$socket" list-sessions -F '#{session_name}' | tr '\n' ' ')" \
      "messages: $(msg_log | head -3 | tr "\n" "|")" \
      "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors

  # prefix + A picks from the CORRECTED list. Picking from the raw pane options
  # would send it to a session that has already been answered -- and, in the
  # other direction, make it report "nothing is waiting on you" while a dialog
  # whose 🛑 is still 6s away sits open.
  stub_claude '[{"sessionId":"sid-answered","status":"busy"}]'
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_state asking
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_since "$now"
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_session_id sid-answered
  # With the per-actor listing the hook publishes beside it, still holding the
  # waiting record: correct_rows must drop a contradicted listing, or the rows
  # are rebuilt from it and the answered agent is opened anyway. This is the
  # only caller that renders corrected rows (--sync hands the hook the
  # aggregate alone), so this is the only case that can see that rule.
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_agents \
    "waiting${US}${now}${US}Explore${US}needs permission${RS}"
  refused=$(said_count "nothing is waiting on you")
  answer_first "$work/stub"
  if wait_said "$refused" "nothing is waiting on you" && [ "$(mirrors)" = 0 ]; then
    pass "prefix + A ignores a red the session itself says is gone"
  else
    fail "prefix + A ignores a red the session itself says is gone" \
      "sessions: $(tmux -L "$socket" list-sessions -F '#{session_name}' | tr '\n' ' ')" \
      "messages: $(msg_log | head -3 | tr "\n" "|")" \
      "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors
  rm -f "$work/stub/claude"
  tmux -L "$socket" set-option -pu -t "$ask_pane" @claude_session_id
  tmux -L "$socket" set-option -pu -t "$ask_pane" @claude_agents
  tmux -L "$socket" set-option -pu -t "$ask_pane" @claude_state

  # needs_input is the third blocked state and the one this key is likeliest to
  # lose: it ranks below asking/waiting, so every case above still passes with
  # it missing from the rule that picks the row. Alone, it must still be opened.
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_state needs_input
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_since "$now"
  answer_first
  if wait_mirror; then
    shown=$(tmux -L "$socket" list-clients -F '#{client_session} #{window_name}' |
      awk '$1 ~ /^_agent_/ { print $2; exit }')
    if [ "$shown" = ask-win ]; then
      pass "prefix + A opens the view on a needs_input agent too"
    else
      fail "prefix + A opens the view on a needs_input agent too" \
        "the view is showing [$shown]"
    fi
  else
    fail "prefix + A opens the view on a needs_input agent too" \
      "no mirror session appeared" "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors

  # Several blocked at once: A answers the one blocked longest, whatever kind of
  # block it is -- needs_input shares the top rank with asking. Every case above
  # has exactly one local blocked row, so a pick that kept going and took the
  # LAST blocked row -- the newest -- would pass them all. The asking row is the
  # newer one, and was the pick back when needs_input ranked below it.
  tmux -L "$socket" new-window -t tabB -n need-win "$IDLE"
  need_pane=$(tmux -L "$socket" list-panes -t tabB:need-win -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$need_pane" @claude_state needs_input
  tmux -L "$socket" set-option -p -t "$need_pane" @claude_since $((now - 3600))
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_state asking
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_since "$now"
  answer_first
  if wait_mirror; then
    shown=$(tmux -L "$socket" list-clients -F '#{client_session} #{window_name}' |
      awk '$1 ~ /^_agent_/ { print $2; exit }')
    if [ "$shown" = need-win ]; then
      pass "prefix + A answers the longest-blocked of several, needs_input included"
    else
      fail "prefix + A answers the longest-blocked of several, needs_input included" \
        "the view is showing [$shown]"
    fi
  else
    fail "prefix + A answers the longest-blocked of several, needs_input included" \
      "no mirror session appeared" "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors
  tmux -L "$socket" kill-window -t tabB:need-win 2>/dev/null
  tmux -L "$socket" set-option -pu -t "$ask_pane" @claude_state

  # A REMOTE blocked agent must be refused, not opened. This is the half of the
  # selection rule that has no local equivalent and the worst failure mode: the
  # view is opened with `display-popup` against a window id from ANOTHER tmux
  # server, which does not fail -- @9 exists on this one too -- so the key would
  # quietly mirror whatever local window happens to carry that id. The rule is
  # one host test in answer_verdict, and nothing else would notice it going.
  tmux -L "$socket" new-window -t tabB -n ssh-pane "$IDLE"
  ssh_pane=$(tmux -L "$socket" list-panes -t tabB:ssh-pane -F '#{pane_id}' | head -1)
  tmux -L "$socket" set-option -p -t "$ssh_pane" @ssh_my_machine 1
  tmux -L "$socket" set-option -p -t "$ssh_pane" @ssh_host bakery
  # Its own stub directory, NOT $work/stub: that one is where the claude stub
  # lives, and the remote section above deliberately deletes its `ssh` when it
  # is done so the local cases cannot pick it up. It reports one asking agent, which -- ask-win having been
  # cleared just above -- is now the only blocked row anywhere.
  mkdir -p "$work/sshstub"
  cat >"$work/sshstub/ssh" <<STUB
#!/bin/sh
for a in "\$@"; do cmd=\$a; done
fmt=\${cmd#*-F \'}
prefix=\${fmt%%#\{*}
printf '%s%s\t@9\t%%9\tremote-win\tasking\t%s\tremote note\n' "\$prefix" remote-sess $((now - 900))
STUB
  chmod +x "$work/sshstub/ssh"
  # The whole sentence, not just "remote": the log is server-wide and keeps
  # growing, so a one-word needle can be satisfied by an unrelated message from
  # an earlier section.
  refused=$(said_count "the blocked agent is remote")
  answer_first "$work/sshstub"
  if wait_said "$refused" "the blocked agent is remote" && [ "$(mirrors)" = 0 ]; then
    pass "prefix + A refuses a remote agent instead of opening a local window id"
  else
    fail "prefix + A refuses a remote agent instead of opening a local window id" \
      "sessions: $(tmux -L "$socket" list-sessions -F '#{session_name}' | tr '\n' ' ')" \
      "messages: $(msg_log | head -3 | tr "\n" "|")" \
      "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors

  # A remote blocked row that is OLDER than a local one sorts first, and must
  # not end the scan: it is skipped, and the local one is still answered. Every
  # case above had the remote row as the only blocked one, so a scan that
  # stopped at the first blocked row of any kind passed them all.
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_state asking
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_since "$now"
  answer_first "$work/sshstub"
  if wait_mirror; then
    shown=$(tmux -L "$socket" list-clients -F '#{client_session} #{window_name}' |
      awk '$1 ~ /^_agent_/ { print $2; exit }')
    if [ "$shown" = ask-win ]; then
      pass "prefix + A skips an older remote blocked row and answers the local one"
    else
      fail "prefix + A skips an older remote blocked row and answers the local one" \
        "the view is showing [$shown]"
    fi
  else
    fail "prefix + A skips an older remote blocked row and answers the local one" \
      "no mirror session appeared" "$(cat "$work/first" 2>/dev/null)"
  fi
  drop_mirrors
  tmux -L "$socket" kill-window -t tabB:ssh-pane 2>/dev/null

  # The third of the three silences: no agent on the server at all. Every pane's
  # state is set aside for the one run and put back after, since the cases that
  # follow read them.
  agent_panes=$(tmux -L "$socket" list-panes -a -F '#{pane_id} #{@claude_state}' | awk 'NF == 2')
  while read -r p st; do
    [ -n "$p" ] && tmux -L "$socket" set-option -pu -t "$p" @claude_state
  done <<<"$agent_panes"
  refused=$(said_count "no Claude agents running")
  answer_first
  if wait_said "$refused" "no Claude agents running" && [ "$(mirrors)" = 0 ]; then
    pass "prefix + A with no agent anywhere says so, rather than 'nothing is waiting'"
  else
    fail "prefix + A with no agent anywhere says so, rather than 'nothing is waiting'" \
      "messages: $(msg_log | tail -3 | tr "\n" "|")" "$(cat "$work/first" 2>/dev/null)"
  fi
  while read -r p st; do
    [ -n "$p" ] && tmux -L "$socket" set-option -p -t "$p" @claude_state "$st"
  done <<<"$agent_panes"
  tmux -L "$socket" set-option -p -t "$ask_pane" @claude_state asking
fi

# --answer-first refuses to run without a client rather than guessing one: with
# no client there is nowhere to put the popup, and a usage error is the one
# answer that shows up in a `tmux run-shell` log instead of vanishing.
# tmux reports the non-zero exit on its own stderr ("... returned 2"), which is
# the expected result here and would otherwise read as a failure in the log.
if tmux -L "$socket" run-shell "cd $PWD && PATH=$PWD/bin:\$PATH tmux-agents --answer-first >$work/usage 2>&1" >/dev/null 2>&1; then
  fail "--answer-first without a client is a usage error" "it exited 0"
else
  if grep -q 'usage:' "$work/usage" 2>/dev/null; then
    pass "--answer-first without a client is a usage error"
  else
    fail "--answer-first without a client is a usage error" "$(cat "$work/usage" 2>/dev/null)"
  fi
fi

# With no mode at all it used to be the prefix + a picker. An old binding or a
# habit that still runs it bare must be told so, not fall through to answering
# (which needs a client it was never given) or to collecting for nothing.
if out=$("$PWD/bin/tmux-agents" 2>&1); then
  fail "no mode is a usage error, now that there is no picker" "it exited 0: $out"
else
  case $out in
    *usage:*--actors*) pass "no mode is a usage error, now that there is no picker" ;;
    *) fail "no mode is a usage error, now that there is no picker" "$out" ;;
  esac
fi

if [ "$failures" -ne 0 ]; then
  printf '\n%d test(s) failed\n' "$failures"
  exit 1
fi
printf '\nall tests passed\n'
