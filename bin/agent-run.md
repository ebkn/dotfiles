# agent-run

Hand a task to a background Claude Code session that works in a worktree of its
own, on this machine or on the one that is always on.

```sh
agent-run fix the flaky login test          # here, or on $AGENT_RUN_HOST
agent-run -H mac-mini -n login-flake …      # there, under a name of your choosing
pbpaste | agent-run                         # a long task, from stdin
```

It prints what `claude --bg` prints: the short id that `claude attach`, `logs`,
`stop` and `rm` take. For a remote start it adds the one command that opens the
session from here.

## Why it exists

A task used to need a terminal tab: ssh in, make a worktree, start `claude`,
type. The tab then holds the session, and closing the laptop is safe only
because the remote tmux keeps it. This is the same start as one command from
any shell, with nothing left attached. It is the local stand-in for
`claude --cloud`, which was turned down: a cloud session reads none of the
user-level `CLAUDE.md`, skills, hooks or `autoMode` rules that this repository
exists to provide, and cannot run `gh pr`.

Everything the session does afterwards — commits, the draft PR, the reviews —
comes from the global instructions, as it would in a tab. This command only
starts it.

## What was checked against a real `claude` (2.1.352, macOS)

Each of these decided a line of the script, and none is in the test suite, which
stubs `claude`:

- **`claude --bg` starts from a plain `ssh host 'zsh -lc …'`.** It authenticates,
  runs in the user settings' `auto` mode, and the user-level `SessionStart` and
  `UserPromptSubmit` hooks fire. Remote Control connects, so the session can be
  watched and answered from a phone.
- **`--worktree <name>` puts the worktree at `<checkout>/.claude/worktrees/<name>`
  on a new branch `worktree-<name>`.** With `worktree.baseRef: "fresh"` in the
  user settings, that branch starts from **origin's default branch, not the
  checkout's HEAD**: commits not yet pushed are not in it. A task that depends on
  unpushed work needs the push first.
- **`--` before the task is accepted**, so a task beginning with a dash is not
  read as an option.
- **`claude stop <id>` then `claude rm <id>` removes the worktree and its
  branch.** `rm` straight after `stop` can still find the process alive and keep
  the worktree, saying so; a second `rm` a few seconds later removes it.
- **`claude agents --json` reports the session's `cwd` as the worktree**, not
  the main checkout it was started from, which is the directory the PR pipeline
  matches a session to a branch by.
- **`claude attach` takes the name** as well as the short id (`claude --help`:
  "Part of the session name works too"), which is why the hint printed after a
  remote start needs no id parsed out of `claude --bg`'s output.
- **The session's registry entry has `kind: "bg"` and a `messagingSocketPath`.**
  `pr-review-dispatch` counts only `interactive` sessions as live, so a session
  started here is **not told** about a conflict, a red check or review feedback
  on its PR. That exclusion is a recorded decision, not a gap: it keeps review
  feedback away from an unattended agent
  ([pr-review-unattended-design.md](pr-review-unattended-design.md), non-goals;
  pinned in `pr-review-dispatch.test.sh`). Delivering to these sessions means
  overturning it, and telling a session started here apart from one the
  dispatcher resumed with `--bg`, which registers as `bg` too. Nothing here
  leaves a mark to tell them apart by yet.

Not checked: starting from launchd's environment, and whether `git push` and
`gh pr create` pass `auto` in a background session without a prompt nobody is
there to answer. A session blocked on one waits; `claude agents` shows it.

## Why the worktree is Claude Code's and not `gw`'s

`gw` is what the global instructions tell a session to use, and it copies the
files `.worktree-copy` lists (a `.env`, typically). It was not used here for two
reasons:

- it branches from the main checkout's HEAD, and on a machine nobody types on
  that checkout is as old as its last `git pull`;
- it is a zsh function, reachable from a script only by sourcing two modules in
  the right order.

The cost: **a worktree made here gets no `.env`** unless the repository lists it
in `.worktreeinclude`, which is Claude Code's own name for the same idea. One
file read by both would close this; nothing does that yet.

`.claude/worktrees` is in `.gitignore_global` for a related reason. A linked
worktree inside the main checkout is an untracked directory to git. The
conflict and CI prompts that `pr-review-dispatch` sends tell a session to stop
when `git status --short` is not empty, and its merged report counts what that
command lists as work that would be lost. Unignored, every live worktree would
make a session in the main checkout refuse to merge and report itself unsafe
to end.

## The other machine

The remote start is `ssh <host> 'zsh -lc "agent-run --stdin"'`, a constant, with
three things on stdin: the repository's path relative to `$HOME`, the name, and
the task.

- **A constant command line** because anything else has to survive two shells
  (the remote login shell, then `zsh -lc`), and a task is free text with quotes
  and `$` in it. Nothing variable is ever parsed.
- **The path relative to `$HOME`** because that is what the machines share:
  `ghq` puts a repository at the same place under each home, and this
  repository is `~/dotfiles` on both. A repository outside `$HOME` is refused
  instead of guessed at.
- **A login zsh** because that is where `PATH` gains Homebrew, which the
  session's hooks call (`jq`).
- **By name, not by path**, so the far end runs its own copy of this script. A
  machine where `relink` has not run since this was added answers 127, and the
  error says so.

The host comes from `-H` or `AGENT_RUN_HOST`. It is not written in this
repository: which machine is always on is a fact about one person's desk. Set
it in the shell's local configuration on the machines that should send their
work away, and leave it unset on the one that receives it.

## Names

The default is `task-<date>-<time>`. Not a slug of the task: a task written in
Japanese has nothing to make one from. `-n` is for a
branch name worth reading, and is limited to letters, digits, `.`, `_` and `-`
because it becomes a directory and a branch.

## Testing

`bin/agent-run.test.sh` stubs `claude` and `ssh`. It checks the directory and
the exact arguments a session is started with, from the main checkout, a linked
worktree and stdin; the refusals (empty task, unusable name, no repository, a
repository outside `$HOME`), each before anything starts; and that a failure of
`claude` or `ssh` is the command's own.

The remote half is tested against itself: the bytes the `ssh` stub received are
fed to `agent-run --stdin`, which must start the session the near end described,
quotes, `$HOME` and newlines intact. A written-down copy of the format in the
test would pass while the two ends drifted apart.
