#!/bin/bash
# Exercises agent-state.sh against a real, throwaway tmux server.
#
# Real tmux rather than a stubbed `tmux` on $PATH: the whole contract of this
# hook is the four pane user options other things read (set-titles-string in
# .tmux.conf, bin/tmux-agents), so a stub would only assert that the script
# calls the commands it obviously calls, and would keep passing if tmux changed
# what `set-option -p` means. The server runs on its own -L socket with
# `-f /dev/null`, so it neither sees nor disturbs the user's tmux.
#
# The cases that matter most are the `notify` ones: the notification_type
# allow-list is a hard-coded string list against an upstream vocabulary, so it
# is the part most likely to rot silently. A type dropping off the list downgrades
# a blocked session to invisible; a type wrongly added makes a glyph stick forever.
#
# The precedence cases matter for the same reason. `asking` and `waiting` are
# reached by two different hooks that both fire for one AskUserQuestion dialog,
# and `agent_needs_input` can land on top of either — so the order in which
# states may overwrite each other is real logic, not an implementation detail,
# and getting it wrong is invisible until a pane shows the wrong glyph at 2am.
set -uo pipefail
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/../../../bin/tmux-test-guard.sh" || exit 2
# next_second, for the cases that need two one-second @claude_since stamps to
# differ.
# shellcheck source=bin/test-lib.sh
. "$(dirname "$0")/../../../bin/test-lib.sh" || exit 2

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/agent-state.sh"

if [[ ! -x "$HOOK" ]]; then
  printf 'FAIL: %s not found or not executable\n' "$HOOK"
  exit 1
fi

# Hard failure, not a skip: tmux is a baseline dependency of this repo
# (brewfiles/Brewfile-shell), and a test that skips itself is a green check
# proving nothing -- the same reason default.rules.test.sh is kept out of CI.
for tool in tmux jq; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    printf 'FAIL: %s is required to run this test\n' "$tool"
    exit 1
  fi
done

SOCK="agent-state-test-$$"
tmux -L "$SOCK" -f /dev/null new-session -d -s t 'sleep 600' || {
  printf 'FAIL: could not start the test tmux server\n'
  exit 1
}

# The hook keeps its per-actor records under $XDG_STATE_HOME, so the test needs
# its own — otherwise it writes into the state of the sessions the developer has
# open, and `clear` here would delete their records. Exported, because the hook
# reads it from the environment it is launched with.
XDG_STATE_HOME=$(mktemp -d)
export XDG_STATE_HOME
# The Stop transition starts bin/agent-label, which calls a model. A stub that
# only notes its arguments stands in, so no case here reaches the real one
# that `relink` puts in ~/.local/bin.
LABEL_CALLS="$XDG_STATE_HOME/label-calls"
AGENT_LABEL_BIN="$XDG_STATE_HOME/agent-label-stub"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\n' "$LABEL_CALLS" >"$AGENT_LABEL_BIN"
chmod +x "$AGENT_LABEL_BIN"
export AGENT_LABEL_BIN

trap 'tmux -L "$SOCK" kill-server 2>/dev/null; rm -rf "$XDG_STATE_HOME"' EXIT

PANE=$(tmux -L "$SOCK" list-panes -F '#{pane_id}' | head -1)
# $TMUX is what makes the hook's bare `tmux` calls land on the test server:
# a tmux client resolves its socket from the first field of this variable.
TMUX_ENV=$(tmux -L "$SOCK" display-message -p '#{socket_path},#{pid},0')

pass=0
fail=0

ok() {
  pass=$((pass + 1))
  printf '  ok   %s\n' "$1"
}
# A failure names its section. Most assertions here are made through assert_opt,
# whose message can only describe a value -- "@claude_state want=[waiting]
# got=[busy]" says nothing about which of the twenty-odd scenarios produced it,
# and this file is one long script rather than a set of named cases.
bad() {
  fail=$((fail + 1))
  printf '  FAIL [%s] %s\n' "$current_section" "$1"
}

# Sections are also the reset point. Every one of them starts from a pane and a
# record set that are empty, so a case cannot silently inherit state from the
# case above it -- which used to mean four stale pane options and now means a
# whole set of subagent records. Cases that want to build on something set it up
# themselves, below the header.
current_section="<none>"
section() {
  current_section=$1
  run clear
  printf -- '-- %s --\n' "$1"
}

# show-options prints a trailing newline and the glyph carries a meaningful
# trailing space, so a bare $(...) would eat exactly the character under test.
# The sentinel dot preserves it across the substitution.
get_opt() {
  local v
  v=$(
    tmux -L "$SOCK" show-options -p -t "$PANE" -qv "$1"
    printf .
  )
  v=${v%.}
  printf '%s' "${v%$'\n'}"
}

run() {
  local mode=$1 stdin=${2-}
  printf '%s' "$stdin" | TMUX="$TMUX_ENV" TMUX_PANE="$PANE" "$HOOK" "$mode"
}

assert_opt() {
  local name=$1 want=$2 got
  got=$(get_opt "$name")
  if [[ "$got" == "$want" ]]; then
    ok "$name = [$want]"
  else
    bad "$name want=[$want] got=[$got]"
  fi
}

assert_exit_zero() {
  local label=$1 status=$2
  if [[ "$status" -eq 0 ]]; then
    ok "exit 0: $label"
  else
    bad "exit $status (want 0): $label"
  fi
}

# The record separators inside @claude_agents. Up here with the builders rather
# than beside the multi-actor cases that read them most: `set -u` turns a
# reference made ABOVE the definition into a fatal error that takes the whole
# suite down, so a section added earlier than they used to sit could not assert
# on a record at all.
RS=$'\036'
US=$'\037'

notify_json() { jq -cn --arg t "$1" --arg m "${2-}" '{notification_type:$t, message:$m}'; }

# A payload from inside a subagent: $1 agent_id, $2 agent_type, and optionally
# $3 notification_type / $4 message. Defined up here with the other builders,
# not beside the multi-actor cases that use it most: a helper defined below its
# first caller makes that caller silently do nothing — `command not found` goes
# to stderr, the hook is never invoked, and the assertion passes on the pane's
# leftover state.
agent_json() {
  jq -cn --arg id "$1" --arg t "$2" --arg n "${3-}" --arg m "${4-}" \
    '{agent_id:$id, agent_type:$t}
     + (if $n == "" then {} else {notification_type:$n} end)
     + (if $m == "" then {} else {message:$m} end)'
}

# A PermissionRequest payload: $1 agent_id, $2 agent_type, $3 tool, $4 command.
# Empty agent_id is the main thread, which is how the real payload says it.
permission_json() {
  jq -cn --arg id "${1-}" --arg t "${2-}" --arg tool "${3-}" --arg cmd "${4-}" \
    '{hook_event_name:"PermissionRequest", tool_name:$tool, tool_input:{command:$cmd}}
     + (if $id == "" then {} else {agent_id:$id} end)
     + (if $t == "" then {} else {agent_type:$t} end)'
}

# One permission prompt, as Claude Code really delivers it: PermissionRequest
# carries who and what, then an ANONYMOUS Notification says a modal is open.
# Every fixture below goes through this rather than putting an agent_id in the
# notification, because no version of Claude Code has ever sent one there.
prompt_for() { # $1 agent_id, $2 agent_type, $3 tool, $4 command
  run permission "$(permission_json "${1-}" "${2-}" "${3-}" "${4-}")"
  run notify "$(notify_json permission_prompt 'Claude needs your permission')"
}

section "no tmux context: publishes nothing, never fails"
out=$(TMUX='' TMUX_PANE='' "$HOOK" busy 2>&1)
assert_exit_zero "TMUX unset" $?
if [[ -z "$out" ]]; then ok "no output without tmux"; else bad "unexpected output: $out"; fi
out=$(TMUX="$TMUX_ENV" TMUX_PANE='' "$HOOK" busy 2>&1)
assert_exit_zero "TMUX_PANE unset" $?
assert_opt @claude_state ''

