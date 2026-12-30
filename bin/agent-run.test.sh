#!/bin/bash
# agent-run.test.sh -- where a session is started, with what, what crosses the
# wire to the other machine, and when a tab is opened. See bin/agent-run.md.
#
# tmux, wezterm, ssh and claude are stubs on PATH: no server is touched, no tab
# opens and nothing connects. Two things keep the stubs from proving nothing:
#   - the line agent-run types into the pane is not compared as text. It is
#     RUN, the way the pane's shell would, and the claude stub says what it
#     received and where (`play`);
#   - the ssh stub keeps what it was sent, and the far-end cases feed exactly
#     those bytes to `agent-run --stdin`, so the two ends are tested against
#     each other and not against a description of the format.
# What a real tmux, WezTerm and claude do with these calls is in the doc's
# "What was checked", not here.
# Run: bin/agent-run.test.sh
set -eo pipefail
. "$(dirname "$0")/test-lib.sh" || exit 2

SCRIPT="$(cd "$(dirname "$0")" && pwd)/agent-run"
test_tmpdir
# Resolved: git prints real paths, and macOS's temp dir is behind a symlink.
T=$(cd "$TEST_TMPDIR" && pwd -P)
STUB=$T/stub
NO_CLAUDE=$T/stub-no-claude
mkdir -p "$STUB" "$NO_CLAUDE"

# Every stub appends its arguments to a log of its own in $STUB_LOG, bracketed
# so an argument holding spaces is told apart from several.
cat >"$STUB/tmux" <<'EOF'
#!/bin/bash
{ for a in "$@"; do printf '[%s]' "$a"; done; echo; } >>"$STUB_LOG/tmux"
case "$1" in
  has-session) [ -n "${TMUX_HAS:-}" ] ;;
  new-session)
    [ -z "${TMUX_NEW_FAILS:-}" ] || exit 1
    case "$*" in
      *session_name*) echo '7 %9' ;;
      *) echo '%5' ;;
    esac
    ;;
  send-keys) [ "$4" != -l ] || printf '%s\n' "$5" >>"$STUB_LOG/typed.$3" ;;
esac
EOF
cat >"$STUB/wezterm" <<'EOF'
#!/bin/bash
{ for a in "$@"; do printf '[%s]' "$a"; done; echo; } >>"$STUB_LOG/wezterm"
case "$2" in
  list-clients)
    [ -z "${WEZTERM_NO_GUI:-}" ] || exit 1
    # The second client is the one just typed into: idle for the shortest time.
    echo '[{"idle_time":{"secs":5,"nanos":0},"focused_pane_id":11},
           {"idle_time":{"secs":1,"nanos":0},"focused_pane_id":42}]'
    ;;
  spawn) exit "${WEZTERM_SPAWN_EXIT:-0}" ;;
