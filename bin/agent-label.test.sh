#!/usr/bin/env bash
# Tests for bin/agent-label — the short names a model gives a session and a
# project. See bin/agent-label.md.
#
# Against a throwaway tmux server, since the contract is pane options in and
# pane options plus a window name out. claude is a stub that records each call
# and answers from a file, so what is pinned is when the model is asked, what
# it is told, and what is done with whatever it says.
#
# Run: bash bin/agent-label.test.sh   (exit 0 = pass)
set -uo pipefail
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/tmux-test-guard.sh" || exit 2
# shellcheck source=bin/test-lib.sh
. "$(dirname "$0")/test-lib.sh" || exit 2

cd "$(dirname "$(readlink -f "$0")")/.." || exit 1
# Every tmux call here names the test socket, and the script gets the test
# server's $TMUX from label(); none may fall back to a server it inherited.
unset TMUX TMUX_PANE
LABEL="$PWD/bin/agent-label"

test_tmpdir
work=$TEST_TMPDIR
socket="agent-label-test-$$"
trap 'tmux -L "$socket" kill-server 2>/dev/null; _tl_exit' EXIT

mkdir -p "$work/alpha" "$work/calls"
# One file per call: a prompt has newlines, so a line count would not count calls.
cat >"$work/claude" <<'EOF'
#!/bin/sh
f=$(mktemp "$STUB_CALLS/call.XXXXXX")
printf '%s\n' "$@" >"$f"
[ -f "$STUB_REPLY" ] || exit 1
cat "$STUB_REPLY"
EOF
chmod +x "$work/claude"
export STUB_CALLS="$work/calls" STUB_REPLY="$work/reply"
export AGENT_LABEL_CACHE="$work/cache" AGENT_LABEL_CLAUDE="$work/claude"

# Panes run sleep, never a shell: directory.zsh would rewrite the git options.
tmux -L "$socket" -f /dev/null new-session -d -s t -c "$work/alpha" 'sleep 300'
TMUX_ENV=$(tmux -L "$socket" display-message -p '#{socket_path},#{pid},0')

calls() {
  local n=0 f
  for f in "$work"/calls/call.*; do [ -e "$f" ] && n=$((n + 1)); done
  echo "$n"
}
last_call() {
  local f last=""
  for f in "$work"/calls/call.*; do [ -e "$f" ] && last=$f; done
  [ -n "$last" ] && cat "$last"
}
reset_calls() { rm -f "$work"/calls/call.*; }
reply() { printf '%s\n' "$1" >"$STUB_REPLY"; }
new_pane() { # new_pane <title> <opt=value>... — a window of its own; echo the pane id
  local pane kv title=$1
  shift
  pane=$(tmux -L "$socket" new-window -t '=t:' -c "$work/alpha" -P -F '#{pane_id}' 'sleep 300')
  tmux -L "$socket" select-pane -t "$pane" -T "$title"
  for kv in "$@"; do
    tmux -L "$socket" set-option -p -t "$pane" "${kv%%=*}" "${kv#*=}"
  done
  echo "$pane"
}
opt() { tmux -L "$socket" show-options -p -t "$1" -qv "$2"; }
wname() { tmux -L "$socket" display-message -p -t "$1" '#{window_name}'; }
label() { TMUX="$TMUX_ENV" "$LABEL" "$@"; }

# --- a session ---------------------------------------------------------------

reply '{"type":"result","result":"","structured_output":{"short":"Rim Detect:,","what":"Fix rim detection\tnow;"}}'
p1=$(new_pane '✳ EAF 嵩密度のリム検出' @claude_session_id=s1 @git_project=proj @git_branch=fix/x)
label --pane "$p1"
assert_eq 'the model is asked once' 1 "$(calls)"
call=$(last_call)
assert_contains 'with haiku' "$call" 'haiku'
assert_contains 'in safe mode, so no hook of the user runs inside it' "$call" '--safe-mode'
assert_contains 'unsaved' "$call" '--no-session-persistence'
assert_contains 'told the title, without its symbol' "$call" 'title (written by the assistant, may be Japanese): EAF 嵩密度のリム検出'
assert_contains 'told the branch' "$call" 'Git branch: fix/x'
assert_contains 'told the project' "$call" 'Project: proj'
# Whatever the model says, the tab gets a name that cannot split a title.
assert_eq 'the short name is slugged' 'rim-detect' "$(opt "$p1" @agent_short)"
assert_eq 'the phrase loses its tab and semicolon' 'fix rim detection now' "$(opt "$p1" @agent_what)"
assert_eq 'the name is marked with its session' 's1' "$(opt "$p1" @agent_label_sid)"
assert_eq 'the window is renamed at once' 'proj:rim-detect' "$(wname "$p1")"

reset_calls
label --pane "$p1"
assert_eq 'the same title is not asked again' 0 "$(calls)"

# Claude Code turns a spinner in front of the title while it works.
tmux -L "$socket" select-pane -t "$p1" -T '⠂ EAF 嵩密度のリム検出'
label --pane "$p1"
assert_eq 'a turned spinner is not a new title' 0 "$(calls)"