section "busy"
run busy
assert_exit_zero "busy" $?
assert_opt @claude_state busy
# The separator is per-glyph, not uniform: 🛑 🟢 are emoji-presentation and
# already two cells wide, so only the narrow ▶ carries a trailing space.
# Pinned exactly, because the title format concatenates it blind.
assert_opt @claude_glyph '▶ '
since=$(get_opt @claude_since)
now=$(date +%s)
if [[ "$since" =~ ^[0-9]+$ ]] && ((now - since >= 0 && now - since < 60)); then
  ok "@claude_since is a fresh epoch"
else
  bad "@claude_since not a fresh epoch: [$since]"
fi

section "notify: types that mean 'a dialog is open'"
for t in permission_prompt elicitation_dialog elicitation_url_dialog; do
  run clear
  run notify "$(notify_json "$t" "waiting on $t")"
  got=$(get_opt @claude_state)
  if [[ "$got" == waiting ]]; then ok "$t -> waiting"; else bad "$t -> [$got], want waiting"; fi
done
assert_opt @claude_glyph '🛑'

section "notify: a background agent blocked on the human"
# Its own state, not `stalled`, which it shared until the glyphs were split.
# The two answer the one question the tab bar is asked — is it worth going
# there — in opposite directions, so a shared glyph made the answer unreadable:
# some 🔘 wanted you and some did not.
run clear
run notify "$(notify_json agent_needs_input 'reviewer needs your input')"
assert_opt @claude_state needs_input
assert_opt @claude_glyph '🛑'
assert_opt @claude_note 'reviewer needs your input'

# ...and it outranks a busy actor, for the same reason `waiting` does: a worker
# blocked on you is not progress, whatever else the pane is doing. Pinned
# because the rank table is the only thing that says so, and getting it wrong
# is silent — the pane would simply keep showing ▶.
run clear
run subagent-start "$(agent_json A Explore)"
run busy "$(agent_json A Explore)"
run notify "$(notify_json agent_needs_input 'a worker wants you')"
assert_opt @claude_state needs_input
assert_opt @claude_glyph '🛑'

# ...and loses to an actor with a dialog open. Both halves are needed because
# the new rank was inserted BETWEEN them, and each half alone permits the
# inversion: swap the two ranks and the case above still passes.
#
# This is the only place the waiting/needs_input order is observable. The
# same-actor guard a few lines down never reaches the ranking — it returns
# early on `current_state`, before a record is written — so it would stay green
# through an inverted table. Two actors are what make the comparison happen.
run clear
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'rm -rf /tmp/x'
run notify "$(notify_json agent_needs_input 'a worker wants you')"
assert_opt @claude_state waiting
assert_opt @claude_glyph '🛑'

section "permission: records who is asking, publishes nothing"
# PermissionRequest fires BEFORE the permission rules are applied, so it is not
# proof that a dialog opened: an allow-rule (or auto mode) settles most calls
# with no prompt at all. Publishing from it would paint 🛑 over every
# auto-approved long-running command until it finished, which is the failure
# this whole change exists to remove — so it must stay silent and leave only a
# note for the Notification to claim.
run busy
run permission "$(permission_json '' '' Bash 'rm -rf /tmp/x')"
assert_exit_zero "permission" $?
assert_opt @claude_state busy
assert_opt @claude_note ''
# ...and the note it left is what the Notification then publishes, in place of
# the contentless "Claude needs your permission" the Notification itself carries.
run notify "$(notify_json permission_prompt 'Claude needs your permission')"
assert_opt @claude_state waiting
assert_opt @claude_note 'Bash: rm -rf /tmp/x'

# tool_input is whatever arguments the tool takes, so the note has to be built
# from a shape this hook does not control — an Edit prompt carries file_path and
# no command, an MCP tool can carry anything at all. If that jq pass emits
# nothing the pending record is empty, attribution silently falls back to `main`,
# and the bug this mode exists to fix is back with every test still green. So
# what is pinned here is the ATTRIBUTION surviving, not the wording of the note.
for shape in '{"tool_name":"Edit","tool_input":{"file_path":"/tmp/f"}}' \
  '{"tool_name":"Bash","tool_input":{"command":{"nested":["not","a","string"]}}}' \
  '{"tool_name":"mcp__srv__do","tool_input":{}}' \
  '{"tool_name":"Bash"}'; do
  run clear
  run subagent-start "$(agent_json A Explore)"
  run busy "$(agent_json A Explore)"
  run permission "$(jq -c '. + {agent_id:"A", agent_type:"Explore"}' <<<"$shape")"
  run notify "$(notify_json permission_prompt 'Claude needs your permission')"
  run busy # the main thread, which is not the actor that was asked
  got=$(get_opt @claude_state)
  if [[ "$got" == waiting ]]; then
    ok "attributed to the subagent despite tool_input ${shape:0:40}"
  else
    bad "tool_input ${shape:0:40}… lost the attribution: state=[$got]"
  fi
done

run clear
run busy
run permission 'not json at all'
assert_exit_zero "permission with malformed stdin" $?
assert_opt @claude_state busy
run notify "$(notify_json permission_prompt 'Claude needs your permission')"
# Falls back to the notification's own message rather than publishing nothing:
# a 🛑 with a poor note beats a dialog with no glyph.
assert_opt @claude_state waiting
assert_opt @claude_note 'Claude needs your permission'

section "ask: the AskUserQuestion dialog"
run clear
run ask '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which  glyph\nwins?"},{"question":"ignored"}]}}'
assert_exit_zero "ask" $?
assert_opt @claude_state asking
assert_opt @claude_glyph '🛑'
# The first question only, whitespace collapsed: @claude_note is read back on a
# single line by bin/tmux-agents.
assert_opt @claude_note 'Which glyph wins?'

run clear
run ask 'not json at all'
assert_exit_zero "ask with malformed stdin" $?
# Still publishes: the dialog *is* open regardless of what jq made of the input,
# and a missing glyph is a worse failure than a missing note.
assert_opt @claude_state asking
assert_opt @claude_note ''

section "precedence: nothing may demote an open dialog"
# One AskUserQuestion dialog fires PreToolUse *and*, after a delay, a
# permission_prompt Notification indistinguishable from a tool's. Verified
# against 2.1.247: both send {"notification_type":"permission_prompt",
# "message":"Claude needs your permission"}. The richer state must survive.
run clear
run ask '{"tool_input":{"questions":[{"question":"keep me"}]}}'
run notify "$(notify_json permission_prompt 'Claude needs your permission')"
assert_opt @claude_state asking
assert_opt @claude_glyph '🛑'
assert_opt @claude_note 'keep me'

for from in asking waiting; do
  run clear
  if [[ "$from" == asking ]]; then
    run ask '{"tool_input":{"questions":[{"question":"q"}]}}'
  else
    run notify "$(notify_json permission_prompt 'perm')"
  fi
  run notify "$(notify_json agent_needs_input 'a worker wants you')"
  got=$(get_opt @claude_state)
  if [[ "$got" == "$from" ]]; then
    ok "agent_needs_input does not demote $from"
  else
    bad "agent_needs_input demoted $from -> [$got]"
  fi
done

# idle_prompt is not in the allow-list at all. It fires 60s after a turn ends,
# by which point Stop has already published `stalled`; republishing would only
# restamp @claude_since and reset the agent list's age column to 0s. Pinned here
# because "it does nothing" is indistinguishable from "someone deleted the
# branch" unless a test says the nothing is deliberate.
run 'done'
since_before=$(get_opt @claude_since)
run notify "$(notify_json idle_prompt 'Claude is waiting for your input')"
assert_opt @claude_state stalled
if [[ "$(get_opt @claude_since)" == "$since_before" ]]; then
  ok "idle_prompt leaves @claude_since alone"
else
  bad "idle_prompt restamped @claude_since"
fi
assert_opt @claude_note ''

# And answering the dialog clears it, whichever state it was in.
for from in asking waiting; do
  run clear
  if [[ "$from" == asking ]]; then
    run ask '{"tool_input":{"questions":[{"question":"q"}]}}'
  else
    run notify "$(notify_json permission_prompt 'perm')"
  fi
  run busy
  got=$(get_opt @claude_state)
  if [[ "$got" == busy ]]; then ok "busy clears $from"; else bad "busy left $from as [$got]"; fi
done