esac
EOF
cat >"$STUB/ssh" <<'EOF'
#!/bin/bash
for a in "$@"; do printf '[%s]' "$a"; done >"$STUB_LOG/ssh.args"
cat >"$STUB_LOG/ssh.stdin"
[ -z "${SSH_SAYS-far end}" ] || printf '%s\n' "${SSH_SAYS-started n: tmux session n on far
agent-run/ok}"
exit "${SSH_EXIT:-0}"
EOF
cat >"$STUB/claude" <<'EOF'
#!/bin/bash
pwd -P >"$STUB_LOG/claude.cwd"
for a in "$@"; do printf '[%s]' "$a"; done >"$STUB_LOG/claude.args"
EOF
chmod +x "$STUB"/*
for cmd in tmux wezterm ssh; do ln -s "$STUB/$cmd" "$NO_CLAUDE/$cmd"; done

# One repository under a fixture $HOME, with a linked worktree, built once.
HOME_DIR=$T/home
REPO="$HOME_DIR/src/some repo"
mkdir -p "$REPO" "$T/outside"
git -C "$REPO" init -q
git -C "$REPO" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
git -C "$REPO" worktree add -q -b other "$REPO/git-worktrees/other"
git -C "$T/outside" init -q

# run <case> [VAR=value...] -- <args...>: stdin is the caller's. The case's
# outputs are read back from $T/<case>/.
run() {
  local dir=$T/$1 envs=()
  shift
  while [ "$1" != -- ]; do
    envs+=("$1")
    shift
  done
  shift
  mkdir -p "$dir"
  status=0
  env -u AGENT_RUN_HOST -u SSH_CONNECTION -u TMUX -u WEZTERM_UNIX_SOCKET \
    HOME="$HOME_DIR" XDG_STATE_HOME="$dir/state" PATH="$STUB:/usr/bin:/bin" STUB_LOG="$dir" \
    ${envs[@]+"${envs[@]}"} "$SCRIPT" "$@" >"$dir/out" 2>"$dir/err" || status=$?
}
got() { cat "$T/$1/$2" 2>/dev/null || :; }

# play <case> [pane] -- run the line that was typed into the pane (%5, the one
# new-session answered with), in a shell of the kind a pane has, and leave what
# claude was given in the case's claude.args and claude.cwd.
#
# The line starts `claude`, and it must be the stub. zsh reads ~/.zshenv even
# for `-c`, and this repository's puts ~/.local/bin first on PATH: an earlier
# version of this function ran the real claude on "fix the thing" seven times.
# So: no startup files (-f), the fixture's $HOME, and a check inside that very
# shell that refuses to run the line when `claude` is anything else.
play() {
  local dir=$T/$1 line shell='bash --norc --noprofile'
  line=$(got "$1" "typed.${2:-%5}")
  [ -n "$line" ] || return 0
  if command -v zsh >/dev/null 2>&1; then shell='zsh -f'; fi
  # shellcheck disable=SC2086,SC2016 # $shell is a command and its flags; the check is for that shell to expand
  (cd / && env HOME="$HOME_DIR" PATH="$STUB:/usr/bin:/bin" STUB_LOG="$dir" STUB="$STUB" $shell -c \
    '[ "$(command -v claude)" = "$STUB/claude" ] || { echo "claude is not the stub" >"$STUB_LOG/claude.args"; exit 97; }
'"$line") >/dev/null 2>&1 || :
}

# --- here -------------------------------------------------------------------

run local -- -C "$REPO" -n fix-x fix the thing </dev/null
assert_contains "a task gets a detached tmux session named after it, in the repository" \
  "$(got local tmux)" "[new-session][-d][-P][-F][#{pane_id}][-s][fix-x][-c][$REPO]"
play local
assert_eq "the line typed there starts claude in a worktree of the same name, with the task" \
  "[--worktree][fix-x][--name][fix-x][--][fix the thing]" "$(got local claude.args)"
assert_eq "from the repository, whose path holds a space" "$REPO" "$(got local claude.cwd)"
assert_eq "the task is kept in a file of its own" "fix the thing" "$(cat "$T/local/state/agent-run/fix-x.task")"
# A task is pasted text, and may hold what its author would not publish.
perms=$(ls -l "$T/local/state/agent-run/fix-x.task")
assert_eq "which only its owner can read" "-rw-------" "${perms:0:10}"
assert_contains "it says what it started" "$(got local out)" "started fix-x: tmux session fix-x"
assert_eq "nothing goes over ssh when no host is named" "" "$(got local ssh.args)"

run from-worktree -- -C "$REPO/git-worktrees/other" -n n task </dev/null
play from-worktree
assert_eq "called from a linked worktree, it starts from the main checkout" \
  "$REPO" "$(got from-worktree claude.cwd)"

(cd "$REPO/git-worktrees/other" && run cwd -- -n n task </dev/null)
play cwd
assert_eq "with no -C the repository is the one it was called in" "$REPO" "$(got cwd claude.cwd)"

run no-name -- -C "$REPO" task </dev/null
case "$(got no-name tmux)" in
  *"[-s][task-"[0-9]*-[0-9]*"][-c]"*) named=yes ;;
  *) named="no: $(got no-name tmux)" ;;
esac
assert_eq "with no -n the name is the date and time" yes "$named"

# What a shell would change if the task were ever part of a typed line.
# shellcheck disable=SC2016 # the point is that none of it is expanded
TRICKY='a "task" with $HOME, `date`, a '\''quote'\'' and
a second line'
run piped -- -C "$REPO" -n n <<<"$TRICKY"
play piped
assert_eq "a task on stdin reaches claude as one argument, untouched" \
  "[--worktree][n][--name][n][--][$TRICKY]" "$(got piped claude.args)"

run dash -- -C "$REPO" -n n -- '--not-an-option' </dev/null
play dash
assert_contains "a task that begins with a dash comes after --" "$(got dash claude.args)" "[--][--not-an-option]"

# tmux reads a dot in a target as the window.pane separator.
run dotted -- -C "$REPO" -n v1.2_fix-3 task </dev/null
play dotted
assert_contains "a dot in the name is not in the tmux session's" "$(got dotted tmux)" "[-s][v1_2_fix-3]"
assert_eq "and still is in the worktree's: every allowed character is passed on" \
  "[--worktree][v1.2_fix-3][--name][v1.2_fix-3][--][task]" "$(got dotted claude.args)"

# --- refusals ---------------------------------------------------------------

started() { case "$(got "$1" tmux)" in *new-session*) echo started ;; esac; }

run no-task -- -C "$REPO" -n n <<<''
assert_eq "an empty task is refused, before any session exists" "2:" "$status:$(started no-task)"

# The last three pass a character check and are still no branch name to git.
i=0
for bad in 'a b' '../x' '-n' 'a/b' '.hidden' 'a..b' 'x.lock' 'dot.'; do
  i=$((i + 1))
  run "bad-name-$i" -- -C "$REPO" -n "$bad" task </dev/null
  assert_eq "the name '$bad' is refused" "2:" "$status:$(started "bad-name-$i")"
  # With a host the refusal has to come before the trip, not after it.
  run "bad-name-$i-remote" AGENT_RUN_HOST=box -- -C "$REPO" -n "$bad" task </dev/null
  assert_eq "and is not sent to the other machine either" "2:" "$status:$(got "bad-name-$i-remote" ssh.args)"
done
for i in 6 7 8; do
  assert_contains "a name only git objects to says that git does (case $i)" \
    "$(got "bad-name-$i" err)" "git would refuse the branch"
done

for opt in -x --help; do
  run "usage$opt" -- -C "$REPO" "$opt" task </dev/null
  assert_eq "$opt prints the usage and starts nothing" \
    "2:agent-run [-h host]:" \
    "$status:$(got "usage$opt" err | grep -o 'agent-run \[-h host\]' | head -1):$(started "usage$opt")"
done

run not-a-repo -- -C "$T" -n n task </dev/null
assert_eq "outside a repository it fails, without a session" "1:" "$status:$(started not-a-repo)"
assert_contains "and says why" "$(got not-a-repo err)" "not inside a git repository"

run taken TMUX_HAS=1 -- -C "$REPO" -n fix-x task </dev/null
assert_eq "a name a tmux session already has is refused, and the session left alone" \
  "1:" "$status:$(started taken)"
assert_contains "and says which" "$(got taken err)" "already a tmux session named fix-x"

run no-pane TMUX_NEW_FAILS=1 -- -C "$REPO" -n n task </dev/null
assert_eq "when tmux makes no session, nothing is typed anywhere" "1:" "$status:$(cat "$T"/no-pane/typed.* 2>/dev/null || :)"
assert_not_contains "and nothing is reported as started" "$(got no-pane out)" "started"
assert_eq "nor is the task left on disk for a session that never existed" \
  "" "$(ls "$T/no-pane/state/agent-run" 2>/dev/null || :)"

run no-claude PATH="$NO_CLAUDE:/usr/bin:/bin" -- -C "$REPO" -n n task </dev/null
assert_eq "without claude on PATH no session is made to type it into" "1:" "$status:$(started no-claude)"
assert_contains "and it names what is missing" "$(got no-claude err)" "claude is not on PATH"

# --- the tab, here ------------------------------------------------------------

assert_contains "a WezTerm tab is opened on the session, in the window of the pane just typed into" \
  "$(got local wezterm)" "[cli][spawn][--pane-id][42][--][tmux][attach][-t][=fix-x]"
assert_contains "and the focus goes back to that pane" \
  "$(got local wezterm)" "[cli][activate-pane][--pane-id][42]"
assert_not_contains "with a tab open, no way to open it is offered" "$(got local out)" "to open it"

run no-tab -- -T -C "$REPO" -n n task </dev/null
assert_eq "-T opens no tab" "" "$(got no-tab wezterm)"
# The command is printed to be pasted, and the shell it is pasted into is zsh,
# which reads a bare =n as "the path of the command n" and fails on it.
hint=$(got no-tab out | sed -n 's/^  to open it: \(.*\) in a new tab.*/\1/p')
assert_eq "and says how to open the session later, quoted for zsh" "tmux attach -t '=n'" "$hint"
if command -v zsh >/dev/null 2>&1; then
  mkdir -p "$T/hint"
  (env HOME="$HOME_DIR" PATH="$STUB:/usr/bin:/bin" STUB_LOG="$T/hint" zsh -f -c "$hint") >/dev/null 2>&1 || :
  assert_eq "pasted into zsh, it attaches to that session" "[attach][-t][=n]" "$(got hint tmux)"
