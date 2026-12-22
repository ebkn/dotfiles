#!/bin/bash
# agent-state.sh — publish this Claude session's state onto its tmux pane.
#
# Claude Code hooks inherit the launching shell's environment, so $TMUX_PANE
# identifies the pane this session runs in without any extra bookkeeping. The
# state is stored as tmux *pane user options* rather than files: formats can
# read them directly (see set-titles-string in .tmux.conf), which keeps the
# WezTerm tab glyph free of any #() subprocess. Same storage pattern as
# @ssh_host / @git_branch (zsh/ssh.zsh, zsh/directory.zsh).
#
# Consumers:
#   .tmux.conf  set-titles-string  → glyph in the WezTerm tab title
#   bin/tmux-agents                → the agent sidebar's rows, prefix + A
#   wezterm.lua BLOCKED_GLYPH      → counts 🛑 in those titles for the
#                                    `🛑 N  C-q A` hint (agent-state.test.sh
#                                    checks it is the glyph published here)
#
# ONE PANE HOLDS SEVERAL ACTORS. Hooks fire inside subagents too, and the input
# then carries `agent_id` / `agent_type` identifying which one
# (https://code.claude.com/docs/en/hooks). A pane therefore has as many live
# states as it has actors: the main thread plus one per running subagent. The
# first version of this hook published a single last-write-wins value, which is
# structurally unable to represent that — with three subagents running, one of
# them hitting a permission prompt published `waiting`, and the very next
# PostToolBatch from either of the other two overwrote it with `busy`. The tab
# then claimed progress while a dialog sat unanswered, which is the opposite of
# what this indicator exists for.
#
# So state is kept per actor, one small file each, under
#   ${XDG_STATE_HOME:-~/.local/state}/claude-agent-state/<socket>-<pane>/
# and the pane options are a *derived* view: the highest-priority state wins,
#   asking > waiting > needs_input > busy > stalled
# i.e. anything blocked on the human outranks anything still running. Ties go to
# the oldest, so the age in the agent list is how long that state has actually held.
# asking outranks waiting because it is the only state carrying a note you
# cannot reconstruct from anywhere else (the question itself).
#
# Files rather than more pane options, for two reasons. Enumerating options by
# prefix is not something tmux formats can do, so a per-agent option could be
# written but never aggregated cheaply; and each hook writes only *its own*
# actor's file, so several subagents firing at once cannot lose each other's
# writes — a single shared file would need locking on the hottest path here.
#
# Usage: agent-state.sh <mode>
#   start          — a new session clears and binds, a resumed one opens
#                    `stalled`; a compaction keeps the pane and refreshes
#                    the binding                    (SessionStart)
#   clear          — drop all state                (SessionEnd)
#   busy           — working                       (UserPromptSubmit, PostToolBatch)
#   ask            — read stdin, question          (PreToolUse, matcher AskUserQuestion)
#   permission     — read stdin, who is asking     (PermissionRequest)
#   notify         — read stdin, may set           (Notification)
#   done           — turn finished, unread         (Stop)
#   subagent-start — a subagent began              (SubagentStart)
#   subagent-stop  — a subagent finished           (SubagentStop)
#   correct <state> [note]
#                  — the live answer disagrees     (`tmux-agents --sync`)
#
# Every mode but the last is a hook. `correct` is the one surface that is not:
# hooks report transitions, three of them are reported by no hook at all, and a
# poller asking `claude agents --json` is what fills that gap.
#
# Modes name the *transition*, states name what is published, and the two need
# not match: `done` is the Stop transition, and the state it publishes is
# `stalled`, because a finished turn nobody has read yet is exactly that. Keeping
# the mode name also means settings.json does not have to change in lockstep,
# so sessions running an older hook snapshot keep working.
#
# The mode comes from argv, not from the stdin JSON's hook_event_name, so that
# the hot paths avoid spawning jq. `busy` in particular runs once per tool batch,
# and a jq fork there would tax the inner agent loop. It reads stdin only when
# the pane already has subagent entries — with no subagent registered there is
# exactly one actor and nothing to attribute, which is the common case.
#
# Why `ask` exists at all: a Notification cannot tell "Claude is asking you a
# question" apart from "Claude wants permission to run a tool". Verified against
# 2.1.247 by logging the raw hook stdin for both — AskUserQuestion and a Bash
# `rm` prompt send byte-identical payloads:
#
#   {"notification_type":"permission_prompt","message":"Claude needs your permission"}
#
# The message carries no tool name. (The binary does contain a
# "Claude needs your permission to use ${tool}" string, but that is the push
# notification path, not the hook path — do not be misled by grepping for it.)
# PreToolUse is the only surface where the two differ, because its matcher *is*
# the tool name. That makes `asking` arrive when the dialog opens rather than
# after the notification's delay, so it also lands sooner than `waiting` does.
#
# Why `permission` exists: that same payload has no agent_id either, so a prompt
# raised inside a subagent is indistinguishable from one raised on the main
# thread. See the pending-decision section below — that is the bug this mode was
# added to fix, and it is the one that made a tab sit red for a whole subagent
# run with nothing on screen to answer.
#
# Always exits 0: a status indicator must never block the session.

