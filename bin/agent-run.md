# agent-run

Hand a task to a Claude Code session that starts in a tmux session and a
worktree of its own, on this machine or on the one that is always on, with a
WezTerm tab on it when there is a WezTerm to put one in.

```sh
agent-run fix the flaky login test          # here, or on $AGENT_RUN_HOST
agent-run -h mac-mini -n login-flake …      # there, under a name of your choosing
pbpaste | agent-run                         # a long task, from stdin
agent-run -T …                              # no tab; open the session later
```

It prints what it started and, when it opened no tab, the one command that opens
the session.

## Why it exists

A task used to need a terminal tab first: ssh in, make a worktree, start
`claude`, type. This is the same start as one command from any shell. It is the
local stand-in for `claude --cloud`, which was turned down: a cloud session
reads none of the user-level `CLAUDE.md`, skills, hooks or `autoMode` rules that
this repository exists to provide, and cannot run `gh pr`.

Everything the session does afterwards — commits, the draft PR, the reviews —
comes from the global instructions, as it would in a tab. This command only
starts it.

## What it starts is an ordinary session, on purpose

On the machine that runs the task:

1. a detached tmux session named after the task;
2. in its shell, typed: `cd <checkout> && claude --worktree <name> --name <name>
   -- "$(cat <task file>)"`.

So the session is **interactive, in a tmux pane**, like one started by hand, and
everything already built around such sessions applies to it with no change:

- the agent state hook publishes `@claude_state` and its glyph on the pane, so
  the sidebar and the tab name show it ([agent-state.md](../root/.claude/hooks/agent-state.md));
- `pr-review-dispatch` counts it as live (`kind: "interactive"`) and delivers
  conflicts, red checks and review feedback to it;
- it can be reached the way any session is: its tab, `prefix + w`, or
  `MYSSH_SESSION=<session> myssh <host>` from another machine, where
  `<session>` is the tmux session's name ([Names](#names): a `.` in the task's
  name is a `_` there). With the task's name instead, `myssh` makes a new,
  empty session of that name and says nothing.

**The first version used `claude --bg`, and that is why it was replaced.** A
background session has no pane, so the hook has nowhere to publish and the
sidebar never lists it; and it registers as `kind: "bg"`, which the dispatcher
leaves out by a recorded decision
([pr-review-unattended-design.md](pr-review-unattended-design.md), non-goals).
Fitting it in would have meant a second way to do each of those things. What a
background session gave in exchange was `claude rm` removing the worktree, which
`/exit` offers as well.

The line is typed, not passed as the pane's command, so the tab is an ordinary
shell once `claude` exits and the line is in its history — the choice
`tmux-restore-ssh-tabs` made, for the same reason. The task is **not** part of
the typed line: it is free text of any length, with quotes and `$` in it, so it
is written to `${XDG_STATE_HOME:-~/.local/state}/agent-run/<name>.task` and the
line reads it. The file of a task that started is never removed: it is a few
hundred bytes and the only record of what was asked. One whose tmux session
could not be made is removed again. Both the file and its directory are
readable by their owner alone (`umask 077`), since a task is pasted text and
may hold what its author would not publish; anything else that is to read it
has to run as the same user. **A name used again overwrites the earlier
task's file.**

## The tab

One WezTerm tab means one tmux session ([tmux-session-swap.md](tmux-session-swap.md)),
so the tab is a client attached to that session:

- **started here**: `wezterm cli spawn -- tmux attach -t =<session>`;
- **started on another machine**: a local tmux session of its own with
  `MYSSH_SESSION=<session> myssh <host>` typed into it, and the tab attached to
  that — exactly what [tmux-restore-ssh-tabs](tmux-restore-ssh-tabs.md) makes
  for a session it restores.

It opens in the window of the pane the command was typed into, and focus goes
back to that pane (found through `wezterm cli list-clients`, never
`$WEZTERM_PANE`; [tmux-restore-tabs.md](tmux-restore-tabs.md) has why).

No tab is opened, and that is not an error, when `-T` is given, when the command
was reached over ssh (the WezTerm is on the machine the connection came from),
when `wezterm` is not on `PATH`, or when no WezTerm is running. The session
runs all the same, and the command to open it is printed instead. That command
is written to be pasted into zsh: the target in `tmux attach -t '=<session>'`
is quoted because zsh reads a bare `=name` as the path of a command called
`name` and fails on it. Two failures
are reported and treated the same way, since by then the session is running and
a tab is only a way to look at it: a tab WezTerm refuses, and, for a remote
start, a local session tmux could not make. In the first of those the local
session made for the tab is killed again; left behind it would be a detached
session holding a live ssh connection, one more for every failed attempt.

**A LaunchAgent is not exempt by nature.** One whose `PATH` holds Homebrew
finds `wezterm`, and on a machine with a WezTerm running the tab opens on that
screen. A scheduled task should pass `-T`.

## Names

One name is used three times: the worktree (`.claude/worktrees/<name>`, on
branch `worktree-<name>`), the Claude session, and the tmux session. So it is
limited to letters, digits, `.`, `_` and `-`, must not start with `.` or `-`,
and must be a branch name git accepts (`a..b`, `x.lock` and a trailing dot are
not). **In the tmux session's name a `.` becomes `_`**: tmux reads a dot in a
target as the window.pane separator, so a session named `v1.2` can be created
and then not addressed. A name a tmux session already has is refused.

The default is `task-<date>-<time>`. Not a slug of the task: a task written in
Japanese has nothing to make one from.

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
make a session in the main checkout refuse to merge or commit and report itself
unsafe to end.

