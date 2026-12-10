# tmux-session-swap

Swap two clients on `prefix + w`, so one WezTerm tab keeps meaning one tmux
session.

## The invariant nothing in tmux enforces

**One WezTerm tab means one tmux session.** tmux's own `w` is
`choose-tree -Zw`, whose Enter runs a plain `switch-client`: it will put a second
client on a session another client already shows, and the two tabs then mirror
each other — same window, same cursor, one tab's keystrokes moving the other's
pane — while the session the picker came *from* is left with no client at all.

Picking an "unattached" session, the one case that looks safe, is precisely the
one that creates the next orphan.

So `w` **swaps**: the client holding the chosen session is moved to the session
being vacated, and only then is the picker moved to its choice.

## Why it is two commands (`arm` then `go`)

Neither half can be done alone:

- choose-tree's command template substitutes `%%` but cannot name the *picking*
  client;
- `set -g @x "#{client_tty}"` stores the string literally — **`set-option` does
  not expand formats**, which is the same reason `@claude_glyph` is pre-computed
  by a hook (see
  [agent-state.md](../root/.claude/hooks/agent-state.md)).

`run-shell` **does** expand formats, against the client that pressed the key, so
the tty is captured in the binding body and parked in a file for the `go` step.
The binding hands it, with the pane, to `open`, which arms and then opens the
chooser. `open` is the one place the chooser is opened, because a kill opens it
again (below) and two copies of the `choose-tree` line would drift.

The window between `arm` and `go` is one keystroke wide; two clients opening the
chooser inside it would have the second overwrite the first, costing a wrong swap
and nothing worse.

**`go` reads and clears the arm before anything else**, above even resolving the
target or checking it is non-empty (the empty-target check once sat first and
was the last path that skipped it): the file means "a chooser is open right
now", so an early return that
skipped the removal left a tty on disk describing a chooser that had closed. The
binding papers over that by re-arming every time, which is exactly why it went
unnoticed.

## `x` in the chooser is routed through Enter (`pick-kill`)

The code is `bin/tmux-session-swap-kill.sh`, sourced by the script and found
beside the real file through the `~/.local/bin` link. One `readlink` is
enough: `bin/init/links.sh` makes that link by absolute path.