set -u

# Not under tmux (plain terminal, remote web, CI): nothing to publish.
[ -n "${TMUX:-}" ] || exit 0
[ -n "${TMUX_PANE:-}" ] || exit 0

mode="${1:-}"

# --- where the per-actor state lives -----------------------------------------
#
# Keyed by socket *and* pane id, not by pane id alone: a tmux pane id is only
# unique within one server, so two servers would otherwise share a directory
# (the same trap bin/tmux-track-session documents for its records). $TMUX is
# "socket,pid,session-id", so the socket name costs no fork.
#
# State, not cache: it is the only representation of which subagents are live.
sock=${TMUX%%,*}
sock=${sock##*/}
state_dir="${XDG_STATE_HOME:-$HOME/.local/state}/claude-agent-state/${sock//[^A-Za-z0-9_.-]/_}-${TMUX_PANE//[^A-Za-z0-9]/_}"

# -t "$TMUX_PANE" is explicit rather than relying on tmux resolving the current
# pane from the environment: hooks run without a controlling terminal, so there
# is no attached client for tmux to infer a target from.
#
# tmux reads an argument ENDING in ';' as a command separator, even on argv, so
# a note like `cd /x;` would publish as `cd /x` and a bare `;` as nothing. A
# trailing `\;` is tmux's escape for a literal one: it drops that backslash and
# keeps the ';', so inserting one is exact for any value, including one that
# already ends in `\;`.
#
# Commands are queued and sent as ONE tmux invocation, chained with ';' argv
# separators, because the cost of this hook is process count: each tmux client
# is a full round trip to the server, and publish() needs six of them -- ~114 ms
# measured separately against ~17 ms chained, paid before the session's next
# model request on every state change.
#
# tmux abandons the rest of a chain at the first failing command, which makes
# ORDER part of the contract: an unescaped bare `;` note fails with "empty
# value" and would take everything queued after it down too, and refresh-client
# fails with "no current client" on any session nobody is attached to (an
# orphan tmux-restore-tabs will pick up), so it must stay the LAST command.
tmux_queue=()
queue_cmd() {
  [ "${#tmux_queue[@]}" -gt 0 ] && tmux_queue+=(';')
  tmux_queue+=("$@")
}
queue_set() {
  local v=$2
  case $v in *';') v="${v%;}\\;" ;; esac
  queue_cmd set-option -p -t "$TMUX_PANE" "$1" "$v"
}
queue_unset() { queue_cmd set-option -p -u -t "$TMUX_PANE" "$1"; }
# The length check is not only a shortcut: expanding an empty array is an error
# under `set -u` on bash 3.2, which is what /bin/bash is on macOS.
queue_run() {
  [ "${#tmux_queue[@]}" -gt 0 ] || return 0
  tmux "${tmux_queue[@]}" 2>/dev/null
  tmux_queue=()
}
set_opt() {
  queue_set "$1" "$2"
  queue_run
}
unset_opt() {
  queue_unset "$1"
  queue_run
}

# --- reading the hook payload ------------------------------------------------
#
# `read -d ''` consumes the whole of stdin with no fork. The tty guard is for a
# human running this by hand: a hook always has stdin attached to a pipe, and
# without the guard an interactive invocation would just hang.
json=""
read_stdin() {
  [ -t 0 ] && return 0
  IFS= read -r -d '' json
  return 0
}

# Every piece of free text that reaches a record goes through this. Collapsing
# whitespace keeps the value on one line, because the readers here are all
# line-based — but the control characters have to go for a second reason: ASCII
# RS and US separate the records inside @claude_agents, so a note containing one
# splits its own record in half. Verified: a message carrying RS made the agent list
# render a phantom row whose state was the tail of the note. `\s` does not cover
# them, and the text is not always Claude's own — an elicitation_dialog message
# comes from whichever MCP server raised it.
readonly JQ_CLEAN='def clean: gsub("[[:cntrl:]]"; " ") | gsub("\\s+"; " ");'