fi
assert_eq "the session is started all the same" started "$(started no-tab)"

# The WezTerm is on the machine the connection came from, not this one.
run over-ssh SSH_CONNECTION='10.0.0.1 1 10.0.0.2 22' -- -C "$REPO" -n n task </dev/null
assert_eq "reached over ssh, it asks WezTerm for nothing" "0:" "$status:$(got over-ssh wezterm)"

run no-gui WEZTERM_NO_GUI=1 -- -C "$REPO" -n n task </dev/null
assert_not_contains "with no WezTerm running, no tab is opened" "$(got no-gui wezterm)" "spawn"
assert_eq "which is not a failure: the session runs" "0:started" "$status:$(started no-gui)"
assert_contains "and the way to open it is offered" "$(got no-gui out)" "to open it"

run spawn-fails WEZTERM_SPAWN_EXIT=1 -- -C "$REPO" -n n task </dev/null
assert_eq "a tab WezTerm refuses is not a failure either" 0 "$status"
assert_contains "but is said" "$(got spawn-fails err)" "no tab"
assert_contains "with the way to open the session" "$(got spawn-fails out)" "to open it"
assert_not_contains "and the session the task runs in is not what gets cleaned up" \
  "$(got spawn-fails tmux)" "kill-session"

# --- there ------------------------------------------------------------------

