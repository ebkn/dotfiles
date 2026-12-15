# tmux-popup

Open a per-tab popup session. `prefix + p` (shell), `prefix + t`
([tig](#tmux-tig)) and `prefix + o` (fzf → nvim, via `bin/fzf-nvim`) all go
through it.

Each opens a **real tmux session on the same server**, displayed in a
`display-popup`. This script owns the two rules all three share — the session is
named `_<name>_<id>`, and its command runs in `$PWD` — so the bindings in
`.tmux.conf` carry no shell quoting at all.

They used to build the `tmux new-session` line inline, which cost `\$`/`\"` in
every binding and `\\\$`/`\\\"` in the `o` one, whose fzf command had to survive
one shell further down.

## The name is a contract split across two files

The leading `_` is what `.tmux.conf`'s `@in_popup` (`#{m:_*,#{session_name}}`)
matches. Every binding that asks it refuses inside a popup (opening another
popup, and the pane keys: split, focus, resize, kill), and `prefix + d` skips
its confirmation there; the one list of them is the comment at the
`@in_popup` line in `.tmux.conf`. Renaming the scheme here without
changing that one line makes `prefix + p` stack popups with no error. Both
halves are pinned: `tmux-popup.test.sh` reads the glob from the `@in_popup` line
and matches every name it builds against it, and `tmux-conf.test.sh` evaluates
`@in_popup` against a popup-named and an ordinary session and checks each
guarded binding asks it. `tmux-track-session adopt`, `tmux-restore-tabs`,
`tmux-agents` and `agent-sidebar` (twice) also skip `_*` sessions as popups:
more readers of the same rule, none of them tied to the `@in_popup` line.

[tmux-agent-view](tmux-agent-view.md) rides the same guard with its
`_agent_<window>_<pid>` mirror sessions.

## Why `<id>` comes from `$TMUX`

The `<id>` is the third comma-separated field of `$TMUX`, the numeric session id,
and makes the popup unique per WezTerm tab — without it every tab attaches to the
same popup session.

It cannot come from a `#{...}` format: **display-popup expands formats only in
`-d`, never in the shell-command**, so `_popup_#{pane_id}` was passed through
verbatim as one shared literal name.

`-d` has already set the popup shell's directory, which is why `$PWD` stands in
for it here.

## Where `p` and `t` open: `@popup_dir`

`-d` for `p` and `t` is `#{E:@popup_dir}`, set once in `.tmux.conf`: the
Claude session's own cwd (`@claude_cwd`) when the pane runs one, the pane's
`#{pane_current_path}` otherwise. That path is the claude process's directory,
and a Bash-tool `cd` (`gw`) never moves it, so the popups opened in the checkout
a session had already left for a worktree.
[session-cwd.sh](../root/.claude/hooks/session-cwd.md) publishes `@claude_cwd`
on SessionStart/CwdChanged and unsets it on SessionEnd. `o` still uses the pane
path.

## Why the command `cd`s itself instead of trusting `-c`

`new-session -c "$PWD"` is not enough. The tmux server has a working directory
of its own: the directory of the client that started it. When that directory is
deleted later, for example a git worktree removed after merging, tmux 3.8
ignores `-c` for every new process: `spawn_pane()` only `chdir`s when `getcwd()`
on its own directory succeeds. The process gets `PWD=.` and stays in the dead
directory. `t` then showed tig for the deleted worktree's repository, not for
the one the tab was in. This was measured on a live server.

Two other guards cover plain splits and windows. `.zshrc` starts the server
from `~`, so a new server never sits in a directory that can go away. And
`zsh/directory.zsh` repairs a shell that starts in a dead directory anyway: on a
server already in that state, or one a script started from elsewhere. zsh sees
`PWD=.` there and `cd`s to `#{pane_start_path}`, which holds the `-c` directory
even though tmux never went there (`zsh/directory.test.zsh`). The popup keeps
its own `cd` because its command is not always a zsh: tig runs without one.

So the session's command is wrapped in `sh -c 'cd "$1" … exec "$@"'`. A
process can `cd` to an absolute path from a dead directory, so the popup lands
where `-d` pointed whatever state the server is in. That relies on `$PWD`, which
comes from `display-popup -d`. On the broken server, `-d` still set the popup
shell's cwd: checked live, along with the fixed script landing in the right
directory. No stub can show this, because the suite starts `tmux-popup` in its
directory itself. If a later tmux breaks `-d` the same way, `$PWD` would be `.`
and this fix would silently stop working. `-c` stays, for the
session's later windows on a healthy server. The `p` popup passes no command,
so the script supplies `$SHELL -l`, the login shell that tmux would otherwise
have started as its default.

**The `p` shell popup keeps the directory it was created in.** `new-session -A`
attaches to an existing `_popup_<id>` and ignores `-c`, so a scratch shell left
open in that tab stays where it was. That was already true when the pane itself
moved; `t` exits with tig, so it always starts fresh.

`tmux-conf.test.sh` runs the real hook against its throwaway server and
evaluates `@popup_dir` after each write, over values that are traps for one side
or the other: a trailing `;` and a literal `\;` (tmux argv), a space, a comma
(the conditional's separator, safe because it splits before expanding its
branches) and a `#{...}` (not expanded a second time). It also checks the
fallback against the pane's real directory, not just against itself, and that
both bindings ask `@popup_dir`.

## Popup colours: `popup-style default`

`.tmux.conf` sets `popup-style` and `popup-border-style` to `default`, so a
popup draws on the terminal's own background. tmux 3.8 changed the built-in to
`bg=themedarkgrey` — `gray15` (#262626) on a dark client — which is darker than
WezTerm's Everforest background. tig sets no background of its own, so it turned
near-black. Nothing showed it until the tmux server restarted: a running server
keeps its old binary after `brew upgrade`. `tmux-conf.test.sh` sets both
options to something else before it loads the config. CI pins tmux 3.7c, where
`default` is already the built-in value, so reading the loaded value alone would
pass even with the lines missing.

## Testing (`tmux-popup.test.sh`)

The one tmux script here checked against a **stubbed** `tmux` rather than a
throwaway server, and the reason is structural: the script's whole job is
`tmux new-session -A`, which *attaches*. Attaching from inside a pane is nested
attach and tmux refuses it, and `run-shell` has no pty at all
(`open terminal failed: not a terminal`) — the real path needs `display-popup`,
which needs an attached client.

So the stub records argv and the assertions are on the command line the script
decides, which is the part it owns. A second stub plays the broken server
above: it drops `-c` and runs the command from a directory it has just
deleted. The command must still report the popup directory, keep a multi-word
command's arguments, and, with no command, start `$SHELL -l`. The
load-bearing case is that every name it produces matches the glob in `.tmux.conf`'s `@in_popup` line — read from that
line, not restated — and a mismatch makes `prefix + p` stack popups silently.

**The end-to-end path cannot be automated here** — after changing `tmux-popup`,
press `prefix + p`, then `prefix + p` again inside the popup and expect "already
in a popup".

## tmux-tig

`bin/tmux-tig` runs tig and holds the popup open on failure (`prefix + t`).

Tested in `tmux-popup.test.sh`, with tig stubbed. The failing path runs in a
pane of a throwaway server (`remain-on-exit on`) because the pause reads one key
from a real terminal, so it cannot be checked by piping:

- a failing tig leaves its own message **plus** the pause line on screen, the
  pane is still alive half a second later, and `send-keys x` (one key, no Enter)
  closes it with tig's exit status;
- a succeeding tig exits 0 at once with no pause, and its arguments reach tig.

Asserting on exit status alone proves nothing — the bug this fixes was a popup
that vanished, not one that errored.

## fzf-nvim

`bin/fzf-nvim` is the `prefix + o` command, tested in the same suite with fzf and
nvim stubbed: the pick is opened after `--` (a file named like an option is still
a file), the preview reads the last tab-separated field, and cancelling still
opens nvim — the popup closes the moment its command exits.