# Extracting agent_id with a shell regex is deliberately NOT done: PostToolBatch
# carries the *content* of every tool result in the batch, so a file this repo
# reads — this one, for instance — would match a "agent_id":"..." pattern in its
# own comments and misattribute the state to a subagent that does not exist. jq
# reads the top-level key and cannot be fooled that way, so the choice is jq or
# nothing, and `has_agents` below decides which.
agent_id=""
agent_type=""
parse_agent() {
  read_stdin
  [ -n "$json" ] || return 0
  {
    IFS= read -r agent_id
    IFS= read -r agent_type
  } < <(printf '%s' "$json" | jq -r '
    (.agent_id // ""),
    (.agent_type // "" | gsub("[^A-Za-z0-9 ._:-]"; ""))
  ' 2>/dev/null)
  return 0
}

# True while any subagent is registered on this pane. Used to keep the hot path
# fork-free in the ordinary single-actor case: with no subagent there is only
# one actor, so the payload cannot say anything the answer does not already
# contain.
has_agents() {
  local f
  for f in "$state_dir"/a_*; do
    [ -e "$f" ] && return 0
    break
  done
  return 1
}

# The actor's file name. `main` is the conversation you are looking at; every
# subagent gets its id, flattened to something safe to use as a file name.
actor_file() {
  if [ -n "$agent_id" ]; then
    printf '%s/a_%s' "$state_dir" "${agent_id//[^A-Za-z0-9_.-]/_}"
  else
    printf '%s/main' "$state_dir"
  fi
}

# Fields are separated by "|" and NOT by a tab, on purpose. Tab is an IFS
# *whitespace* character however narrow IFS is, so `IFS=$'\t' read` collapses
# runs of them and strips leading ones — and these records have optional middle
# fields, so an entry with no label would arrive shifted by one (the same trap
# bin/tmux-agents documents for its pane rows). With "|" every empty field is
# preserved, and the note, which is the last field, keeps any "|" of its own.
readonly SEP='|'

read_entry() { # $1 file → state/since/label/note
  e_state=""
  e_since=""
  e_label=""
  e_note=""
  [ -f "$1" ] || return 1
  IFS="$SEP" read -r e_state e_since e_label e_note <"$1" || return 1
  [ -n "$e_state" ] || return 1
  return 0
}

# --- writing one actor's state ----------------------------------------------

record() { # $1 state, $2 note (the glyph is derived on read, not stored)
  local state=$1 note=${2:-} file
  file=$(actor_file)
  [ -d "$state_dir" ] || mkdir -p "$state_dir" 2>/dev/null || return 0
  # A state's timestamp is when the actor *entered* it, so re-publishing the
  # same state does not restamp it — the age column in bin/tmux-agents means
  # "how long has it been like this", which is the only reading that is useful
  # for a pane that has been blocked for an hour.
  local since=""
  if read_entry "$file" && [ "$e_state" = "$state" ]; then
    since=$e_since
  fi
  [ -n "$since" ] || since=$(date +%s)
  # The label is what bin/tmux-agents shows to tell one subagent from another;
  # jq has already stripped anything that could break the encoding out of it.
  #
  # Every control character goes, not just the newline, and it is done HERE
  # rather than trusting the caller: this function is what forges a record, and
  # `correct` reaches it with a note that never saw JQ_CLEAN -- it comes from
  # `claude agents --json`'s waitingFor by way of bin/tmux-agents, whose jq hands
  # it over with `@tsv`, and @tsv escapes only tab, newline, return and
  # backslash. An RS surviving that trip splits its own record inside
  # @claude_agents and the agent list renders a phantom row whose state is the tail
  # of the note -- the failure JQ_CLEAN exists to prevent, arriving around the
  # side of it. Not a hypothetical source: waitingFor can carry an MCP
  # elicitation message, which comes from whichever server raised it.
  #
  # Runs of whitespace are left alone, unlike JQ_CLEAN: bash 3.2 cannot collapse
  # them in one expansion, and a double space in a note is not a correctness
  # problem the way a forged separator is.
  printf '%s%s%s%s%s%s%s\n' \
    "$state" "$SEP" "$since" "$SEP" "$agent_type" "$SEP" "${note//[[:cntrl:]]/ }" \
    >"$file" 2>/dev/null || true
}

current_state() { # of *this* actor, for the within-actor precedence rules
  read_entry "$(actor_file)" && printf '%s' "$e_state"
}

forget_actor() {
  rm -f "$(actor_file)" 2>/dev/null || true
}

# Every actor that claims to be blocked stops claiming it. Used only by
# `correct`, whose input is a SESSION-level answer: a session `claude agents
# --json` does not call `waiting` has no actor in it blocked on you, whichever
# actor's record says otherwise. Correcting `main` alone would leave the
# aggregate blocked and the tab red — the bug rather than the fix, since the
# record that sticks is typically a subagent's (see the pending-decision
# section).
#
# Demoted to `busy`, not deleted: has_agents is what makes the hot path pay for
# jq, so forgetting a subagent that is still running sends its next
# PostToolBatch to `main` and misattributes it. A subagent that has really gone
# is removed by SubagentStop as usual.
unblock_actors() {
  local f stamp
  stamp=$(date +%s)
  for f in "$state_dir"/a_*; do
    [ -f "$f" ] || continue
    read_entry "$f" || continue
    case "$e_state" in
      asking | waiting | needs_input) ;;
      *) continue ;;
    esac
    printf '%s%s%s%s%s%s\n' \
      busy "$SEP" "$stamp" "$SEP" "$e_label" "$SEP" >"$f" 2>/dev/null || true
  done
}

# Every subagent record goes. Used only by `correct stalled`, which the poller
# sends when the CLI calls the session idle — and the CLI computes busy as
# `isLoading || delegatedActive`, delegatedActive being any agent task still
# running (read out of the 2.1.296 bundle). So no ordinary subagent is alive,
# and unblock_actors' reason for demoting rather than deleting does not apply.
# Two kinds are exempt from delegatedActive and can outlive an idle answer — an
# idle in-process teammate and a long-running remote agent — and forgetting one
# costs its next batch being filed under main, which the next tick corrects;
# a record that never goes costs the glyph for the rest of the session. What
# this clears is a subagent that died without SubagentStop: an interrupt fires
# no hook, and its leftover `busy` outranks main's `stalled` until the session
# ends.
forget_agents() {
  rm -f "$state_dir"/a_* 2>/dev/null || true
}

# --- the pending permission decision -----------------------------------------
#
# A permission prompt's Notification is ANONYMOUS. Measured against 2.1.270 by
# logging raw hook stdin: a prompt raised inside a subagent arrives as
#
#   {"session_id":…,"message":"Claude needs your permission",
#    "notification_type":"permission_prompt"}
#
# byte for byte what the main thread's own prompt sends — no agent_id, no tool
# name — while the PostToolBatch from that same subagent does carry agent_id.
# Filing it against `main`, which is what this hook used to do, published 🛑
# against a thread that was not blocked, and it then STUCK: a `waiting` record
# is cleared only by that actor's own next PostToolBatch, and a main thread
# parked on "Waiting for N background agents" fires none. The tab claimed an
# unanswered dialog for the entire length of a subagent run — an indicator that
# cries wolf is worse than no indicator.
#
# PermissionRequest is the surface that does carry agent_id/agent_type, plus the
# tool name and its input, so attribution is taken from there. It is NOT proof
# that a dialog opened, though: it fires before the permission rules are applied,
# so an allow-rule (or auto mode) can settle the call with no prompt at all —
# publishing `waiting` from it directly would paint 🛑 over every auto-approved
# long-running command until it finished. So it only leaves a note for the
# Notification to claim, and the Notification stays the thing that means "a
# modal is open".
#
# One slot, last writer wins. Two prompts racing on one pane misattribute the
# second, which is still strictly better than attributing every prompt to a
# thread that is not blocked.
pending_file="$state_dir/pending"

# Consumed, not read: a note left behind by a call that was allowed *without* a
# prompt must not attribute the next dialog to whoever made it.
pending_note=""
claim_pending() {
  [ -f "$pending_file" ] || return 0
  IFS="$SEP" read -r agent_id agent_type pending_note <"$pending_file" || true
  rm -f "$pending_file" 2>/dev/null || true
}

# The window in which a stale note can exist is exactly the window between a
# request and its tool result, so the batch that carries that result closes it.
# A stat that usually fails, and a fork only when a decision was actually taken.
drop_pending() {
  [ -f "$pending_file" ] || return 0
  rm -f "$pending_file" 2>/dev/null || true
}

# --- deriving the pane options ----------------------------------------------

# `needs_input` sits above `busy` for the same reason `waiting` does: a
# background agent blocked on you is not progress, whatever else the pane is
# doing. It sits below `waiting` only within one pane: when one actor there has
# a dialog open and another wants input, the dialog is what the pane is
# showing, so its note is the one to publish. Across panes the agent list and
# prefix + A rank all three blocked states equally (bin/tmux-agents).
rank_of() { # lower wins
  case "$1" in
    asking) printf 0 ;;
    waiting) printf 1 ;;
    needs_input) printf 2 ;;
    busy) printf 3 ;;
    stalled) printf 4 ;;
    *) printf 9 ;;
  esac
}

