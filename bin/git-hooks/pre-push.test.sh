#!/bin/bash
#
# pre-push.test.sh
#
# The contract (bin/git-hooks/pre-push): a push goes out only when the
# checkout's bin/lint-shell passes, and the checkout is the one pushed from --
# a linked worktree's own lint-shell, not the main checkout's, since hooks are
# shared by every worktree of the repository.
#
# Driven through a real `git push` to a bare repository, so what is checked is
# that git runs the hook and honours its status, not only the script's exit
# code. bin/lint-shell is a stub in each fixture checkout: it records where it
# ran and exits with the status in its checkout's lint-status file.

set -u

. "$(dirname "$0")/../test-lib.sh" || exit 2

HOOK="$(cd "$(dirname "$0")" && pwd)/pre-push"

test_tmpdir
DIR=$(cd "$TEST_TMPDIR" && pwd -P)

# The developer's git config stays out of the fixture: a global hooksPath or a
# URL rewrite would change what is under test.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

git init -q --bare "$DIR/remote.git"
git init -q -b main "$DIR/repo"
mkdir -p "$DIR/repo/bin"
cat >"$DIR/repo/bin/lint-shell" <<'STUB'
#!/bin/sh
top=$(cd "$(dirname "$0")/.." && pwd -P)
printf '%s\n' "$top" >>"$LINT_LOG"
exit "$(cat "$top/lint-status")"
STUB
chmod +x "$DIR/repo/bin/lint-shell"
# Tracked in the fixture as in this repository, and switched on the way the
# setup scripts do it (use_repo_git_hooks in bin/init/common.sh).
mkdir -p "$DIR/repo/bin/git-hooks"
cp "$HOOK" "$DIR/repo/bin/git-hooks/pre-push"
printf 'lint-status\n' >"$DIR/repo/.gitignore"
git -C "$DIR/repo" add .
git -C "$DIR/repo" commit -q -m first
git -C "$DIR/repo" remote add origin "$DIR/remote.git"
git -C "$DIR/repo" config core.hooksPath bin/git-hooks
export LINT_LOG="$DIR/lint.log"

remote_head() { git -C "$DIR/remote.git" rev-parse -q --verify "refs/heads/$1" 2>/dev/null || echo none; }

# --- lint fails: nothing leaves -------------------------------------------
echo 1 >"$DIR/repo/lint-status"
: >"$LINT_LOG"
out=$(cd "$DIR/repo" && git push -q origin main 2>&1)
status=$?
assert_eq "a failing lint-shell stops the push" 1 "$([ "$status" -ne 0 ] && echo 1 || echo 0)"
assert_eq "and the remote never gets the branch" none "$(remote_head main)"
assert_contains "and says why, and how to get past it" "$out" "bin/lint-shell failed"
assert_contains "naming the escape hatch" "$out" "--no-verify"

# --- lint passes: the push goes out -----------------------------------------
echo 0 >"$DIR/repo/lint-status"
: >"$LINT_LOG"
assert_status "a passing lint-shell lets the push through" 0 \
  sh -c "cd '$DIR/repo' && git push -q origin main"
assert_eq "and the remote has the commit" "$(git -C "$DIR/repo" rev-parse main)" "$(remote_head main)"
assert_eq "lint-shell ran once, in the checkout pushed from" "$DIR/repo" "$(cat "$LINT_LOG")"

# --- a worktree is linted, not the main checkout ----------------------------
git -C "$DIR/repo" worktree add -q -b side "$DIR/wt"
echo 0 >"$DIR/repo/lint-status"
echo 1 >"$DIR/wt/lint-status"
: >"$LINT_LOG"
out=$(cd "$DIR/wt" && git push -q origin side 2>&1)
status=$?
assert_eq "a push from a worktree runs that worktree's lint-shell" "$DIR/wt" "$(cat "$LINT_LOG")"
assert_eq "and its failure stops the push, though the main checkout passes" 1 \
  "$([ "$status" -ne 0 ] && echo 1 || echo 0)"
assert_eq "so the remote never gets that branch" none "$(remote_head side)"

test_summary