section "notify: informational types must not stick"
# Set busy first: the bug this guards is an informational notification
# overwriting a live state, not merely failing to set one.
for t in auth_success agent_completed idle_prompt elicitation_result elicitation_url_result '' unknown_future_type; do
  run busy
  run notify "$(notify_json "$t" "informational")"
  status=$?
  got=$(get_opt @claude_state)
  if [[ "$got" == busy && "$status" -eq 0 ]]; then
    ok "${t:-<empty>} left state untouched"
  else
    bad "${t:-<empty>} -> state=[$got] exit=$status, want busy/0"
  fi
done

section "notify: message handling"
run clear
run notify "$(notify_json permission_prompt $'Bash command\n  wants   to run\trm -rf')"
assert_opt @claude_note 'Bash command wants to run rm -rf'

run clear
long=$(printf 'x%.0s' {1..300})
run notify "$(notify_json permission_prompt "$long")"
note=$(get_opt @claude_note)
if [[ ${#note} -eq 120 ]]; then ok "note truncated to 120 chars"; else bad "note length ${#note}, want 120"; fi

# The PostToolBatch path: once the prompt is answered the note is stale, and a
# stale note in the agent list is worse than none.
run busy
assert_opt @claude_note ''
assert_opt @claude_state busy

section "notify: malformed input degrades quietly"
run busy
run notify 'not json at all'
assert_exit_zero "malformed stdin" $?
assert_opt @claude_state busy
run busy
run notify ''
assert_exit_zero "empty stdin" $?
assert_opt @claude_state busy

section "done: the Stop transition publishes stalled"
run 'done'
assert_exit_zero 'done' $?
assert_opt @claude_state stalled
assert_opt @claude_glyph '🟢'

section "done: the Stop transition asks agent-label to name this pane"
rm -f "$LABEL_CALLS"
run 'done'
# In the background, so it may land a moment after the hook returns.
for _ in $(seq 1 40); do
  [ -s "$LABEL_CALLS" ] && break
  sleep 0.05
done
if [ "$(cat "$LABEL_CALLS" 2>/dev/null)" = "--pane $PANE" ]; then
  ok "agent-label --pane $PANE"
else
  bad "agent-label calls want=[--pane $PANE] got=[$(cat "$LABEL_CALLS" 2>/dev/null)]"
fi
rm -f "$LABEL_CALLS"
run busy
# Nothing observable decides an absence here: a spawn would be the hook's last
# act, after it has returned. A short fixed window is the honest remainder.
sleep 0.2
if [ -e "$LABEL_CALLS" ]; then
  bad "busy started agent-label: [$(cat "$LABEL_CALLS")]"
else
  ok "busy does not start agent-label"
fi

section "clear"
run notify "$(notify_json permission_prompt 'something')"
run clear
assert_exit_zero "clear" $?
for opt in @claude_state @claude_glyph @claude_since @claude_note; do
  assert_opt "$opt" ''
done

section "start: binds the pane to the session id"
# `claude agents --json` is the supported way to read a session's live state
# ("read session state from a script", agent-view docs), and it is the only
# source for the two transitions no hook reports at all: a permission dialog
# that was answered, and an interrupted turn. Its rows carry `sessionId` and say
# nothing about tmux, while only a hook knows $TMUX_PANE -- so SessionStart
# publishes the join key that connects the two.
run start "$(jq -cn '{hook_event_name:"SessionStart", session_id:"abc-123"}')"
assert_exit_zero "start" $?
assert_opt @claude_session_id abc-123

# The pane outlives the session in it, so start must still drop what the
# previous session left there -- that is what SessionStart did before.
run notify "$(notify_json permission_prompt 'left over')"
run start "$(jq -cn '{session_id:"def-456"}')"
assert_opt @claude_state ''
assert_opt @claude_note ''
assert_opt @claude_session_id def-456

# start clears the records too, not just the options. A subagent the previous
# session left registered here would otherwise come back on the next publish and
# outrank the new session's own state -- busy masking a blocked pane, which is
# the bug the per-actor records were introduced to fix in the first place.
# Matched on the agent *type*, not the id: the id names the record file and
# never appears in @claude_agents, so a check for it would pass whether or not
# the record survived -- which is what the first version of this case did.
run subagent-start "$(agent_json GHOST GhostActor)"
run start "$(jq -cn '{session_id:"def-456"}')"
run busy
if [[ "$(get_opt @claude_agents)" == *GhostActor* ]]; then
  bad "a previous session's actor survived start"
else
  ok "start drops the previous session's actor records"
fi

# The id reaches a tmux format and is compared against `claude agents --json`
# output, so it is sanitised rather than trusted. Dropping the gsub is invisible
# to every other assertion here.
run start "$(jq -cn '{session_id:"a b;$(id)-9"}')"
assert_opt @claude_session_id 'abid-9'

run start "$(jq -cn '{session_id:"def-456"}')"

# The regression that would break the join silently: publish() clears the state
# options whenever the last actor goes, and the binding must survive that. It
# belongs to the session, not to any state the session happens to be in.
run subagent-start "$(agent_json A Explore)"
run subagent-stop "$(agent_json A Explore)"
assert_opt @claude_state ''
assert_opt @claude_session_id def-456

# SessionEnd is the only thing that unbinds it.
run clear
assert_opt @claude_session_id ''

# No id in the payload must leave no binding, rather than an empty or literal
# "null" one that a consumer would match against a row that does not exist.
run start "$(jq -cn '{hook_event_name:"SessionStart"}')"
assert_opt @claude_session_id ''
run start 'not json at all'
assert_exit_zero "start with malformed stdin" $?
assert_opt @claude_session_id ''
section "start: a resumed session opens stalled, the others open blank"
# `claude --continue` reopens a conversation that already has a finished turn
# in it, so the pane should say so from the start rather than look like an
# empty shell until you type. SessionStart carries which it was in `.source`.
start_json() { jq -cn --arg s "$1" '{hook_event_name:"SessionStart", source:$s}'; }

run notify "$(notify_json permission_prompt 'something')"
run subagent-start "$(agent_json GHOST GhostActor)"
run start "$(start_json resume)"
assert_exit_zero "start resume" $?
assert_opt @claude_state stalled
assert_opt @claude_glyph '🟢'
# The records from the previous session are still wiped first: what is
# published is one fresh `stalled` on main, not whatever the pane was left
# holding. Pinned through @claude_agents, where the ghost subagent would show
# as a second record; main's own record is overwritten either way, so it alone
# could not tell.
agents=$(get_opt @claude_agents)
if [[ "$(grep -c . <<<"${agents//$'\036'/$'\n'}")" -eq 1 ]]; then
  ok "resume publishes exactly one record"
else
  bad "resume left extra records: [${agents//$'\036'/ | }]"
fi

# The other sources are new conversations with nothing to read, so they open
# blank. compact is not one of them: see its own section below.
for src in startup clear fork; do
  run busy
  run start "$(start_json "$src")"
  got=$(get_opt @claude_state)
  if [[ -z "$got" ]]; then ok "source=$src opens blank"; else bad "source=$src -> [$got], want blank"; fi
done

# ...and they drop the records, not just the options. start clears the options
# itself, so they read blank either way; only the next publish shows whether a
# previous session's actor survived. Since compact now skips the wipe, this is
# what keeps the skip from spreading to the sources that must not have it -- the
# payload-less and unparsable ones included.
for payload in "$(start_json startup)" "$(start_json clear)" "$(start_json fork)" '' 'not json at all'; do
  run subagent-start "$(agent_json GHOST GhostActor)"
  run busy
  run start "$payload"
  run busy
  agents=$(get_opt @claude_agents)
  if [[ "$agents" != *GhostActor* && "$(grep -c . <<<"${agents//$'\036'/$'\n'}")" -eq 1 ]]; then
    ok "start [${payload:-<none>}] drops the previous session's records"
  else
    bad "start [${payload:-<none>}] left records: [${agents//$'\036'/ | }]"
  fi
done
run clear

# A clearing start also drops the previous session's binding when its own
# payload names no id. Since compact keeps the binding, the unbind sits behind
# that check; the pane must not report the old id to `tmux-agents --sync`, which
# would correct it from a session that is gone.
for payload in "$(start_json startup)" 'not json at all'; do
  run start "$(jq -cn '{session_id:"old-1", source:"startup"}')"
  run start "$payload"
  assert_opt @claude_session_id ''
done

# SessionEnd carries the literal string "resume" too -- as `reason`, when the
# session ends because one was resumed elsewhere. Reading `.source` with jq is
# what keeps the two apart; a substring match on the payload would light up a
# pane whose session had just ended. SessionEnd lands on `clear` and cannot
# reach that branch at all now, so the payload is aimed at `start` as well --
# that is the mode a future substring match would be written in.
run busy
run clear '{"hook_event_name":"SessionEnd","reason":"resume"}'
assert_opt @claude_state ''
run busy
run start '{"hook_event_name":"SessionEnd","reason":"resume"}'
assert_opt @claude_state ''

# ...and a payload-less invocation of either still just clears.
run busy
run clear
assert_opt @claude_state ''
run busy
run start
assert_opt @claude_state ''

# A payload jq cannot parse must clear and say nothing, not fail. This hook's
# first promise is that it never blocks the session, and these are the two modes
# whose failure would be invisible twice over -- they run at the session
# boundaries, before there is any glyph to notice missing.
run busy
run start 'not json at all'
assert_exit_zero "start with an unparsable payload" $?
assert_opt @claude_state ''
run busy
run clear 'not json at all'
assert_exit_zero "clear with an unparsable payload" $?
assert_opt @claude_state ''

section "start: a compaction keeps the pane"
# compact is not a new conversation: the same session goes on in the same pane,
# after a manual /compact or MID-TURN after auto-compaction. Clearing here made
# the glyph vanish from a live session until its next prompt, and publishing
# `stalled` would paint the finished-turn glyph over a working one.
compact_json() { jq -cn --arg id "$1" '{hook_event_name:"SessionStart", source:"compact"} + (if $id == "" then {} else {session_id:$id} end)'; }

# Mid-turn: a busy main thread with a subagent running.
run start "$(jq -cn '{session_id:"cmp-1", source:"startup"}')"
run busy
since_main=$(get_opt @claude_since)
run subagent-start "$(agent_json A Explore)"
run start "$(compact_json cmp-1)"
assert_opt @claude_state busy
assert_opt @claude_glyph '▶ '
# The options alone cannot show the records survived: compact publishes
# nothing, so they are whatever the last publish left. The next batch publishes
# from the records, and a wiped directory would lose the subagent and restamp
# main -- invisible within the second, hence the wait.
next_second "$since_main"
run busy
if [[ "$(get_opt @claude_agents)" == *Explore* ]]; then
  ok "the next publish after compact still lists the subagent"
else
  bad "compact dropped the subagent record: [$(get_opt @claude_agents)]"
fi
assert_opt @claude_since "$since_main"

# The binding is kept when the payload names no session, and refreshed from it
# when it names one.
run start "$(compact_json '')"
assert_opt @claude_session_id cmp-1
run start "$(compact_json cmp-2)"
assert_opt @claude_session_id cmp-2

# After a manual /compact on an idle pane -- the case that was reported: the
# finished turn's glyph stays.
run clear
run start "$(start_json resume)"
run start "$(compact_json cmp-2)"
assert_opt @claude_state stalled
assert_opt @claude_glyph '🟢'

section "correct: the poller's answer overrides the records"
# `correct` is the half of the fix hooks cannot supply. Three transitions fire
# no hook at all -- a permission prompt being answered, a dialog dismissed, an
# interrupted turn -- so `tmux-agents --sync` asks `claude agents --json` and
# calls this when the live answer contradicts what the records say.
#
# It takes its state on the command line, not on stdin, so run() (mode, stdin)
# cannot express it. </dev/null matters: nothing here reads stdin, and a hook
# invoked from a poller has no pipe on it.
run_correct() {
  TMUX="$TMUX_ENV" TMUX_PANE="$PANE" "$HOOK" correct "$@" </dev/null
}

run notify "$(notify_json permission_prompt 'Claude needs your permission')"
assert_opt @claude_state waiting
run_correct busy
assert_exit_zero "correct busy" $?
assert_opt @claude_state busy
assert_opt @claude_glyph '▶ '
# The note described the block that is now over, so it must go with it.
assert_opt @claude_note ''

run clear
run notify "$(notify_json permission_prompt 'Claude needs your permission')"
run_correct stalled
assert_opt @claude_state stalled
assert_opt @claude_glyph '🟢'

# The other direction: a dialog the hooks have not published yet. The
# Notification for a permission prompt arrives a measured 6s after the modal
# opens (see agent-state.md), and never at all when it is answered sooner, so
# without this neither the tab bar nor the sidebar shows red for a dialog that
# is open; only prefix + A, which corrects its own rows, would find it.
run clear
run busy
run_correct waiting 'Bash: rm -rf /tmp/x'
assert_opt @claude_state waiting
assert_opt @claude_glyph '🛑'
assert_opt @claude_note 'Bash: rm -rf /tmp/x'

# The note reaching `correct` is the ONE piece of free text in this file that has
# not been through JQ_CLEAN: it comes from `claude agents --json`'s waitingFor by
# way of bin/tmux-agents, whose jq hands it over with `@tsv` -- and @tsv escapes
# only tab, newline, carriage return and backslash. A control character therefore
# survives the trip, and RS is the one that matters: records inside
# @claude_agents are separated by it, so a note carrying one splits its own record
# and the agent list renders a phantom row whose state is the tail of the note. That
# was verified and fixed for every hook path; this path arrived later and reached
# record() around the side of it.
#
# Not a hypothetical source: waitingFor can carry an MCP elicitation message,
# which comes from whichever server raised it.
run clear
run busy
run_correct waiting "$(printf 'holds%san%sRS' "$RS" "$US")"
listing=$(get_opt @claude_agents)
case $listing in
  *"$RS"*"$RS"*) bad "a control character in the note split the record: [$listing]" ;;
  *"$US"*"$US"*"$US"*"$US"*) bad "a US in the note added a field: [$listing]" ;;
  *'holds an RS'*) ok "a control character in the note is cleaned, not left to split the record" ;;
  *) bad "the note did not survive cleaning at all: [$listing]" ;;
esac
assert_opt @claude_note 'holds an RS'

# A correction goes through record(), so it inherits record()'s rule: the
# timestamp is when the actor ENTERED the state, and re-confirming a state does
# not restamp it. That matters here because the flagship case reaches exactly
# it -- main is already `busy` while a subagent holds the `waiting` the CLI
# contradicts -- and the pane really has been busy since the earlier moment.
#
# bin/tmux-agents' correct_rows stamps a corrected row with `now` instead,
# because the CLI publishes no timestamp of its own -- but only prefix + A reads
# that stamp, to pick a row; --sync passes on only the state and note, so no
# age shown anywhere disagrees with this one.
run clear
run busy
old=$(get_opt @claude_since)
run_correct busy
if [[ "$(get_opt @claude_since)" == "$old" ]]; then
  ok "re-confirming a state does not restamp @claude_since"
else
  bad "@claude_since restamped on a same-state correction: was [$old], now [$(get_opt @claude_since)]"
fi

# The vocabulary belongs to this hook, not to its caller. A state it does not
# know must leave the pane alone rather than reach glyph_of and publish an empty
# glyph against a live state name.
run clear
run notify "$(notify_json permission_prompt 'something')"
for bogus in shell '' 'busy; rm -rf /'; do
  run_correct "$bogus"
  got=$(get_opt @claude_state)
  if [[ "$got" == waiting ]]; then ok "correct [$bogus] is ignored"; else bad "correct [$bogus] published [$got]"; fi
done
run_correct
assert_exit_zero "correct with no state at all" $?
assert_opt @claude_state waiting

# THE CASE THIS MODE WAS ADDED FOR. A prompt raised inside a subagent files a
# `waiting` record against that subagent, and nothing clears it when the prompt
# is approved -- the main thread parked on "Waiting for N background agents"
# fires no hook at all. Correcting only `main` would leave the aggregate at
# waiting and the tab red for the whole run, which is the bug rather than the
# fix, so a correction away from blocked has to reach every actor.
#
# All THREE blocked states are exercised, one fixture each, because the case
# list in unblock_actors is the kind of thing a later state quietly misses:
# `needs_input` was added to the vocabulary after bin/tmux-agents' matching
# list was written, was not added there, and left exactly that state stuck red.
# Nothing but a fixture per state notices.
for blocked in waiting needs_input asking; do
  run clear
  run busy
  run subagent-start "$(agent_json A1 Worker)"
  case $blocked in
    waiting) prompt_for A1 Worker Bash 'rm -rf /' ;;
    needs_input) run notify "$(agent_json A1 Worker agent_needs_input 'Worker needs your input')" ;;
    asking) run ask '{"tool_name":"AskUserQuestion","agent_id":"A1","agent_type":"Worker","tool_input":{"questions":[{"question":"which one?"}]}}' ;;
  esac
  got=$(get_opt @claude_state)
  if [[ "$got" == "$blocked" ]]; then ok "a subagent holding $blocked blocks the pane"; else bad "fixture for $blocked published [$got]"; fi
  run_correct busy
  assert_opt @claude_state busy
  assert_opt @claude_glyph '▶ '
  listing_of_agents=$(get_opt @claude_agents)
  # Demoted to `busy`, and the state is named rather than merely checked for the
  # absence of the old one: demoting to `stalled` instead would leave main's
  # `busy` winning the aggregate, so every assertion above would still pass.
  #
  # Not deleted, either. has_agents is what makes the hot path pay for jq, so
  # forgetting a live subagent sends its next PostToolBatch to `main` -- the
  # misattribution this file is shaped to avoid.
  #
  # The subagent's OWN record is picked out first. A pattern over the whole
  # listing cannot express this: main's record is `busy` too, so
  # `*busy${US}*${US}Worker${US}*` matches across the record boundary and passes
  # whatever state the subagent was left in -- which it duly did, until a
  # mutation to `stalled` was tried against it.
  worker=""
  while IFS= read -r entry; do
    case $entry in *"${US}Worker${US}"*) worker=$entry ;; esac
  done <<<"${listing_of_agents//$RS/$'\n'}"
  case $worker in
    "busy${US}"*) ok "the subagent's $blocked is demoted to busy, keeping its label" ;;
    '') bad "$blocked: the subagent was forgotten: [$listing_of_agents]" ;;
    *) bad "$blocked was not demoted to busy: [$worker]" ;;
  esac