glyph_of() {
  # @claude_glyph is stored ready to concatenate — separator included — so a
  # format can prepend it unconditionally and an unset option then contributes
  # nothing at all. The separator is per-glyph rather than appended by the
  # caller: 🛑 🟢 carry emoji presentation and already occupy two terminal
  # cells, so a space after them reads as a gap, while the narrow ▶ (U+25B6,
  # East Asian Ambiguous, one cell) needs one.
  #
  # Every glyph here must have Emoji_Presentation=Yes on its own — never a base
  # character promoted with VS16 (U+FE0F). Terminals and tmux disagree on
  # whether such a sequence is one cell or two, and being wrong shifts the tab
  # title and knocks bin/tmux-agents' columns out of line with no error at all.
  # ⚠️ (U+26A0 U+FE0F) was tried for asking and did visibly misalign, which is
  # why the set is built from single-codepoint shapes rather than from the signs
  # these states would otherwise want.
  #
  # Every copy of this spelling, the one list of them: bin/tmux-agents draws
  # them (render_list, `glyph =`), and bin/agent-sidebar (state_glyphs) and
  # wezterm.lua (TITLE_LEAD) strip them from tab titles by their exact
  # spelling. A new glyph, or a new separator, goes in each. Missing in a
  # stripper, it does more than
  # show on the tab: the sidebar matches ssh tabs to remote sessions by that
  # stripped title, and an ssh tab whose title carries the glyph would
  # silently match none while it does; and both count a title it leads as a
  # project of its own, so another tab of the real project would lose the
  # session part that told the two apart.
  #
  # Hue is what the tab bar resolves at that size, and it carries exactly one
  # question: is it worth going there. So hue groups the states by that answer
  # rather than naming them —
  #   red    — blocked on you, go there
  #   green  — the turn is over, nothing is blocked
  #   none   — running; the one state you are not meant to look at (▶)
  # Shape carries nothing further: all three blocked states print the SAME 🛑.
  # Which kind of block it is — a question, a permission prompt, an agent
  # elsewhere wanting input — does not change the answer to the only question
  # this indicator is asked, so spending a second visual axis on it only made
  # the first one harder to read.
  #
  # Consequence to know before adding a state: the glyph is no longer a key.
  # The agent sidebar prints no state text, so a row's glyph no longer says
  # which of the three blocked states it is (prefix + A answers all three, and
  # ranks them equally, oldest first). The state itself still travels in the
  # row's key and state fields, so anything that needs to distinguish them
  # reads that, never the rendering. A new 🛑 state also goes into
  # BLOCKED_STATES in bin/tmux-agents (and the case in unblock_actors): the
  # sidebar's ranking and prefix + A read "blocked" from there.
  #
  # Giving different meanings one colour is the mistake this replaced — 🔘 was
  # worn by both `stalled` and what is now `needs_input`, and being grey it read
  # as ▶ besides. Giving one meaning one colour is the opposite move.
  case "$1" in
    asking) printf '🛑' ;;
    waiting) printf '🛑' ;;
    needs_input) printf '🛑' ;;
    busy) printf '▶ ' ;;
    stalled) printf '🟢' ;;
  esac
}

