# agent-label

Short names for the tab bar and the [agent sidebar](agent-sidebar.md), asked of
a small model (`claude -p --model haiku`) once per change and cached.

| Call | Writes | Read by |
| --- | --- | --- |
| `--pane <pane>` | `@agent_short` (the session, ≤12), `@agent_what` (what is being done, ≤24, verb first), `@agent_label_sid` | tmux-pane-titles (the tab label), tmux-agents `--actors` (the sidebar) |
| `--project <name>` | `$cache/project/<name>` (≤8) | tmux-pane-titles |

`$cache` is `${XDG_CACHE_HOME:-~/.cache}/agent-label`, or
`AGENT_LABEL_CACHE`. `AGENT_LABEL_CLAUDE` names the CLI (the suite's stub).

## What the tab is called

A tab is `<project>:<session>`, built per pane by
[tmux-pane-titles](tmux-pane-titles.md) and joined with commas as before:

- **project**: the repository's name (`@git_project`, from the git common
  dir in `zsh/directory.zsh`), so every worktree of one repository shows the
  same one. A name over 8 characters is shortened by the model, which is told
  to keep the part that tells the project apart (a product name), not to
  reduce it to initials.
- **session**: the model's name for the Claude session in the pane, from
  Claude Code's own title (`✳ …`, often Japanese, so two cells a character),
  the branch and the project. Before it arrives, and for a pane with no
  agent, the branch without its type (`feature/x` → `x`), cut to 12. A shell
  in the agent's directory takes the agent's name.

The tab bar (wezterm.lua) and the sidebar then **drop the session part of a
project that only one session shows across every WezTerm tab**: one tab on a
project reads `dotfiles`, two read `dotfiles:tab-titles` and `dotfiles:sidebar`.
That is decided there and not here because only the display side sees every
tab, ssh tabs included: a remote host knows its own sessions only, and the
same project open locally and remotely would read as one each.

## When it is asked

`agent-state.sh` starts `--pane` at every Stop, in the background: the end of a
turn is when Claude Code has titled the session, and a turn must not wait on a
model. tmux-pane-titles starts `--project` when it meets a long project with
no cached name. Both run on remote hosts the same way, since the hook and the
zsh hooks run wherever the dotfiles do; nothing here depends on launchd.

The common call costs one tmux read: the session's cache holds the last title
asked about and its answer, and a title is never asked twice. **A failed
answer is cached too** (both names empty), so a host where `claude` is not
signed in tries once per title, and keeps showing the branch. A failed project
is retried after a day. The leading symbol of the title is dropped before it
is compared, since Claude Code turns a spinner there while it works and every
frame would otherwise be a new title. "Claude Code" (the title before Claude
names the session), a host name and anything without a leading symbol are not
asked about.

**A name is kept across a reworded title**: the previous short name goes into
the prompt with "keep it unless the topic has changed". A tab whose name
changes with every turn is one you stop recognising.

A name counts only for the session it was made for (`@agent_label_sid` against
`@claude_session_id`), so a pane that has gone back to a shell, or on to
another session, shows its branch again.

## The model call

`--safe-mode` turns off what would make the call part of the user's own setup:
hooks (agent-state.sh would publish the call's state onto a pane), CLAUDE.md,
skills, plugins and MCP servers. It keeps the sign-in, which `--bare` does
not: `--bare` reads only `ANTHROPIC_API_KEY`. `--tools ""` (the answer is in
the prompt), `--no-session-persistence` (it is no session to resume or to
review), a one-line system prompt in place of Claude Code's own, and
`--json-schema` for the answer. `CLAUDECODE` and `TMUX` are removed from its
environment, because the hook that starts it runs inside a Claude session and
a tmux pane. It runs in the cache directory, so no project's files are near.

The answer is read from `structured_output`, or from `result` parsed as JSON.
**Whatever it says is filtered** before it reaches tmux: the short names to
lowercase ASCII letters, digits and single dashes (no `:`, which separates the
project, no `,`, which separates panes), the phrase to lowercase ASCII words
with no tab or newline (it travels in the tab-separated `--actors` row), each
cut to its width.

One call per name at a time (a `mkdir` lock, stale after five minutes).

## Testing (`agent-label.test.sh`)

A tmux suite against a throwaway server, with a stub `claude` that keeps each
call's arguments in a file of its own (a prompt has newlines) and answers from
a file. It pins that a title is asked about once, that a turned spinner,
"Claude Code", a host name and a pane with no session are not asked about, that
a new title is asked with the previous name, that a failure is asked once and
names nothing, that the answer is filtered and the window renamed at once, and
the project cases: asked once, filtered to 8, its windows renamed, a short or
path-like name never asked (exactly 8 is not, 9 is), a failure marked, not
asked again within a day and asked after one. Also: a cached name is put back
on a pane that lost it without a call, and a held lock is left to its holder
while a stale one is taken over and released.
`agent-state.test.sh` pins that Stop, and not a tool batch, starts `--pane`.