run remote AGENT_RUN_HOST=box -- -C "$REPO/git-worktrees/other" -n fix.y a task with "${TRICKY#a \"task\" with }" </dev/null
assert_not_contains "with a host, no session is made here for the task" "$(got remote tmux)" "[-s]"
assert_eq "the command line sent is a constant: nothing variable is in it" \
  '[box][zsh -lc "agent-run --stdin"]' "$(got remote ssh.args)"
assert_eq "stdin carries the path under \$HOME, the name and the task" \
  "src/some repo
fix.y
a task with ${TRICKY#a \"task\" with }" "$(got remote ssh.stdin)"
assert_eq "what the far end said is passed on, without the marker" \
  "started n: tmux session n on far" "$(got remote out)"

assert_contains "the tab holds a local session of its own" \
  "$(got remote tmux)" "[new-session][-d][-P][-F][#{session_name} #{pane_id}]"
assert_eq "into which myssh is typed, aimed at the remote session by its tmux name" \
  "MYSSH_SESSION=fix_y myssh box" "$(got remote 'typed.%9')"
assert_contains "and the tab attaches to that local session" \
  "$(got remote wezterm)" "[cli][spawn][--pane-id][42][--][tmux][attach][-t][=7]"

run remote-no-tab AGENT_RUN_HOST=box -- -T -C "$REPO" -n fix.y task </dev/null
assert_eq "-T makes no local session and no tab for a remote start" ":" "$(got remote-no-tab tmux):$(got remote-no-tab wezterm)"
assert_contains "and says how to reach the remote session" \
  "$(got remote-no-tab out)" "MYSSH_SESSION=fix_y myssh box"

# The local session exists only to be the tab; with no tab it would be a
# detached session holding a live ssh connection, one more per failed attempt.
run remote-spawn-fails AGENT_RUN_HOST=box WEZTERM_SPAWN_EXIT=1 -- -C "$REPO" -n fix.y task </dev/null
assert_contains "a tab WezTerm refuses takes its local session with it" \
  "$(got remote-spawn-fails tmux)" "[kill-session][-t][=7]"
assert_contains "and the way to reach the remote session is offered instead" \
  "$(got remote-spawn-fails out)" "MYSSH_SESSION=fix_y myssh box"

# send-keys with an empty target does not fail: it types into whatever pane
# tmux considers current, which is the one the user is working in.
run remote-no-local AGENT_RUN_HOST=box TMUX_NEW_FAILS=1 -- -C "$REPO" -n n task </dev/null
assert_eq "when the tab's local session cannot be made, nothing is typed anywhere" \
  "" "$(cat "$T"/remote-no-local/typed.* 2>/dev/null || :)"
assert_not_contains "no tab is asked of WezTerm" "$(got remote-no-local wezterm)" "spawn"
assert_eq "and it is not a failure: the remote session runs" 0 "$status"
assert_contains "so the way to reach it is offered" "$(got remote-no-local out)" "MYSSH_SESSION=n myssh box"

for flag in -h -H; do
  run "flag$flag" AGENT_RUN_HOST=box -- "$flag" other -C "$REPO" -n n task </dev/null
  assert_contains "$flag wins over AGENT_RUN_HOST" "$(got "flag$flag" ssh.args)" "[other]"
done

run flag-empty AGENT_RUN_HOST=box -- -h '' -C "$REPO" -n n task </dev/null
assert_eq "an empty -h means here, whatever AGENT_RUN_HOST says" \
  "started:" "$(started flag-empty):$(got flag-empty ssh.args)"

# git prints the resolved path of a repository; a $HOME reached through a
# symlink (macOS's /var, a home on another volume) must still be its prefix.
ln -s "$HOME_DIR" "$T/home-link"
run linked-home AGENT_RUN_HOST=box HOME="$T/home-link" -- -C "$REPO" -n n task </dev/null
assert_eq "a \$HOME behind a symlink still yields the path under it" \
  "src/some repo" "$(sed -n 1p "$T/linked-home/ssh.stdin" 2>/dev/null)"

# ssh would read it as an option, and -oProxyCommand runs a command here.
run dash-host AGENT_RUN_HOST=-oProxyCommand=true -- -C "$REPO" -n n task </dev/null
assert_eq "a host that begins with a dash is refused, and ssh never sees it" \
  "2:" "$status:$(got dash-host ssh.args)"

run outside AGENT_RUN_HOST=box -- -C "$T/outside" -n n task </dev/null
assert_eq "a repository outside \$HOME cannot be named to the other machine, so nothing is sent" \
  "1:" "$status:$(got outside ssh.args)"

# Tailscale SSH: the far end failed, and ssh still exits 0.
run ssh-lies AGENT_RUN_HOST=box SSH_SAYS= -- -C "$REPO" -n n task </dev/null
assert_eq "a far end that never said it started is a failure, whatever ssh exits with" 1 "$status"
assert_eq "and no tab is opened on a session that is not there" "" "$(got ssh-lies wezterm)"

run ssh-fails AGENT_RUN_HOST=box SSH_SAYS= SSH_EXIT=127 -- -C "$REPO" -n n task </dev/null
assert_eq "a failed ssh is this command's failure" 127 "$status"
assert_contains "127 is a missing command, so it points at the link" "$(got ssh-fails err)" "relink"

run ssh-unreachable AGENT_RUN_HOST=box SSH_SAYS= SSH_EXIT=255 -- -C "$REPO" -n n task </dev/null
assert_contains "any other failure says its status" "$(got ssh-unreachable err)" "exit 255"
assert_not_contains "without sending the reader to relink" "$(got ssh-unreachable err)" "relink"

# --- the far end, fed what the near end sent ----------------------------------

run far SSH_CONNECTION='10.0.0.1 1 10.0.0.2 22' -- --stdin <"$T/remote/ssh.stdin"
play far
assert_eq "the far end starts the session the near end described" \
  "[--worktree][fix.y][--name][fix.y][--][a task with ${TRICKY#a \"task\" with }]" "$(got far claude.args)"
assert_eq "in the same repository, found under its own \$HOME" "$REPO" "$(got far claude.cwd)"
assert_contains "under the tmux name the near end aims its tab at" "$(got far tmux)" "[-s][fix_y]"
assert_eq "and ends with the marker the near end waits for" "agent-run/ok" "$(got far out | tail -1)"
assert_eq "it opens no tab: it is not where the WezTerm is" "" "$(got far wezterm)"

# A connection cut mid-send delivers a prefix of the three parts.
run far-no-name -- --stdin <<<'src/some repo'
assert_eq "the far end starts nothing when the name never arrived" "1:" "$status:$(started far-no-name)"
run far-no-task -- --stdin <<<'src/some repo
n'
assert_eq "nor when the task never arrived" "1:" "$status:$(started far-no-task)"

run far-missing -- --stdin <<<'src/not-cloned
n
task'
assert_eq "a repository the far end does not have is an error, with no session" "1:" "$status:$(started far-missing)"
assert_contains "naming the path it looked for" "$(got far-missing err)" "src/not-cloned does not exist"
assert_not_contains "and the marker is not printed" "$(got far-missing out)" "agent-run/ok"

test_summary