# Record separators for @claude_agents, the per-actor listing bin/tmux-agents
# expands into one row each. ASCII RS/US rather than printable characters: a
# note is arbitrary text from a permission prompt or a question, and any
# printable delimiter would eventually appear inside one. That round trip
# through `tmux set-option` and back out of a `list-panes -F` format is the
# whole contract with the agent list — including over ssh, where the remote tmux
# expands the format. It is NOT byte-for-byte on every tmux: 3.4 stores them
# escaped (`\036`), so collect_rows in bin/tmux-agents normalises them back
# (agent-state.md). agent-state.test.sh pins the round trip on the pinned tmux.
readonly RS=$'\036'
readonly US=$'\037'

# Reduce the records to the four values the pane options carry, plus the listing.
# Kept separate from publishing so it can be re-run cheaply: it is all globs and
# `read`, no forks, which is what makes the verify loop below affordable.
derive() {
  best_state=""
  best_since=""
  best_note=""
  listing=""
  local best_rank=9 rank
  local f

  for f in "$state_dir"/main "$state_dir"/a_*; do
    read_entry "$f" || continue
    rank=$(rank_of "$e_state")
    [ "$rank" -eq 9 ] && continue
    listing="$listing$e_state$US$e_since$US$e_label$US$e_note$RS"
    # Rank first, then the oldest, then whichever entry actually says something.
    # The last clause is not cosmetic: several actors routinely enter a state
    # within the same second — Stop lands on the main thread while a worker is
    # already blocked — and with a pure `<` the main thread's noteless record
    # wins by being read first, hiding the one message that explains the glyph.
    if [ "$rank" -lt "$best_rank" ] ||
      { [ "$rank" -eq "$best_rank" ] && [ "${e_since:-0}" -lt "${best_since:-0}" ]; } ||
      { [ "$rank" -eq "$best_rank" ] && [ "${e_since:-0}" -eq "${best_since:-0}" ] &&
        [ -z "$best_note" ] && [ -n "$e_note" ]; }; then
      best_rank=$rank
      best_state=$e_state
      best_since=$e_since
      best_note=$e_note
      # Which actor is blocked matters more than the note when there are
      # several, so the label leads it. Truncation is applied after, on the
      # combined string, so the option can never exceed what a title can hold.
      [ -n "$e_label" ] && best_note="$e_label: $e_note"
      best_note=${best_note:0:120}
    fi
  done
}