done

# The opposite answer, and the opposite treatment. A subagent interrupted by the
# user fires no SubagentStop -- an interrupt fires no hook at all -- so its `busy`
# record outlives it, outranks main's `stalled`, and holds the tab at ▶ until the
# session ends. Seen on a real pane: main `stalled` from Stop, one interrupted
# general-purpose record `busy` behind it, for as long as the tab stayed open.
#
# `stalled` reaches this mode only when the CLI says idle (or shell, which refines
# it), and the CLI computes busy as `isLoading || delegatedActive`, where
# delegatedActive covers every running subagent task. So the reason `busy`
# demotes instead of deleting -- a live subagent's next batch landing on main --
# does not arise for an ordinary subagent. Deleted, then, not demoted: a demoted
# `busy` is exactly the record that sticks.
#
# A blocked leftover too, not only a busy one: interrupting while a subagent's
# dialog is open leaves its `waiting`, and demoting that to `busy` is the same
# stuck ▶ by another route. forget_agents must not care which state it removes.
for leftover in busy waiting; do
  run clear
  run busy
  run subagent-start "$(agent_json A1 Worker)"
  if [[ $leftover == waiting ]]; then prompt_for A1 Worker Bash 'rm -rf /'; fi
  run 'done'
  run_correct stalled
  assert_opt @claude_state stalled
  assert_opt @claude_glyph '🟢'
  listing=$(get_opt @claude_agents)
  case $listing in
    *"${US}Worker${US}"*) bad "an idle session still lists its $leftover subagent: [$listing]" ;;
    *) ok "an idle session's leftover $leftover subagent is forgotten" ;;
  esac
  # Forgotten in the store, not just hidden from the aggregate: a record left on
  # disk would come straight back on the pane's next publish.
  run busy
  run 'done'
  got=$(get_opt @claude_state)
  if [[ "$got" == stalled ]]; then
    ok "the forgotten $leftover subagent does not come back on the next busy/done"
  else
    bad "the forgotten $leftover subagent came back: the pane is [$got]"
  fi