**On tmux 3.8, choose-tree's own `x` kills the whole server** when the row is
the session, window or pane the chooser is drawn in, which is what "close this
tab" from `prefix + w` is. 3.8 moved the y/n prompt into the pane. Its `y` is
handled inside the tree's key handler, the kill frees that pane, and the
handler then reads it (`mode_tree_get_current` in `window_tree_key`, SIGSEGV).
That is [tmux/tmux#5728](https://github.com/tmux/tmux/issues/5728), fixed in
master by 0985de0 after 3.8 shipped. Reproduced on a 3.8 build in the test
container: the server died on the native `x`, and with the binding below it
stayed up and the client moved to another session.

Tree-mode has no key table of its own, so its keys pass through the **root**
table first. `.tmux.conf` binds a root `x` that, in `tree-mode`, runs
`pick-kill`, and sends `x` on unchanged everywhere else. `pick-kill` leaves a
kill pending (the pressing client's tty, in `$STATE_DIR/kill`) and sends Enter.
The tree then exits through its own template into `go`, which is the only way
to learn the selected row: tree-mode shows it to no format. `go` finds the kill
pending and asks with a one-key `command-prompt` on that client. The kill itself runs
through `run-shell -b`, by which time no mode is left to read freed memory.
The target's shape says what to kill: `=name:` a session, `=name:idx.` a
window, `=name:idx.%id` a pane. `go` decides that once and hands `kill` the verb
along with the target, so the prompt's wording and what its `y` kills cannot
disagree.

What this costs, compared with the native `x`:

- **The tree closes on `x`**, before the question, where the native one stayed
  open around it. After the answer, `y` or any other key, `kill` reopens it
  (through `open`), so rows can be killed one after another, or spared without
  leaving. That is why the question is `command-prompt -1`, not
  `confirm-before`, which runs nothing on a no. The key reaches `kill` only as
  `#{==:%1,y}`, a 1 or a 0, never as text the shell would read. Escape still
  leaves: a cancelled prompt runs nothing. **Only a client still on the session
  it asked from gets the chooser back**: killing its own session detaches it
  (its tab closes). The client's pane is read with `list-clients`, never
  `display-message -c <tty> '#{pane_id}'`, which expands against tmux's own
  current pane rather than that client's: the suite caught a chooser opening
  in another session that way, which on a real setup is another tab.
- **On 3.8, `x` cannot be typed into the tree's search or filter prompt.** 3.8
  draws those inside the pane too, so the root `x` catches the key, and nothing
  tells a format or `capture-pane -M` (tree-mode has no `get_screen`) that a
  prompt is open. The Enter then goes to the prompt. `pick-kill` sees the tree
  still up afterwards and drops the pending kill, so the next pick is not
  turned into a kill. The `x` is lost.
- Every `x` typed anywhere goes through an `if-shell -F`, a format check with
  no process behind it.

**Not covered: `X`** (kill tagged) is untouched, and still crashes the server
the same way when the tagged rows include the chooser's own pane.

A kill pending from a chooser that never reached `go` is dropped by `arm`, which
every `prefix + w` runs first. A stale one would otherwise turn the next
ordinary pick into a kill prompt. The target waits for the prompt's answer,
`y` or not, in `$STATE_DIR/kill-target`, with the asking client's tty that the
chooser is reopened for, rather than being spliced into the prompt's command.
That command is parsed by tmux, which expands `$` and formats inside double
quotes, and then by a shell, and a session name may hold anything either one
acts on. That makes `kill` safe for any name `go` receives, but not every name
gets that far: the chooser's own template breaks on some (see "The binding
survives tmux's parser"), and such a session is reached by `x` no more than by
the swap.

`go` asks with `command-prompt -1 -b`. Without `-b` the CLI waits for the answer,
and while it waits, the `run-shell` in choose-tree's template that started `go`
holds the client's command queue.

**Remove all of it once a release carries the fix** (3.8a or 3.9). It is a
workaround for one version and costs the three things above. **It lives in a
file of its own, `bin/tmux-session-swap-kill.sh`**, sourced by the script, so
that it leaves in one piece; the script touches it in four places only. Only
the binding fails loudly when it is left half-removed. The rest stays green and
dead:

- `bin/tmux-session-swap-kill.sh`, and its name in `bin/lint-shell`;
- in `bin/tmux-session-swap`: the lines that source it, `kill_reset` in `arm`,
  `kill_take` and the `confirm_kill` branch in `go`, the `pick-kill` and
  `kill` subcommands with their header and usage lines, and the "again after
  a kill" in `open_chooser`'s comment;
- the root `x` block in `.tmux.conf`, and the "after a kill" above the `w`
  binding;
- the root `x` readback in `bin/tmux-conf.test.sh`, and its bullet in
  [tmux-conf.md](tmux-conf.md);
- the `pick-kill` section and the "through a link" case of
  `bin/tmux-session-swap.test.sh` (the link only matters for finding the file);
- "Why it is two commands"' sentence on a kill reopening the chooser; this
  section; and under Testing, the three paragraphs from "The `pick-kill`
  cases" to "the case asserted nothing".

## The binding survives tmux's parser

The binding is one `run-shell` now; the `\"%%\"` nesting moved into `open`,
one quoting level down, where `bin/tmux-session-swap.test.sh` exercises it: its
`open` case drives the chooser to Enter, which must reach `go`.
`bin/tmux-conf.test.sh` asserts the `list-keys` readback of the binding,
because losing the tty or the pane is silent: `open` exits doing nothing, and
so does `w`. The config loads without an error either way.

**The template does not survive every session name.** `open_chooser` builds it
as `run-shell '<script> go "%%"'`: a `'` in the name ends tmux's quoting, and a
`$` is expanded by the shell inside the double quotes. Such a session cannot
be reached by the swap: the tree closes and nothing happens. `$0` is left
unquoted for the same reason, as quoting it would not make such a name pass.

## Testing (`tmux-session-swap.test.sh`)

Runs against a real throwaway server with **real attached clients**, because what
it pins is the client-to-session mapping tmux is left holding. A stub could only
check the command line the script decided, and the readings that drive the
decisions (`session_attached`, `list-sessions -f`) are exactly what a stub would
freeze.

Four things make that possible, and each was a failed run first — shared with
[tmux-track-session](tmux-track-session.md), see that file for the full list:
`TMUX` must be unset; isolation is `TMUX_TMPDIR`, not `-L`; the pty comes from
`script(1)`, probed rather than branched on platform; and `default-command` must
be `sleep`, not the login shell.

Confirmed red against a plain `switch-client`: four failures, including a session
holding two clients.

The `pick-kill` cases pin the route, not the crash: the suite runs on the pinned
3.7c, whose `x` never crashed. They check that the tree is gone before anything
dies, that an `n` (or any key but `y`) kills nothing and brings the chooser
back, that the `y` kills the row's session, window or
pane and nothing else (names with `'` or `$` included), and that a stale
pending kill does not survive `arm`. No format exposes a client's prompt, so
they press `y` until the kill shows. That is harmless, because a `y` with no
prompt open goes to the idle pane. The `n` instead waits for `go` to have
exited, which `command-prompt -b` does only once the prompt is open.

The swallowed-Enter branch of `pick-kill` has no case: on 3.7c the search prompt
is on the status line, so the root `x` never sees its keys.

An earlier version refused names with quotes instead of using the file. Its
test stayed green with the refusal deleted, because a spliced quote breaks the
command anyway, so the case asserted nothing.

**Three lessons, each of which was a green test proving nothing:**

1. **Asserting on `$?` is worthless where the script ends in an unconditional
   `exit 0`** — the unarmed fallback did, so replacing that whole branch with `:`
   left the suite green. The assertion is now on the target session gaining a
   client, and *which* client moves is deliberately not asserted, because with no
   recorded tty that is tmux's choice (measured: the most recently attached one).
2. **`tmux display-message -p -t "=<session>" '#{session_attached}'` prints an
   empty string, not `0`**, when nothing is attached — a session format is
   expanded against a client — so it compares equal to another empty reading. Use
   `list-sessions -f`.
3. The `clients_on` loop needs a case with **two** incumbents, since one is also
   handled by the wrong implementation that moves only the first (verified with
   `head -1`). What it promises is about the *chosen* session — the picker lands
   there alone — not about curing the doubling, which simply moves to the vacated
   session.
