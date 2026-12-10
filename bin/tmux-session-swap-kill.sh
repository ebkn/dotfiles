# Sourced by bin/tmux-session-swap, not executed.
# shellcheck shell=bash
#
# x in the prefix + w chooser: the tmux 3.8 workaround, kept in a file of its
# own so it leaves in one piece. tmux 3.8's own x kills the row from inside the
# tree's key handler, and when the row is the session, window or pane the tree
# is drawn in, the handler goes on reading the freed pane and the whole server
# dies (tmux/tmux#5728, fixed after 3.8). So the root x in .tmux.conf runs
# `pick-kill`, which leaves the tree through Enter with a kill pending; the
# tree's template reaches `go`, which asks instead of swapping; the answer runs
# `kill` once no mode is left to read. Why each step, and how to remove all of
# this once a release carries the fix: bin/tmux-session-swap.md.
#
# Uses from bin/tmux-session-swap: $0, the script itself, which the kill
# prompt calls back with `kill`; STATE_DIR, which must be set before this file
# is sourced, as the state paths below are derived from it at that point; and
# client_format and open_chooser.

# Holds the tty of the client that pressed x; present means "the Enter in
# flight is a kill, not a pick".
KILL_FILE="$STATE_DIR/kill"
# The verb and target the open kill prompt names, and the asking client's tty,
# for `kill` to read on the prompt's answer, y or not: the tty reopens the
# chooser.
KILL_TARGET_FILE="$STATE_DIR/kill-target"

pane_mode() {
  tmux display-message -p -t "$1" '#{pane_mode}' 2>/dev/null
}

# kill_reset -- for `arm`: a kill pending from a chooser that never reached
# `go` (its template was not ours) must not turn this chooser's pick into a
# kill.
kill_reset() {
  rm -f "$KILL_FILE"
}

# kill_take -- for `go`: print the tty of a pending kill, if any, and clear it.
# It describes this one Enter, so it is consumed whatever `go` goes on to do.
kill_take() {
  [ -f "$KILL_FILE" ] && cat "$KILL_FILE"
  rm -f "$KILL_FILE"
}

# confirm_kill <client_tty> <target> -- ask on that client, then kill. The
# target waits in a file for `kill` rather than being spliced into the command:
# that command is parsed by tmux (which expands $ and formats inside it) and
# then by a shell, and a session name may hold anything either one acts on.
#
# The kind of row is decided here, once, from choose-tree's target forms, and
# the file carries the verb with the target, so the prompt's wording and what
# its y kills cannot disagree.
confirm_kill() {
  local tty=$1 target=$2 name verb tgt
  name=${target#=}
  case "$target" in
    *:) verb=kill-session tgt=${target%:} name="session ${name%:}" ;;
    *.) verb=kill-window tgt=${target%.} name="window ${name%.}" ;;
    *) verb=kill-pane tgt=${target##*.} name="pane $tgt" ;;
  esac
  printf '%s\n%s\n%s\n' "$verb" "$tgt" "$tty" >"$KILL_TARGET_FILE"
  # command-prompt -1, not confirm-before: confirm-before runs nothing on a
  # no, and the chooser has to come back after any answer, not only y. The
  # key is turned into 1 or 0 by a format before the shell sees it, so no
  # key can reach the command as text; only a y kills.
  # -b: the CLI returns once the prompt is open. Unblocked, it would wait for
  # the answer, and so would the run-shell in choose-tree's template that
  # started this script, holding the client's command queue.
  # run-shell -b: the kill must not run inside a key handler (see F12 in
  # .tmux.conf), and the prompt's key is one.
  tmux command-prompt -1 -b -t "$tty" -p "Kill $name? (y/n)" \
    "run-shell -b \"'$0' kill '#{==:%1,y}'\"" 2>/dev/null
}

# pick_kill <pane> <client_tty> -- the root x, in a chooser: leave it through
# Enter with a kill pending, so `go` gets the row.
pick_kill() {
  local pane=${1:-} tty=${2:-}
  [ -n "$pane" ] && [ -n "$tty" ] || return 0
  # Anywhere but a chooser the Enter would run whatever sits at a prompt.
  [ "$(pane_mode "$pane")" = tree-mode ] || return 0
  mkdir -p "$STATE_DIR"
  printf '%s' "$tty" >"$KILL_FILE"
  tmux send-keys -t "$pane" Enter
  # Still a chooser: the Enter went to its search or filter prompt (3.8
  # draws those inside the pane, where the root x catches keys too), so no
  # `go` is coming to consume the kill. The x itself is lost.
  if [ "$(pane_mode "$pane")" = tree-mode ]; then rm -f "$KILL_FILE"; fi
}

# kill_answer <1|0> -- the prompt's answer: 1 for y, anything else for no.
# Consumed either way, so a y can kill only what its own prompt named. A
# prompt left with escape runs nothing and leaves the file; the next
# confirm_kill overwrites it before asking.
kill_answer() {
  local yes=${1:-} verb="" tgt="" tty="" before pane
  if [ -f "$KILL_TARGET_FILE" ]; then
    { IFS= read -r verb && IFS= read -r tgt && IFS= read -r tty; } <"$KILL_TARGET_FILE"
  fi
  rm -f "$KILL_TARGET_FILE"
  # Only the three verbs confirm_kill writes are run.
  case "$verb" in
    kill-session | kill-window | kill-pane) ;;
    *) return 0 ;;
  esac
  before=""
  [ -n "$tty" ] && before=$(client_format "$tty" '#{client_session}')
  [ "$yes" = 1 ] && tmux "$verb" -t "$tgt" 2>/dev/null
  # Back into the chooser after either answer, so the next row can be killed
  # (or this one spared) without w again -- but only for a client still on the
  # session it asked from. One whose own session went with the kill is on its
  # way out (detached, its tab closing), and nothing it could be shown belongs
  # to it.
  [ -n "$before" ] && [ "$(client_format "$tty" '#{client_session}')" = "$before" ] || return 0
  pane=$(client_format "$tty" '#{pane_id}')
  [ -n "$pane" ] && open_chooser "$tty" "$pane"
  return 0
}