# THIS RUNS CONCURRENTLY WITH ITSELF. Several subagents launched in one message
# fire SubagentStart at the same moment, so several copies of this hook derive
# and publish at once — and a scan that happens to miss a record that another
# copy has not written yet publishes a view short of an actor.
#
# Measured before the loop below existed: 16 concurrent starts published a short
# listing in 5 of 15 bursts, and 4 of those 5 stayed short afterwards. The
# staleness stuck because `.published` was written *before* the options, so the
# copy that set the options last could be the copy whose `.published` write
# landed first — leaving the file claiming the complete view while the pane held
# the short one, and every later event then skipped as a no-op. With a `waiting`
# record among the missing ones, that is the original bug back again: the glyph
# says busy while a dialog waits.
#
# The cure is to publish, then look again, and repeat while what the records say
# differs from what this copy last wrote. It converges without a lock: every
# copy writes its own record *before* deriving, so whichever copy sets the
# options last sees every record written before its scan, and any record written
# after it belongs to a copy that has yet to publish. The bound is a safety net
# against a pathological interleaving, not an expected path.
#
# Re-deriving is free (globs and `read`), so the loop costs nothing in the
# ordinary case: the second pass matches and returns.
publish() {
  local last="" pub prev attempt=0

  while [ "$attempt" -lt 5 ]; do
    attempt=$((attempt + 1))
    derive

    if [ -z "$best_state" ]; then
      clear_opts
      return 0
    fi

    pub="$best_state$US$best_since$US$best_note$US$listing"

    # What the records say still matches what this copy wrote: nothing has
    # changed underneath us, so the pane is up to date.
    [ "$pub" = "$last" ] && return 0

    # The fast path, and the reason the records are worth keeping at all: with
    # no subagent registered this process is the only writer, so the file is an
    # accurate record of what the pane holds and an unchanged state costs no
    # fork at all — where the previous version spent four on every batch.
    #
    # It is deliberately NOT consulted once subagents exist. Under concurrency
    # the file cannot represent what the pane holds (another copy may have
    # written it and then lost the race to set the options), and trusting it
    # there is exactly what made a stale glyph stick. A few tmux calls during a
    # multi-agent phase are cheap next to the agents themselves.
    if ! has_agents; then
      prev=""
      # Read with the builtin, not $(cat ...): a fork here would spend exactly
      # what this check exists to save. The record carries no newline, so `read`
      # reports EOF while still having filled prev.
      [ -f "$state_dir/.published" ] && IFS= read -r prev <"$state_dir/.published"
      [ "$prev" = "$pub" ] && return 0
    fi

    queue_set @claude_state "$best_state"
    queue_set @claude_glyph "$(glyph_of "$best_state")"
    queue_set @claude_since "$best_since"
    if [ -n "$best_note" ]; then
      queue_set @claude_note "$best_note"
    else
      queue_unset @claude_note
    fi
    queue_set @claude_agents "$listing"
    # The status line and the client title are only recomputed on redraw, and
    # status-interval is 30s (.tmux.conf) to keep #() fork rates low. Force the
    # redraw here so the glyph appears the moment the state changes, instead of
    # lowering that interval for everyone. Last in the chain: it fails on a
    # session with no client attached, and would drop anything queued after it.
    queue_cmd refresh-client -S
    queue_run
    # Written after the options, not before: the file must never claim more than
    # the pane actually got.
    printf '%s' "$pub" >"$state_dir/.published" 2>/dev/null || true
    last=$pub
  done
  return 0
}

clear_opts() {
  queue_unset @claude_state
  queue_unset @claude_glyph
  queue_unset @claude_since
  queue_unset @claude_note
  queue_unset @claude_agents
  queue_cmd refresh-client -S
  queue_run
  rm -f "$state_dir/.published" 2>/dev/null || true
}