done

# A pending note belongs to a call that was about to be asked about. Once the
# CLI says nothing is blocked, that call was settled without a prompt, and
# leaving the note would attribute the NEXT dialog to it. Both corrections away
# from blocked take different paths through the actors, and must both drop it.
for away in busy stalled; do
  run clear
  run busy
  run permission "$(permission_json '' '' Bash 'auto-approved')"
  run_correct "$away"
  run notify "$(notify_json permission_prompt 'Claude needs your permission')"
  assert_opt @claude_note 'Claude needs your permission'
done

# The note is bounded here like every other caller's. The CLI's `waitingFor` is
# arbitrary text, and derive() truncates only the AGGREGATE note -- the per-actor
# listing carries what record() stored -- so an unbounded note would reach
# @claude_agents whole, which no other path allows.
run clear
run busy
long=$(printf 'x%.0s' $(seq 1 300))
run_correct waiting "$long"
note=$(get_opt @claude_note)
if [[ "${#note}" -eq 120 ]]; then ok "a long correction note is truncated to 120"; else bad "note is ${#note} characters, want 120"; fi
listing=$(get_opt @claude_agents)
if [[ "$listing" != *"${long:0:130}"* ]]; then ok "the untruncated note never reaches @claude_agents"; else bad "@claude_agents carries the full note"; fi

# `asking` carries the question itself, which nothing else can reconstruct, and
# the CLI reports the same `waiting` for it as for a permission prompt. So a
# correction towards blocked must not flatten it into a bare 🛑.
run clear
run ask '{"tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"which one?"}]}}'
run_correct waiting 'Bash: something else'
assert_opt @claude_state asking
assert_opt @claude_note 'which one?'

section "unknown mode / no mode"
run busy
run bogus_mode
assert_exit_zero "unknown mode" $?
assert_opt @claude_state busy
TMUX="$TMUX_ENV" TMUX_PANE="$PANE" "$HOOK" </dev/null
assert_exit_zero "no mode" $?
assert_opt @claude_state busy

section "every glyph is emoji-presentation on its own, never VS16"
# A base character promoted with VS16 (U+FE0F) is one cell in some terminals and
# two in others. ⚠️ (U+26A0 U+FE0F) was tried for `asking` and visibly misaligned
# the tab title, so the orange diamond stands in for it. Both consumers bake the
# separator into the glyph and align columns on its width, so a VS16 sequence
# slipping back in shifts everything after it with no error anywhere.
check_no_vs16() {
  local label=$1 g
  g=$(get_opt @claude_glyph)
  if printf '%s' "$g" | LC_ALL=C grep -q $'\xef\xb8\x8f'; then
    bad "$label glyph carries VS16 (U+FE0F)"
  else
    ok "$label glyph needs no VS16"
  fi
}
run busy
check_no_vs16 busy
run clear
run ask '{"tool_input":{"questions":[{"question":"q"}]}}'
check_no_vs16 asking
run clear
run notify "$(notify_json permission_prompt 'p')"
check_no_vs16 waiting
run clear
run notify "$(notify_json agent_needs_input 'w')"
check_no_vs16 needs_input
run clear
run 'done'
check_no_vs16 stalled

section "the tab bar's count looks for the glyph the hook publishes"
# wezterm.lua draws its `🛑 N  C-q A` hint by counting BLOCKED_GLYPH in the pane
# titles, which set-titles-string builds out of @claude_glyph. Nothing else ties
# the two: give a blocked state another glyph here and the count reads zero, and
# at zero the hint is not drawn at all -- the indicator simply stops appearing.
# Give a running state one that contains it and the count lies upwards. So each
# blocked state must carry exactly what wezterm.lua counts, and no other may.
wez_glyph=$(sed -n "s/^local BLOCKED_GLYPH = '\(.*\)'\$/\1/p" \
  "$(dirname "$HOOK")/../../../wezterm.lua")
