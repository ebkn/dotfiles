#!/bin/bash
# agent-run.test.sh -- where a session is started, with what, and what crosses
# the wire to the other machine. See bin/agent-run.md.
#
# claude and ssh are stubs on PATH: no session starts and nothing connects. The
# ssh stub keeps what it was sent, and the remote cases feed exactly those bytes
# to `agent-run --stdin`, so the two ends are tested against each other and not
# against a description of the format.
# Run: bin/agent-run.test.sh
set -eo pipefail
. "$(dirname "$0")/test-lib.sh" || exit 2

SCRIPT="$(cd "$(dirname "$0")" && pwd)/agent-run"
test_tmpdir
# Resolved: git prints real paths, and macOS's temp dir is behind a symlink.
T=$(cd "$TEST_TMPDIR" && pwd -P)
STUB=$T/stub
mkdir -p "$STUB"

# Each stub writes into $STUB_LOG, one argument per line so an argument holding
# spaces or newlines is told apart from several.
cat >"$STUB/claude" <<'EOF'
#!/bin/bash
pwd -P >"$STUB_LOG/claude.cwd"
printf '%s\n' "$#" >"$STUB_LOG/claude.argc"
for a in "$@"; do printf '[%s]\n' "$a"; done >"$STUB_LOG/claude.args"
printf 'backgrounded · abc12345 · %s\n' "$4"
exit "${CLAUDE_EXIT:-0}"
EOF
cat >"$STUB/ssh" <<'EOF'
#!/bin/bash
for a in "$@"; do printf '[%s]\n' "$a"; done >"$STUB_LOG/ssh.args"
cat >"$STUB_LOG/ssh.stdin"
exit "${SSH_EXIT:-0}"
EOF
chmod +x "$STUB"/*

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
  env -u AGENT_RUN_HOST HOME="$HOME_DIR" PATH="$STUB:/usr/bin:/bin" STUB_LOG="$dir" \
    ${envs[@]+"${envs[@]}"} "$SCRIPT" "$@" >"$dir/out" 2>"$dir/err" || status=$?
}
got() { cat "$T/$1/$2" 2>/dev/null || :; }

# --- here -------------------------------------------------------------------

run local -- -C "$REPO" -n fix-x fix the thing </dev/null
assert_eq "a task starts a background session in a worktree named after it" \
  "[--bg][--worktree][fix-x][--name][fix-x][--][fix the thing]" "$(got local claude.args | tr -d '\n')"
assert_eq "in the repository it was pointed at" "$REPO" "$(got local claude.cwd)"
assert_contains "and what claude printed reaches the caller" "$(got local out)" "abc12345"
assert_eq "nothing goes over ssh when no host is named" "" "$(got local ssh.args)"

run from-worktree -- -C "$REPO/git-worktrees/other" -n n task </dev/null
assert_eq "called from a linked worktree, it starts from the main checkout" \
  "$REPO" "$(got from-worktree claude.cwd)"

(cd "$REPO/git-worktrees/other" && run cwd -- -n n task </dev/null)
assert_eq "with no -C the repository is the one it was called in" "$REPO" "$(got cwd claude.cwd)"

run no-name -- -C "$REPO" task </dev/null
name=$(sed -n 3p "$T/no-name/claude.args")
case "$name" in
  \[task-[0-9]*-[0-9]*\]) named=yes ;;
  *) named="no: $name" ;;
esac
assert_eq "with no -n the name is the date and time" yes "$named"

run piped -- -C "$REPO" -n n <<<'a task
on two lines'
assert_eq "a task on stdin is one argument, newline included" 7 "$(got piped claude.argc)"
assert_contains "and arrives whole" "$(got piped claude.args)" "[a task
on two lines]"

run dash -- -C "$REPO" -n n -- '--not-an-option' </dev/null
assert_contains "a task that begins with a dash comes after --" \
  "$(got dash claude.args | tr -d '\n')" "[--][--not-an-option]"

run claude-fails CLAUDE_EXIT=7 -- -C "$REPO" -n n task </dev/null
assert_eq "claude's failure is this command's failure" 7 "$status"

# --- refusals ---------------------------------------------------------------

run no-task -- -C "$REPO" -n n <<<''
assert_eq "an empty task is refused" 2 "$status"
assert_eq "before any session starts" "" "$(got no-task claude.args)"

# The last three pass a character check and are still no branch name to git;
# refused here, the reason is said before anything starts on either machine.
i=0
for bad in 'a b' '../x' '-n' 'a/b' '.hidden' 'a..b' 'x.lock' 'dot.'; do
  i=$((i + 1))
  run "bad-name-$i" -- -C "$REPO" -n "$bad" task </dev/null
  assert_eq "the name '$bad' is refused" "2:" "$status:$(got "bad-name-$i" claude.args)"
  # With a host the refusal has to come before the trip, not after it.
  run "bad-name-$i-remote" AGENT_RUN_HOST=box -- -C "$REPO" -n "$bad" task </dev/null
  assert_eq "and is not sent to the other machine either" "2:" "$status:$(got "bad-name-$i-remote" ssh.args)"
done
for i in 6 7 8; do
  assert_contains "a name only git objects to says that git does (case $i)" \
    "$(got "bad-name-$i" err)" "git would refuse the branch"
done

# The other side of the same boundary: every character the usage allows.
run good-name -- -C "$REPO" -n v1.2_fix-3 task </dev/null
assert_eq "a name of letters, digits, '.', '_' and '-' is passed on as written" \
  "[--bg][--worktree][v1.2_fix-3][--name][v1.2_fix-3][--][task]" "$(got good-name claude.args | tr -d '\n')"

run bad-option -- -C "$REPO" -x task </dev/null
assert_eq "an unknown option is refused" 2 "$status"
assert_contains "with the usage" "$(got bad-option err)" "agent-run [-H host]"
assert_eq "and starts nothing" "" "$(got bad-option claude.args)"

run not-a-repo -- -C "$T" -n n task </dev/null
assert_eq "outside a repository it fails" 1 "$status"
assert_contains "and says why" "$(got not-a-repo err)" "not inside a git repository"
assert_eq "without starting anything" "" "$(got not-a-repo claude.args)"

# --- there ------------------------------------------------------------------

# What a shell on the way would change if it ever parsed the task.
# shellcheck disable=SC2016 # the point is that $HOME arrives unexpanded
TRICKY='a task with "quotes" and $HOME'
run remote AGENT_RUN_HOST=box -- -C "$REPO/git-worktrees/other" -n fix-y a task \
  "${TRICKY#a task }" </dev/null
assert_eq "with a host, the session is not started here" "" "$(got remote claude.args)"
assert_eq "the command line sent is a constant: nothing variable is in it" \
  '[box][zsh -lc "agent-run --stdin"]' "$(got remote ssh.args | tr -d '\n')"
assert_eq "stdin carries the path under \$HOME, the name and the task" \
  "src/some repo
fix-y
$TRICKY" "$(got remote ssh.stdin)"
assert_contains "it says where the session is and how to open it" \
  "$(got remote out)" "ssh -t box 'zsh -lc \"claude attach fix-y\"'"

run flag-wins AGENT_RUN_HOST=box -- -H other -C "$REPO" -n n task </dev/null
assert_contains "-H wins over AGENT_RUN_HOST" "$(got flag-wins ssh.args)" "[other]"

run flag-empty AGENT_RUN_HOST=box -- -H '' -C "$REPO" -n n task </dev/null
assert_eq "an empty -H means here, whatever AGENT_RUN_HOST says" \
  "$REPO:" "$(got flag-empty claude.cwd):$(got flag-empty ssh.args)"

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
assert_eq "a repository outside \$HOME cannot be named to the other machine" 1 "$status"
assert_eq "so nothing is sent" "" "$(got outside ssh.args)"

run ssh-fails AGENT_RUN_HOST=box SSH_EXIT=127 -- -C "$REPO" -n n task </dev/null
assert_eq "a failed ssh is this command's failure" 127 "$status"
assert_not_contains "and is not reported as started" "$(got ssh-fails out)" "claude attach"
assert_contains "127 is a missing command, so it points at the link" "$(got ssh-fails err)" "relink"

run ssh-unreachable AGENT_RUN_HOST=box SSH_EXIT=255 -- -C "$REPO" -n n task </dev/null
assert_contains "any other failure says its status" "$(got ssh-unreachable err)" "exit 255"
assert_not_contains "without sending the reader to relink" "$(got ssh-unreachable err)" "relink"

# --- the far end, fed what the near end sent ----------------------------------

run far -- --stdin <"$T/remote/ssh.stdin"
assert_eq "the far end starts the session the near end described" \
  "[--bg][--worktree][fix-y][--name][fix-y][--][$TRICKY]" \
  "$(got far claude.args | tr -d '\n')"
assert_eq "in the same repository, found under its own \$HOME" "$REPO" "$(got far claude.cwd)"

run piped-remote AGENT_RUN_HOST=box -- -C "$REPO" -n n <<<'line one
line two'
run far-lines -- --stdin <"$T/piped-remote/ssh.stdin"
assert_contains "a task of several lines survives the trip" "$(got far-lines claude.args)" "[line one
line two]"

# A connection cut mid-send delivers a prefix of the three parts.
run far-no-name -- --stdin <<<'src/some repo'
assert_eq "the far end starts nothing when the name never arrived" \
  "1:" "$status:$(got far-no-name claude.args)"
run far-no-task -- --stdin <<<'src/some repo
n'
assert_eq "nor when the task never arrived" "1:" "$status:$(got far-no-task claude.args)"

# exec of a missing claude is a 127 too, which the near end would report as
# "agent-run is not linked there" and send the reader to the wrong fix.
run far-no-claude PATH=/usr/bin:/bin -- --stdin <"$T/remote/ssh.stdin"
assert_eq "a far end without claude does not answer with the missing-link status" 1 "$status"
assert_contains "and names what is missing" "$(got far-no-claude err)" "claude is not on PATH"

run far-missing -- --stdin <<<'src/not-cloned
n
task'
assert_eq "a repository the far end does not have is an error" 1 "$status"
assert_contains "naming the path it looked for" "$(got far-missing err)" "src/not-cloned does not exist"
assert_eq "and starts nothing" "" "$(got far-missing claude.args)"

test_summary