## The other machine

The remote start is `ssh <host> 'zsh -lc "agent-run --stdin"'`, a constant, with
three things on stdin: the repository's path relative to `$HOME`, the name, and
the task.

- **A constant command line** because anything else has to survive two shells
  (the remote login shell, then `zsh -lc`), and a task is free text. Nothing
  variable is ever parsed.
- **The path relative to `$HOME`** because that is what the machines share:
  `ghq` puts a repository at the same place under each home, and this
  repository is `~/dotfiles` on both. A repository outside `$HOME` is refused
  instead of guessed at.
- **A login zsh** because that is where `PATH` gains Homebrew and `~/.local/bin`.
- **By name, not by path**, so the far end runs its own copy of this script. A
  machine where `relink` has not run since this was added answers 127, and the
  error then points at `relink` — over an ssh that reports the status. Over
  Tailscale SSH it arrives as 0, and the only clue is the far shell's own
  "command not found", printed above the error.
- **The far end checks for `claude` and `tmux` before it makes a session.** The
  start line is typed into a pane nobody is watching, where a "command not
  found" would be seen by no one while this command reported a start.
- **The far end's last line is `agent-run/ok`, and without it no start is
  reported.** ssh's exit status is not enough: Tailscale SSH reports 0 for
  every remote command
  ([tmux-restore-ssh-tabs.md](tmux-restore-ssh-tabs.md#why-sshs-exit-status-is-not-enough)).
  The error says the start was "not confirmed" and not that nothing started:
  a far end older than the marker (one that still runs `claude --bg`) starts
  its session and never says so. Look before trying again.
- **A host beginning with a dash is refused.** ssh would read it as an option,
  and `-oProxyCommand=…` is an option that runs a command on this machine.

The host comes from `-h` (or `-H`) or `AGENT_RUN_HOST`; an empty `-h` means
here. It is not written in this repository: which machine is always on is a
fact about one person's desk. Set it in the shell's local configuration on the
machines that should send their work away, and leave it unset on the one that
receives it.

## What was checked against a real `claude`, tmux and WezTerm

Claude Code 2.1.352, macOS. Each of these decided a line of the script, and
none is in the test suite, which stubs all four programs:

- **A `claude` typed into a detached tmux session's shell runs as it would in a
  tab**: `kind: "interactive"`, the user settings' `auto` mode, Remote Control
  connected, and the hooks set `@claude_state`, `@claude_session_id` and the
  label on the pane. Its `cwd` in `claude agents --json` is the worktree.
- **The whole command, run on this machine**: the session appeared, WezTerm
  opened a tab on it (`session_attached` 1), focus stayed where it was, and the
  session answered the task read from the file.
- **`--worktree <name>` puts the worktree at `<checkout>/.claude/worktrees/<name>`
  on a new branch `worktree-<name>`.** With `worktree.baseRef: "fresh"` in the
  user settings, that branch starts from **origin's default branch, not the
  checkout's HEAD**: commits not yet pushed are not in it.
- **`--` before the task is accepted**, so a task beginning with a dash is not
  read as an option.
- **`/exit` asks whether to keep or remove the worktree**, and removing it
  removes the branch too.
- **`claude` starts from a plain `ssh host 'zsh -lc …'`** and authenticates
  there. Only that form was tried; whether a non-login shell would do is not
  known.
- **The whole command, run from one machine against another** over Tailscale
  SSH: the remote tmux session appeared, the local tab reached it through
  `myssh` (`session_attached` 1 on the far side), and the remote session was
  `interactive`, with `@claude_state` on its pane and the worktree as its cwd.

Not checked: starting from launchd's environment, and whether `git push` and
`gh pr create` pass `auto` without a prompt nobody is there to answer. A session
waiting on one shows 🛑 in the sidebar.

## Testing

`bin/agent-run.test.sh` stubs `tmux`, `wezterm`, `ssh` and `claude`. Two things
keep the stubs from proving nothing:

- **The typed line is run, not compared.** The suite takes what was sent to the
  pane and runs it in a shell of the kind a pane has, with the `claude` stub
  recording its arguments and directory. A task with quotes, `$HOME`, backticks
  and a newline must arrive as one untouched argument, from a repository whose
  path holds a space.
- **The remote half is tested against itself**: the bytes the `ssh` stub
  received are fed to `agent-run --stdin`, which must start the session the
  near end described, under the tmux name the near end aims its tab at.

**That shell must not find the real `claude`.** zsh reads `~/.zshenv` even for
`-c`, and this repository's puts `~/.local/bin` first on `PATH`; an earlier
version of the suite ran the real one on the fixture tasks seven times, in the
fixture repository. It now runs with no startup files, the fixture's `$HOME`,
and a check inside that shell that refuses the line when `claude` is not the
stub.

Beyond that it checks the refusals, each before any session exists or anything
is sent (empty task, unusable name, unknown option, no repository, a name a
tmux session already has, no `claude`, a host beginning with a dash, a
repository outside `$HOME`); that a session tmux did not make gets nothing
typed and leaves no task file, and that a task file is its owner's alone; when
a tab is and is not opened, and that a refused one is not a failure; that the
command printed when there is no tab, run as it stands in `zsh -f`, hands tmux
`=<session>` as one argument (skipped where zsh is not installed); that a
refused tab for a remote start takes its local session with it, and never the
session the task runs in; that a local session tmux could not make for such a
tab gets nothing typed either; that a far end which never printed the marker
is a failure whatever ssh exits with; and that a far end given a truncated
stdin starts nothing.