case "$mode" in
  start)
    # SessionStart does two things. For a new session it drops whatever the
    # previous session in this pane left behind — a pane outlives the sessions
    # run in it, and this is the `clear` that used to be registered here. Not
    # for a compaction, which is the same session going on (below).
    #
    # And it publishes the join key for `claude agents --json`, which is the
    # supported way to read a session's live state ("read session state from a
    # script", agent-view docs) and the only source for the two transitions no
    # hook reports at all: a permission dialog that was answered, and a turn the
    # user interrupted. Neither fires anything — measured against 2.1.275, and
    # the documented event list has no event for either — so a state published
    # from hooks alone stays 🛑 for the whole of an approved long command, and
    # stays whatever it was until the next prompt after an interrupt.
    #
    # That CLI's rows carry `sessionId` and nothing about tmux, while $TMUX_PANE
    # is known only in here. The binding is therefore this hook's half of the
    # answer, and it is why it is a pane option rather than anything cleverer.
    #
    # And a RESUMED session opens `stalled` rather than blank. `claude
    # --continue` opens a conversation that already has a finished turn in it
    # and whose next move is yours — which is what `stalled` means — so the pane
    # should say so from the moment it opens. Otherwise a resumed session is
    # indistinguishable from an empty pane until you type something, which is
    # the wrong way round: the sessions worth finding again are precisely the
    # ones you left in the middle of something.
    #
    # Only `resume`. The other sources are not this:
    #   startup — a new conversation; there is nothing to have left unread.
    #   clear   — /clear, same thing.
    #   fork    — arguably the same case as resume; left out until it is
    #             actually wanted, since it is one word to add here.
    #
    # And `compact` is not a new session at all, so it neither clears nor
    # publishes. It fires after a manual /compact and MID-TURN after
    # auto-compaction, with the same session going on in the same pane. Clearing
    # made the glyph vanish from a live session until its next prompt -- for a
    # /compact, until you typed again -- and publishing `stalled` would paint 🟢
    # over a working one. The records stay, and the binding is only refreshed.
    #
    # Read with jq rather than matched in the string, and the reason outlives
    # the mode split: SessionEnd ALSO carries the literal "resume", as its
    # `reason` when the session ends because one was resumed elsewhere. A
    # `case "$json" in *resume*)` would publish `stalled` onto a pane whose
    # session just ended. `.source` is a different key, and only SessionStart
    # has one.
    #
    # One jq pass for both fields. A fork is affordable here: SessionStart runs
    # once per session plus once per compaction, rare next to the PostToolBatch
    # path this file is shaped around.
    # The payload is read before anything is cleared, because `compact` must
    # keep what the pane holds.
    session_id=
    start_source=
    read_stdin
    # The id is sanitised rather than trusted: it is expanded in tmux formats
    # and compared against CLI output, so anything but its own alphabet is
    # dropped. A payload with no id must leave no binding at all — an empty or
    # "null" one would match a row that does not exist.
    if [ -n "$json" ]; then
      {
        IFS= read -r session_id
        IFS= read -r start_source
      } < <(printf '%s' "$json" | jq -r '
        (.session_id // "" | gsub("[^A-Za-z0-9_.-]"; "")),
        (.source // "")
      ' 2>/dev/null)
    fi
    if [ "$start_source" != compact ]; then
      rm -rf "$state_dir" 2>/dev/null || true
      clear_opts
      unset_opt @claude_session_id
    fi
    [ -n "$session_id" ] && set_opt @claude_session_id "$session_id"
    if [ "$start_source" = resume ]; then
      record stalled
      publish
    fi
    ;;
  clear)
    rm -rf "$state_dir" 2>/dev/null || true
    clear_opts
    # Not part of clear_opts: publish() calls that whenever the last actor goes,
    # and the binding must outlive any state the session passes through. Only
    # the session ending unbinds it.
    #
    # SessionEnd only. The resume handling that used to sit here moved to
    # `start` when SessionStart got its own mode -- which also removes the trap
    # it documented, since SessionEnd carries the literal "resume" in its
    # `reason` and can no longer reach that branch at all.
    unset_opt @claude_session_id
    ;;
  busy)
    # Attribution costs a jq fork, so it is paid only when there is something to
    # attribute *to*. With no subagent registered the only actor is the main
    # thread, and this is the path that runs once per tool batch.
    has_agents && parse_agent
    record busy
    drop_pending
    publish
    ;;
  done)
    # Stop is the main thread's turn ending. It deliberately does NOT clear the
    # subagent entries: a backgrounded agent outlives the turn that launched it,
    # and dropping it here would hide exactly the agent most likely to need you.
    # SubagentStop is what removes an entry; a subagent that dies without firing
    # it (an interrupt fires nothing) leaves a stale `busy`, which only the
    # poller's `correct stalled`, a new session or SessionEnd clears (a
    # compaction does not).
    record stalled
    publish
    # Name the session for the tab bar and the sidebar (bin/agent-label.md).
    # Here because the end of a turn is when Claude Code has titled the
    # session, and once per turn is often enough for a title. In the
    # background and detached from the hook's output: a model call takes
    # seconds, and the turn must not wait on a label. Cached, so most turns
    # cost one short process.
    label_bin=${AGENT_LABEL_BIN:-$HOME/.local/bin/agent-label}
    if [ -x "$label_bin" ]; then
      "$label_bin" --pane "$TMUX_PANE" </dev/null >/dev/null 2>&1 &
    fi
    ;;
  subagent-start)
    parse_agent
    [ -n "$agent_id" ] || exit 0
    record busy
    publish
    ;;
  subagent-stop)
    parse_agent
    [ -n "$agent_id" ] || exit 0
    forget_actor
    publish
    ;;
  correct)
    # Not a hook. `tmux-agents --sync` calls this when `claude agents --json`
    # contradicts what the records say, which is the only source for the three
    # transitions no hook reports at all: a permission prompt being answered, a
    # dialog dismissed, and an interrupted turn. Without it a 🛑 published by
    # the Notification stays up for the whole of an approved long command.
    #
    # It goes through the records rather than writing the pane options directly,
    # and that is not fastidiousness. publish() skips the tmux calls when the
    # records match `.published`, so options written behind its back would make
    # the NEXT genuine transition a no-op: a second prompt re-recording the same
    # `waiting`, at the same timestamp, derives byte-identically to what
    # `.published` already holds, and the pane would keep the corrected ▶ with a
    # modal open. One writer for the records, one publisher for the options.
    #
    # The state comes from argv, so the vocabulary is re-checked here: the
    # caller is a separate script, and an unknown value reaching glyph_of would
    # publish a live state name with no glyph at all.
    case "${2:-}" in
      busy | stalled)
        # Away from blocked, so nothing may be left claiming it — including a
        # pending note, whose call the CLI has just told us was settled without
        # a prompt. Leaving it would attribute the next dialog to that call.
        # Idle goes further: no subagent counts as running, so none is kept.
        if [ "$2" = stalled ]; then forget_agents; else unblock_actors; fi
        drop_pending
        ;;
      waiting)
        # `asking` is the richer reading of the same CLI status: the question
        # text is the one thing no other surface carries. Per actor, like the
        # Notification path, because another actor being blocked says nothing
        # about this one.
        [ "$(current_state)" = "asking" ] && exit 0
        ;;
      *) exit 0 ;;
    esac
    # Bounded like every other caller's note. derive() truncates the aggregate
    # but the per-actor listing carries what record() stored, and the CLI's
    # `waitingFor` is arbitrary text.
    note=${3:-}
    record "$2" "${note:0:120}"
    publish
    ;;
  ask)
    # The matcher already restricts this to AskUserQuestion, so the tool name is
    # not re-checked; what the jq pass is for is the first question's text, which
    # is the only useful thing to put in the note (the Notification for the same
    # dialog carries a fixed, contentless message).
    read_stdin
    {
      IFS= read -r question
      IFS= read -r agent_id
      IFS= read -r agent_type
    } < <(printf '%s' "$json" | jq -r "$JQ_CLEAN"'
      (.tool_input.questions[0].question // "" | clean),
      (.agent_id // ""),
      (.agent_type // "" | gsub("[^A-Za-z0-9 ._:-]"; ""))
    ' 2>/dev/null)
    record asking "${question:0:120}"
    publish
    ;;
  permission)
    # Publishes nothing on purpose (see the pending-decision section): this is
    # only the record of *who* is about to be asked, for the anonymous
    # Notification that may or may not follow.
    #
    # The note names the tool and what it wants to run, which is strictly more
    # than the Notification can say — its message is the fixed, contentless
    # "Claude needs your permission" — so the agent list can show `Bash: rm -rf …`
    # instead. tool_input is arbitrary tool arguments, hence `clean` and the
    # tostring: a non-string field would otherwise make jq emit nothing at all.
    read_stdin
    [ -n "$json" ] || exit 0
    [ -d "$state_dir" ] || mkdir -p "$state_dir" 2>/dev/null || exit 0
    printf '%s' "$json" | jq -r "$JQ_CLEAN"'
      [(.agent_id // "" | gsub("[^A-Za-z0-9_.-]"; "")),
       (.agent_type // "" | gsub("[^A-Za-z0-9 ._:-]"; "")),
       ([(.tool_name // ""),
         ((.tool_input.command // .tool_input.description // .tool_input.file_path // "")
          | tostring)]
        | map(select(. != "")) | join(": ") | clean)]
      | join("|")' >"$pending_file" 2>/dev/null || true
    ;;
  notify)
    # Only the notification types that mean "this session is blocked on the
    # human" publish anything. auth_success / agent_completed and the
    # elicitation_* result types are informational and must not stick.
    #
    # The split is by how loudly the pane should shout:
    #   waiting (🛑)     — a modal is open; nothing moves until it is answered.
    #   needs_input (🛑) — a background agent is blocked on you somewhere else.
    #   stalled (🟢)     — the turn is over and the next move is the human's.
    #
    # `idle_prompt` is deliberately absent from both lists. It fires 60s after a
    # turn ends, which is a state the Stop hook has already published — so all
    # it could do is republish the same thing. It earned its keep only while
    # `done` and `stalled` were separate glyphs; once they merged it became a
    # no-op with a side effect.
    #
    # jq collapses whitespace runs so the message stays on one line (the reader
    # below is line-based), and one pass emits every field in a fixed order.
    read_stdin
    {
      IFS= read -r ntype
      IFS= read -r message
      IFS= read -r agent_id
      IFS= read -r agent_type
    } < <(printf '%s' "$json" | jq -r "$JQ_CLEAN"'
      (.notification_type // ""),
      (.message // "" | clean),
      (.agent_id // ""),
      (.agent_type // "" | gsub("[^A-Za-z0-9 ._:-]"; ""))
    ' 2>/dev/null)

    case "$ntype" in
      permission_prompt | elicitation_dialog | elicitation_url_dialog)
        # Whose dialog this is comes from the PermissionRequest that preceded
        # it, because the payload itself does not say. When there was none — an
        # MCP server's elicitation dialog raises no permission request — the
        # actor stays unset and the record lands on `main`, which is where such
        # a dialog almost always belongs.
        claim_pending
        # permission_prompt also fires for the AskUserQuestion dialog, with an
        # identical payload (see the header). `ask` has already published the
        # richer state by then, so this must not demote it to a bare 🛑. The
        # check is per actor: another actor being blocked says nothing about
        # this one, and the aggregate above already decides between them.
        [ "$(current_state)" = "asking" ] && exit 0
        [ -n "$pending_note" ] && message=$pending_note
        record waiting "${message:0:120}"
        publish
        ;;
      agent_needs_input)
        # A background/worker agent is blocked. Unlike the Stop transition this
        # carries a useful message ("<agent> needs your input"), so it publishes
        # rather than being folded into the Stop path. It must still not relabel
        # an actor whose own dialog is open as merely idle — that is the one
        # direction that loses information.
        #
        # Its own state rather than `stalled`, which is what it published until
        # the glyphs were split: "a worker is blocked on you" and "your turn
        # finished" are opposite answers to the only question the tab bar is
        # asked — is it worth going there — and one glyph cannot give both.
        case "$(current_state)" in
          asking | waiting) exit 0 ;;
        esac
        record needs_input "${message:0:120}"
        publish
        ;;
      *)
        exit 0
        ;;
    esac
    ;;
  *)
    exit 0
    ;;
esac

exit 0