# A pane that lost the name (its options cleared, or the session resumed in
# another pane) gets it back from the cache, without a model call.
for o in @agent_short @agent_what @agent_label_sid; do tmux -L "$socket" set-option -p -u -t "$p1" "$o"; done
tmux -L "$socket" rename-window -t "$p1" before
label --pane "$p1"
assert_eq 'a cached name is put back without asking' 0 "$(calls)"
assert_eq 'onto the pane' 'rim-detect' "$(opt "$p1" @agent_short)"
assert_eq 'and the window renamed' 'proj:rim-detect' "$(wname "$p1")"

# One call per session at a time: a held lock means another is asking.
p1c=$(new_pane '✳ locked title' @claude_session_id=s1c @git_project=proj)
mkdir -p "$AGENT_LABEL_CACHE/lock/session-s1c"
label --pane "$p1c"
assert_eq 'a held lock is left to its holder' 0 "$(calls)"
# A lock older than five minutes belongs to a call that died holding it.
touch -t 200001010000 "$AGENT_LABEL_CACHE/lock/session-s1c"
label --pane "$p1c"
assert_eq 'a stale lock is taken over' 1 "$(calls)"
assert_status 'and released after' 1 test -d "$AGENT_LABEL_CACHE/lock/session-s1c"
reset_calls

reply '{"structured_output":{"short":"rim-detect","what":"tune rim threshold"}}'
tmux -L "$socket" select-pane -t "$p1" -T '✳ リム検出のしきい値調整'
label --pane "$p1"
assert_eq 'a new title is asked about' 1 "$(calls)"
assert_contains 'with the name it had, to keep' "$(last_call)" 'Previous short name: rim-detect'
assert_eq 'and takes the new phrase' 'tune rim threshold' "$(opt "$p1" @agent_what)"

# Read from the text result too, should structured_output be absent.
reset_calls
reply '{"result":"{\"short\":\"viaresult\",\"what\":\"add result path\"}"}'
p1b=$(new_pane '✳ something else' @claude_session_id=s1b @git_project=proj)
label --pane "$p1b"
assert_eq 'a JSON text result is read' 'viaresult' "$(opt "$p1b" @agent_short)"

# --- not a session title -----------------------------------------------------

reset_calls
p2=$(new_pane 'myhost.local' @claude_session_id=s2 @git_project=proj)
label --pane "$p2"
tmux -L "$socket" select-pane -t "$p2" -T '✳ Claude Code'
label --pane "$p2"
p3=$(new_pane '✳ a title' @git_project=proj)
label --pane "$p3"
assert_eq 'no model call for a host name, "Claude Code", or a pane with no session' 0 "$(calls)"
assert_eq 'and no name' '' "$(opt "$p2" @agent_short)"

# --- a failed answer ---------------------------------------------------------

reset_calls
rm -f "$STUB_REPLY"
p4=$(new_pane '✳ will fail' @claude_session_id=s4 @git_project=proj @git_branch=fix/kept)
label --pane "$p4"
label --pane "$p4"
assert_eq 'a failure is asked once, not on every turn' 1 "$(calls)"
assert_eq 'and leaves no name' '' "$(opt "$p4" @agent_short)"

# --- a project ---------------------------------------------------------------

reset_calls
reply '{"structured_output":{"short":"Tetsu Navi!"}}'
p5=$(new_pane 'x' @git_project=averylongproject)
label --project averylongproject
assert_eq 'a long project is asked about' 1 "$(calls)"
assert_contains 'with its name' "$(last_call)" 'averylongproject'
assert_eq 'and kept slugged to 8' 'tetsu-na' "$(cat "$AGENT_LABEL_CACHE/project/averylongproject" 2>/dev/null)"
assert_eq 'its windows are renamed' 'tetsu-na' "$(wname "$p5")"
label --project averylongproject
assert_eq 'a named project is not asked again' 1 "$(calls)"

reset_calls
label --project eightchr
label --project 'a/b-long-name'
assert_eq 'no call for a name of exactly 8, or one that is not a file name' 0 "$(calls)"
label --project ninechars
assert_eq 'a name of 9 is asked about' 1 "$(calls)"
reset_calls

rm -f "$STUB_REPLY"
label --project failingproject
label --project failingproject
assert_eq 'a failed project waits a day before the next try' 1 "$(calls)"
assert_status 'and is marked' 0 test -f "$AGENT_LABEL_CACHE/project/failingproject.failed"
# A mark older than a day (the epoch, here) is tried again.
echo 0 >"$AGENT_LABEL_CACHE/project/failingproject.failed"
reply '{"structured_output":{"short":"failing"}}'
label --project failingproject
assert_eq 'a day after a failure it is asked again' 2 "$(calls)"
assert_eq 'and named this time' 'failing' "$(cat "$AGENT_LABEL_CACHE/project/failingproject" 2>/dev/null)"

test_summary