counted() { # <label> <want: yes|no>
  local g got=no
  g=$(get_opt @claude_glyph)
  case "$g" in *"$wez_glyph"*) got=yes ;; esac
  if [ "$got" = "$2" ]; then
    ok "$1: counted by the tab bar = $2"
  else
    bad "$1: counted by the tab bar = $got, want $2 (glyph [$g], wezterm.lua counts [$wez_glyph])"
  fi
}
if [ -z "$wez_glyph" ]; then
  bad "BLOCKED_GLYPH can be read from wezterm.lua"
else
  run clear
  run ask '{"tool_input":{"questions":[{"question":"q"}]}}'
  counted asking yes
  run clear
  run notify "$(notify_json permission_prompt 'p')"
  counted waiting yes
  run clear
  run notify "$(notify_json agent_needs_input 'w')"
  counted needs_input yes
  run clear
  run busy
  counted busy no
  run clear
  run 'done'
  counted stalled no
fi

section "several actors in one pane"
# Hooks fire inside subagents too, carrying agent_id/agent_type, so one pane can
# hold the main thread plus one state per running subagent. These cases are the
# reason the hook keeps per-actor records at all: the published options are a
# derived view over them, and every failure below was a real symptom — a tab
# claiming progress while a dialog sat unanswered.

# The reported bug, as a regression test. Two subagents run; one of them is
# blocked on a permission prompt; the other keeps working. Before per-actor
# records, the second one's PostToolBatch overwrote the first one's `waiting`
# with `busy` and the tab showed ▶ while nothing could proceed.
run clear
run subagent-start "$(agent_json A Explore)"
run subagent-start "$(agent_json B Plan)"
run busy
prompt_for A Explore Bash 'rm -rf /tmp/x'
run busy "$(agent_json B Plan)"
run busy "$(agent_json B Plan)"
assert_opt @claude_state waiting
assert_opt @claude_glyph '🛑'
# Which actor is blocked is the first thing you need, so the label leads the
# note — and the note comes from the PermissionRequest, the only payload that
# names the tool. The Notification's own message is the fixed, contentless
# "Claude needs your permission".
assert_opt @claude_note 'Explore: Bash: rm -rf /tmp/x'

# ...and the blocked subagent's own next batch is what clears it, not anyone
# else's. Answering the prompt lets that agent proceed; nothing else may speak
# for it.
run busy "$(agent_json A Explore)"
assert_opt @claude_state busy
assert_opt @claude_glyph '▶ '

# The bug that made this hook publish 🛑 at a thread that was not blocked, as a
# regression test. A subagent hits a prompt while the main thread is parked on
# "Waiting for N background agents" — main therefore fires no further
# PostToolBatch, and anything filed against main stays there for the whole run.
# The prompt must land on the subagent, and only the subagent may clear it.
run clear
run busy # main: launched a background agent, then parked
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'rm -rf /tmp/x'
assert_opt @claude_state waiting
# The main thread waking up for its own reasons does not answer someone else's
# dialog. Before PermissionRequest existed, main's next batch was the *only*
# thing that could clear this — and a parked main has no next batch, which is
# exactly why the glyph never went away.
run busy
assert_opt @claude_state waiting
run busy "$(agent_json A Explore)"
assert_opt @claude_state busy

# A prompt on the main thread still lands on the main thread: PermissionRequest
# reports no agent_id there, which is the same thing the notification says.
run clear
run subagent-start "$(agent_json A Explore)"
run busy "$(agent_json A Explore)"
prompt_for '' '' Bash 'rm -rf /tmp/y'
assert_opt @claude_state waiting
assert_opt @claude_note 'Bash: rm -rf /tmp/y'
run busy "$(agent_json A Explore)"
assert_opt @claude_state waiting
run busy
assert_opt @claude_state busy

# A request the rules allow without ever prompting must not attribute the *next*
# dialog to whoever made it. PermissionRequest fires before the rules are
# applied, so this is the ordinary case and not an edge one: the note it leaves
# is dropped by the tool result that follows.
run clear
run subagent-start "$(agent_json A Explore)"
run permission "$(permission_json A Explore Bash 'ls')"
run busy "$(agent_json A Explore)" # allowed: the tool ran, no prompt appeared
run notify "$(notify_json elicitation_dialog 'an MCP server wants something')"
assert_opt @claude_note 'an MCP server wants something'
run busy
assert_opt @claude_state busy

section "precedence across actors: blocked outranks running"
for blocked in asking waiting; do
  run clear
  run subagent-start "$(agent_json A Explore)"
  run busy                           # main: working
  run busy "$(agent_json A Explore)" # subagent: working
  if [[ "$blocked" == asking ]]; then
    run ask '{"tool_input":{"questions":[{"question":"which one?"}]}}'
  else
    run notify "$(notify_json permission_prompt 'perm')"
  fi
  got=$(get_opt @claude_state)
  if [[ "$got" == "$blocked" ]]; then
    ok "a running subagent does not mask main's $blocked"
  else
    bad "main's $blocked was masked -> [$got]"
  fi
done

# asking outranks waiting: it is the only state whose note cannot be
# reconstructed from anywhere else, so it is the one worth showing.
run clear
run notify "$(notify_json permission_prompt 'perm on main')"
run ask "$(jq -cn '{agent_id:"A", agent_type:"Explore",
                    tool_input:{questions:[{question:"pick one"}]}}')"
assert_opt @claude_state asking
assert_opt @claude_note 'Explore: pick one'

section "ties go to the actor blocked longest"
run clear
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'older'
older=$(get_opt @claude_since)
# Into the next second, grudgingly: the records carry epoch seconds, so two
# actors blocked inside the same second are a genuine tie and would exercise the
# note tie-break instead of the age one this case is about. Waiting for the
# clock to pass the stamp costs half a second on average; `sleep 1` cost one.
next_second "$older"
run notify "$(notify_json permission_prompt 'newer')"
assert_opt @claude_since "$older"
assert_opt @claude_note 'Explore: Bash: older'

section "SubagentStop is what removes an actor"
run clear
run busy # main busy
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'blocked'
assert_opt @claude_state waiting
run subagent-stop "$(agent_json A Explore)"
assert_opt @claude_state busy
assert_opt @claude_note ''

# Stop (the `done` transition) must NOT drop the subagent records: a backgrounded
# agent outlives the turn that launched it, and dropping it here would hide
# exactly the agent most likely to be waiting on you.
run clear
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'blocked'
run 'done'
# The agent is still blocked on the human, and that outranks the finished turn.
assert_opt @claude_state waiting
assert_opt @claude_note 'Explore: Bash: blocked'
run busy "$(agent_json A Explore)" # answered: A is working again
run subagent-start "$(agent_json B Plan)"
run 'done'
# A background agent that is still working means the pane is still working,
# whatever the main turn did — but the point of the case is that neither
# record was dropped by Stop.
assert_opt @claude_state busy
count=0
while IFS= read -r entry; do
  [[ -n "$entry" ]] && count=$((count + 1))
done <<<"$(get_opt @claude_agents | tr "$RS" '\n')"
if [[ "$count" -eq 3 ]]; then
  ok "Stop keeps every background subagent's record"
else
  bad "Stop left $count actors, want 3 (main + two subagents)"
fi

section "concurrent actors: the hook races with itself"
# Subagents launched in one message fire SubagentStart simultaneously, so several
# copies of the hook derive and publish at once. Everything else in this file is
# sequential and cannot see that. Before publish() re-derived after writing, a
# copy whose scan missed a record published a view short of an actor, and the
# `.published` file — written before the options back then — could leave the
# pane holding the short view while claiming the complete one, so every later
# event skipped as a no-op.
#
# Both metrics are asserted. The listing going short of the records is what this
# fixture actually reproduces; the glyph is the consequence that makes it matter,
# since the record a copy misses can be the blocked one, and then the tab says
# `busy` while a dialog waits — the whole bug this hook was rewritten to fix.
#
# THIS CASE IS PROBABILISTIC and is therefore not the regression guard. Measured
# against the previous implementation with the corrected fixture: 5 short
# listings in 20 rounds at 16 concurrent starts, 2 in 20 at 12 — it varies with
# machine load, and a handful of rounds can pass on a broken hook. A test that
# passes on broken code proves nothing, so this is a smoke test that a burst does
# not corrupt anything outright; the deterministic case below it is what pins the
# rule the fix rests on.
concurrent_agents=16
concurrent_rounds=4
race_short=0
race_wrong=0
for _round in $(seq 1 "$concurrent_rounds"); do
  run clear
  # The blocked actor is registered FIRST and separately, and nothing else in
  # the burst touches its record. Racing two events for the *same* actor —
  # `subagent-start` and a permission prompt for ag1 — is not the race under
  # test: the two writes land in whichever order the scheduler picks, so the
  # record legitimately ends as `busy` about one round in ten, and the case
  # reports a hook bug that is really a fixture bug. A subagent cannot be
  # blocked before it has started.
  run subagent-start "$(agent_json blocked Explore)"
  for i in $(seq 1 "$concurrent_agents"); do
    run subagent-start "$(agent_json "ag$i" Explore)" &
  done
  # ...while that one is blocked on a permission prompt at the same moment.
  prompt_for blocked Explore Bash 'rm -rf /tmp/x' &
  wait

  on_disk=0
  for f in "$XDG_STATE_HOME"/claude-agent-state/*/a_*; do
    [[ -e "$f" ]] && on_disk=$((on_disk + 1))
  done
  listed=0
  while IFS= read -r entry; do
    [[ -n "$entry" ]] && listed=$((listed + 1))
  done <<<"$(get_opt @claude_agents | tr "$RS" '\n')"
  [[ "$listed" -ne "$on_disk" ]] && race_short=$((race_short + 1))
  [[ "$(get_opt @claude_state)" != waiting ]] && race_wrong=$((race_wrong + 1))
done

if [[ "$race_wrong" -eq 0 ]]; then
  ok "a blocked actor is never lost to a concurrent burst"
else
  bad "a concurrent burst hid a blocked actor in $race_wrong of $concurrent_rounds rounds"
fi
if [[ "$race_short" -eq 0 ]]; then
  ok "the published listing matches the records after a concurrent burst"
else
  bad "the listing was short of the records in $race_short of $concurrent_rounds rounds"
fi

# The deterministic half, and the reason the race stuck rather than healing: the
# hook keeps a note of what it last published so an unchanged state costs no
# tmux call, and that note is only trustworthy while this process is the only
# writer. Under a burst it is not — another copy can write the note and then
# lose the race to set the options — so with subagents registered the note must
# not be believed.
#
# The divergence is produced here by clearing the options behind the hook's
# back, which is the same end state that interleaving reaches: the note claims
# the complete view, the pane does not have it. Nothing about the note's format
# is assumed, only that a live blocked actor must reappear.
run clear
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'still blocked'
assert_opt @claude_state waiting
for opt in @claude_state @claude_glyph @claude_since @claude_note @claude_agents; do
  tmux -L "$SOCK" set-option -p -t "$PANE" -u "$opt"
done
# The follow-up event must derive the *same* view, or it would republish for the
# ordinary reason and prove nothing: re-firing the same notification keeps the
# record byte-identical, because a re-record of an unchanged state preserves its
# timestamp.
prompt_for A Explore Bash 'still blocked'
got=$(get_opt @claude_state)
if [[ "$got" == waiting ]]; then
  ok "a diverged pane is republished while subagents are registered"
else
  bad "a diverged pane kept its stale options: [$got]"
fi

# The single-actor case deliberately keeps the shortcut: with one writer the
# note cannot go stale on its own, and this is the path that runs once per tool
# batch. The cost is that a pane cleared from outside stays cleared until
# something changes — SessionStart is the recovery, and pinning it here is what
# stops that trade-off from being mistaken for an oversight.
run clear
run busy
for opt in @claude_state @claude_glyph @claude_since @claude_note; do
  tmux -L "$SOCK" set-option -p -t "$PANE" -u "$opt"
done
run busy
got=$(get_opt @claude_state)
if [[ -z "$got" ]]; then
  ok "with one actor the no-change shortcut is kept, divergence and all"
else
  bad "the single-actor shortcut republished unexpectedly: [$got]"
fi

section "an actor's timestamp is when it entered the state"
# The age column in the agent list means "how long has it been like this", which is
# the only reading that is useful for a pane blocked for an hour. Re-recording an
# unchanged state must therefore keep its timestamp -- and this is the busy path,
# which fires on every tool batch, so a restamp here would peg every age at 0s.
# Pinned for `stalled` further up (through idle_prompt) but not for the state
# that actually repeats.
run busy
since_busy=$(get_opt @claude_since)
# A restamp inside the same second would be invisible, hence the wait.
next_second "$since_busy"
run busy
if [[ "$(get_opt @claude_since)" == "$since_busy" ]]; then
  ok "a repeated busy does not restamp @claude_since"
else
  bad "a repeated busy restamped @claude_since"
fi
# ...but a real transition does, or the age would describe the wrong state.
run 'done'
if [[ "$(get_opt @claude_since)" != "$since_busy" ]]; then
  ok "a change of state does restamp it"
else
  bad "busy -> stalled kept the old @claude_since"
fi

section "the pane empties when the last actor goes"
# Reached only through subagent-stop: `clear` wipes the directory outright, so
# the empty-derivation path -- records exist, none of them survives -- has no
# other caller. Its failure is a pane keeping a glyph for an agent that ended.
run subagent-start "$(agent_json A Explore)"
assert_opt @claude_state busy
run subagent-stop "$(agent_json A Explore)"
for opt in @claude_state @claude_glyph @claude_since @claude_note @claude_agents; do
  assert_opt "$opt" ''
done

section "a long note is truncated with its label, not around it"
# The label leads the note, so the two share the 120-character budget: truncating
# the note first and prefixing afterwards would push the option past what a title
# can hold, on exactly the rows that already have the least room.
run subagent-start "$(agent_json A Explore)"
long=$(printf 'y%.0s' {1..300})
prompt_for A Explore Bash "$long"
note=$(get_opt @claude_note)
if [[ ${#note} -eq 120 ]]; then
  ok "the labelled note is 120 characters, label included"
else
  bad "the labelled note is ${#note} characters, want 120"
fi
case "$note" in
  'Explore: '*) ok "the label survives the truncation" ;;
  *) bad "the label was truncated away: [${note:0:20}...]" ;;
esac

section "@claude_agents: one entry per actor, readable from a format"
run clear
run busy
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash 'why me'
listing=$(get_opt @claude_agents)
count=0
while IFS= read -r entry; do
  [[ -n "$entry" ]] && count=$((count + 1))
done <<<"${listing//$RS/$'\n'}"
if [[ "$count" -eq 2 ]]; then ok "@claude_agents lists both actors"; else bad "@claude_agents has $count entries, want 2"; fi
if [[ "$listing" == *"waiting${US}"*"${US}Explore${US}Bash: why me"* ]]; then
  ok "@claude_agents carries state, label and note per actor"
else
  bad "@claude_agents entry shape: [$listing]"
fi

# The agent list reads this through a `list-panes -F` format — including over ssh,
# where the *remote* tmux expands it — so the control characters have to survive
# that round trip, not merely show-options. If they ever do not, the separator
# is the thing to change, not the consumer.
via_format=$(tmux -L "$SOCK" list-panes -a -F '#{@claude_agents}' | head -1)
if [[ "$via_format" == "$listing" ]]; then
  ok "@claude_agents survives a list-panes format unchanged"
else
  bad "@claude_agents differs through a format"
fi

run clear
assert_opt @claude_agents ''

section "the hot path stays cheap"
# These are behavioural assertions about *cost*, and cost is the one property
# here that no functional test can notice: break any of them and every other
# case in this file still passes, the hook just taxes the inner agent loop.
# PostToolBatch fires once per tool batch, so a fork added here is paid on every
# batch of every session.
#
# Real commands behind the counters, not stubs that fake an answer: the point is
# how many times they are reached, and a fake jq would change what the hook then
# does with the output.
countdir="$XDG_STATE_HOME/counters"
mkdir -p "$countdir/bin"
for tool in jq tmux; do
  {
    printf '#!/bin/sh\n'
    printf 'echo x >>"%s/%s-calls"\n' "$countdir" "$tool"
    printf 'exec %s "$@"\n' "$(command -v "$tool")"
  } >"$countdir/bin/$tool"
  chmod +x "$countdir/bin/$tool"
done
counted_run() {
  local mode=$1 stdin=${2-}
  printf '%s' "$stdin" |
    PATH="$countdir/bin:$PATH" TMUX="$TMUX_ENV" TMUX_PANE="$PANE" "$HOOK" "$mode"
}
count_calls() {
  local n=0
  [[ -f "$countdir/$1-calls" ]] && n=$(grep -c . "$countdir/$1-calls")
  printf '%s' "$n"
}

run clear
: >"$countdir/jq-calls"
counted_run busy '{"hook_event_name":"PostToolBatch"}'
counted_run busy '{"hook_event_name":"PostToolBatch"}'
if [[ "$(count_calls jq)" -eq 0 ]]; then
  ok "busy parses no JSON while the pane has one actor"
else
  bad "busy spawned jq $(count_calls jq) time(s) with no subagent registered"
fi

# The no-change republish: the records say exactly what was last published, so
# there is nothing for a consumer to see and no reason to pay a tmux round trip.
: >"$countdir/tmux-calls"
counted_run busy '{"hook_event_name":"PostToolBatch"}'
if [[ "$(count_calls tmux)" -eq 0 ]]; then
  ok "an unchanged state costs no tmux call"
else
  bad "an unchanged state cost $(count_calls tmux) tmux call(s)"
fi

# Once a subagent is registered the payload has something to say, so exactly one
# jq pass is expected -- and attribution must not be attempted with a shell
# regex over a payload that carries tool output.
run subagent-start "$(agent_json A Explore)"
: >"$countdir/jq-calls"
counted_run busy "$(agent_json A Explore)"
if [[ "$(count_calls jq)" -eq 1 ]]; then
  ok "busy attributes with a single jq pass once a subagent exists"
else
  bad "busy spawned jq $(count_calls jq) time(s) with a subagent registered"
fi

# The path that pays most often: with a subagent registered the no-change exit is
# off by design, so every batch of every actor publishes. Its count is the only
# thing that notices a broken stop condition in publish()'s re-derive loop --
# the options come out identical, just written five times over.
: >"$countdir/tmux-calls"
counted_run busy "$(agent_json A Explore)"
if [[ "$(count_calls tmux)" -eq 1 ]]; then
  ok "a batch with a subagent registered publishes in one tmux call"
else
  bad "a batch with a subagent registered cost $(count_calls tmux) tmux calls, want 1"
fi

# A state that does change still has to reach the pane, and that is not a cold
# path: every prompt submitted flips the pane to busy, every turn end flips it
# back, and while a subagent runs no publish can take the no-change exit at all.
# Each tmux client is its own process round trip, and six of them measured
# ~114 ms on a laptop against ~17 ms for the same commands chained with `\;` --
# time the session spends blocked before its next model request.
#
# Checked both with and without a note, because they leave the pane through
# different commands (set vs unset) and either one could fall out of the chain.
run clear
: >"$countdir/tmux-calls"
counted_run busy '{"hook_event_name":"PostToolBatch"}'
if [[ "$(count_calls tmux)" -eq 1 ]]; then
  ok "a state change without a note publishes in one tmux call"
else
  bad "a state change without a note cost $(count_calls tmux) tmux calls, want 1"
fi
# One call is only a saving if the chain still delivers every option.
assert_opt @claude_state busy
assert_opt @claude_glyph '▶ '
assert_opt @claude_note ''
if [[ -n "$(get_opt @claude_since)" ]]; then
  ok "@claude_since set by the chained publish"
else
  bad "@claude_since empty after the chained publish"
fi
if [[ "$(get_opt @claude_agents)" == "busy${US}"* ]]; then
  ok "@claude_agents set by the chained publish"
else
  bad "@claude_agents after the chained publish: [$(get_opt @claude_agents)]"
fi

: >"$countdir/tmux-calls"
counted_run notify "$(notify_json permission_prompt 'Bash: rm x')"
if [[ "$(count_calls tmux)" -eq 1 ]]; then
  ok "a state change with a note publishes in one tmux call"
else
  bad "a state change with a note cost $(count_calls tmux) tmux calls, want 1"
fi
assert_opt @claude_state waiting
assert_opt @claude_note 'Bash: rm x'

# And back to a noteless state: the unset has to run, and must not cut the chain
# short of the listing when there is something to unset.
: >"$countdir/tmux-calls"
counted_run busy '{"hook_event_name":"PostToolBatch"}'
assert_opt @claude_state busy
assert_opt @claude_note ''
if [[ "$(get_opt @claude_agents)" == "busy${US}"* ]]; then
  ok "@claude_agents follows the state back to busy"
else
  bad "@claude_agents after returning to busy: [$(get_opt @claude_agents)]"
fi

section "a ';' in a note is published intact"
# tmux reads an argument that ENDS in ';' as a command separator, even on a
# single `set-option` invoked through argv: a permission prompt for `cd /x;`
# published `cd /x`, a bare `;` published nothing, and `echo a\;` lost its
# backslash, because a trailing `\;` is tmux's own escape for a literal ';'.
# Notes are free text (a tool's command, an MCP server's message), so this is an
# input, not a curiosity. @claude_agents never had the problem -- it always ends
# in RS -- which is why it is checked here too: it is the control.
#
# A ';' anywhere else must NOT be escaped: tmux unescapes `\;` only at the end of
# an argument, so escaping every ';' would leave a stray backslash mid-note --
# and with every other case still green, since no other fixture carries one.
for note in 'Bash: cd /x;' ';' 'Bash: echo a\;' 'Bash: cd /x; ls'; do
  run clear
  run notify "$(notify_json permission_prompt "$note")"
  assert_opt @claude_state waiting
  assert_opt @claude_note "$note"
  if [[ "$(get_opt @claude_agents)" == *"${US}${note}${RS}" ]]; then
    ok "@claude_agents keeps the note [$note] as its last field"
  else
    bad "@claude_agents with note [$note]: [$(get_opt @claude_agents)]"
  fi
done

section "free text cannot forge a record separator"
# The notes come from a permission prompt, a question, or an MCP server's
# elicitation dialog, and the last of those is third-party text. RS and US were
# chosen as separators because no *printable* delimiter is safe inside a note —
# but that reasoning only holds if the control characters are stripped, which
# they were not: a message carrying RS split its own record in two and the
# agent list rendered a phantom row whose state was the tail of the note.
run clear
run subagent-start "$(agent_json A Explore)"
prompt_for A Explore Bash "before${US}after${RS}more"
note=$(get_opt @claude_note)
if printf '%s' "$note" | LC_ALL=C grep -q '[[:cntrl:]]'; then
  bad "a control character survived into @claude_note: [$note]"
else
  ok "control characters are stripped from a note"
fi
# The text must survive as text, only flattened -- dropping the note entirely
# would pass the check above while losing the one thing it exists to carry.
case "$note" in
  *before*after*more*) ok "the note keeps its words after flattening" ;;
  *) bad "the note lost its content: [$note]" ;;
esac
count=0
while IFS= read -r entry; do
  [[ -n "$entry" ]] && count=$((count + 1))
done <<<"$(get_opt @claude_agents | tr "$RS" '\n')"
if [[ "$count" -eq 1 ]]; then
  ok "one actor still produces exactly one record"
else
  bad "a note forged $count records out of one actor"
fi

section "attribution comes from the top-level key, never from tool output"
# PostToolBatch carries the content of every tool result in the batch, so a file
# the agent just read can contain the *text* "agent_id". Attributing on a shell
# regex over the raw payload would file the main thread's state under a subagent
# that does not exist, and it would do it silently.
run clear
run subagent-start "$(agent_json A Explore)"
run busy "$(jq -cn '{tool_calls:[{tool_name:"Read",
                     content:"agent_id: \"A\", agent_type: \"Explore\""}]}')"
run notify "$(notify_json permission_prompt 'main is blocked')"
assert_opt @claude_state waiting
assert_opt @claude_note 'main is blocked'

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[[ "$fail" -eq 0 ]]
