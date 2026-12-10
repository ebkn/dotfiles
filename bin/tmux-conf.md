# .tmux.conf and tmux-conf.test.sh

Notes on `.tmux.conf` itself. The doc lives here because
`bin/tmux-conf.test.sh` is what pins these.

Per-feature detail is in the script docs: [tmux-agents](tmux-agents.md),
[tmux-agent-view](tmux-agent-view.md), [tmux-popup](tmux-popup.md),
[tmux-cheatsheet](tmux-cheatsheet.md), [tmux-session-swap](tmux-session-swap.md).

## `prefix + d` asks before detaching

Inside an ssh pane the chord is deliberately *not* passed through to the remote
tmux the way `p`/`t`/`o`/`g`/`u` and the focus keys are, so a mistyped `d` detaches the client in front
of you and drops you out of everything local — the expensive direction of the
mistake, and an easy one to make while working on a remote.

Popups are exempt (`#{E:@in_popup}`, the one place the `_*` glob is written; see
[tmux-popup.md](tmux-popup.md)): there `d` closes a popup, which is
what it looks like it does, and asking on the way out of a view is friction with
nothing to protect.

## Focus and resize go to the remote in a window of one `myssh` pane (`@remote_panes`)

`h`/`j`/`k`/`l` (focus) and `H`/`J`/`K`/`L` (resize) send `C-q <key>` down to
the remote tmux when the local window holds exactly one pane and it has
`@ssh_my_machine`. That is the shape of a window opened for a remote: its panes
are the remote's, and locally there is nothing to focus or resize, so the key
can only mean the remote and needs no menu.

- **The condition is the local window, not the remote's layout.** The remote may
  have one pane or five; this side cannot see it, and does not need to.
- **A second local pane turns them back to local**, even from the `myssh` pane,
  because now there is a local layout they act on. Mixing the two — focus going
  remote until the edge, then local — would need the remote's layout and was
  not attempted.
- `H`/`J`/`K`/`L` keep `-r`: the repeat window is the local tmux's, so holding
  the key re-runs the binding, and each run sends `C-q H` again.
- **Split is not in this set**, because it *is* ambiguous: a remote pane and a
  local shell beside the remote session are both things you want. `v`/`s` ask
  instead, in the menu below.

## Focus stops at the edge

`h`/`j`/`k`/`l` do nothing when the active pane is already at the window's edge
on that side (`#{pane_at_left}` and so on). tmux's own `select-pane -L/-D/-U/-R`
wraps to the far side instead, so in `local | local | ssh` an `l` from the ssh
pane landed on the leftmost local pane: the key went somewhere, but not where
it pointed.

- **It applies on both sides of ssh.** The remote runs this same config, so a
  forwarded `C-q j` also stops at the remote window's edge.
- **It is the first step towards moving across the ssh boundary.** With no
  wrap, a key pressed at the local edge from a `myssh` pane has only one thing
  it can mean: the remote. Forwarding on that condition, instead of only in a
  window of one `myssh` pane, is the planned next change; the direction that
  points at a local pane still needs the remote's layout and is not settled.

## In an ssh pane, `d` / `q` / `F12` (and `v` / `s` under myssh) ask which machine you meant

In a pane with `@ssh_host` (set by `ssh` and `myssh`), these three local
commands open a `display-menu` that names the host instead of a y/n:

| Key | `r` (myssh only) | `l` | `c` / Esc |
| --- | --- | --- | --- |
| `prefix + d` | send `C-q d` to the remote | detach the local client | cancel |
| `prefix + q` | send `C-q q` to the remote | kill the local pane (ends ssh) | cancel |
| `F12` (Cmd+W) | send `F12` to the remote | close the local window (ends ssh) | cancel |
| `prefix + v` / `s` | send `C-q v` / `s` to the remote | split the local pane | cancel |

`v`/`s` differ in one way: they ask only in a `myssh` pane. A plain `ssh` pane
has no remote tmux to split, so the key is not ambiguous there and splits
locally at once. They also ask regardless of how many local panes the window
has, unlike focus and resize above.

**Why a menu rather than a stronger y/n:** the old `detach this client? (y/n)`
read the same in every pane, so it got answered on reflex, and it was already
in place when the mistake it exists to catch kept happening. The mistake is
almost always "I meant the remote", so the menu's first item does that instead
of only refusing.

- The remote item appears only under `myssh` (`@ssh_my_machine`), where a nested
  tmux is there to receive the chord. `display-menu` drops an item whose name
  expands empty, and that is the whole mechanism. On the remote, the chord meets
  the remote's own `d`/`q` guard (its session is not an ssh pane, so a y/n),
  which is the remote's to keep.
- `F12` guards the **window**, not the active pane, because the window is what
  dies: `#{P:#{@ssh_host}}` is non-empty when any pane in it has `@ssh_host`. When
  the ssh pane is not the active one there is no remote item, since `send-keys`
  would go to the local pane.
- **`Cmd+W` asks twice in an ssh tab:** WezTerm's own `Close tmux window? (y/n)`
  and then this menu. WezTerm cannot tell an ssh tab from a local one, so only the
  second prompt can name the host. Removing WezTerm's prompt for ssh tabs would
  mean keying on the `≫` title marker, and that coupling was not judged worth it.
- **The tab's × button (and middle-click, `Ctrl+Shift+W`, the window's close
  button) asks too, but bypasses tmux:** it is WezTerm's own `Really kill this
  tab and all contained panes?` (the window button shows the window variant),
  enabled by an empty `skip_close_confirmation_for_processes_named` in
  `wezterm.lua` (the default list holds `zsh` and `tmux`, so it never asked).
  It kills only the tmux *client*: the session survives as `○ no tab` in
  `prefix + w`, and no ssh menu is shown.

## The `prefix + w` tree format (`@tree_format`)

`choose-tree -F` controls only the text after each row's `name:`. The tree
lines and the name are drawn by tmux and cannot be restyled. The `(n)` shortcut
key tmux puts in front of each name is switched off (`-K ''` in
`tmux-session-swap`'s `open_chooser`): it picked a row on a single keypress, so
a stray digit swapped tabs, and the list is walked with the arrows. The
grouping cannot be changed either: choose-tree only sorts (`-O`), it cannot
put a heading between rows, so sessions are not grouped by WezTerm window or by
attached/detached. The format
is kept in `@tree_format` and passed as `#{E:@tree_format}`. `E:` is required:
without it, the option's text would appear as-is instead of being expanded per
row. `@tree_format` only picks the row kind; each kind is an option of its own
(`@tree_pane`, `@tree_window`, `@tree_session`), so `display-message` can
expand one in a pane's context and a test can read it back. The tree itself
cannot be captured (tree-mode has no screen `capture-pane` reads).

**ssh rows are led by the host, in the ssh purple**: the ssh pane (after its
glyph, before its title), its window (before its name) and its session (right
after the name tmux draws, before `●`/`○ no tab`). No `≫`: the colour and the
host name already say it. An ssh window is named by the remote's title (its
ssh pane's `pane_title`) in place of its local name, which is only the `≫`
set-titles marker. Its title is the remote's (`🟢notes`),
which on its own reads like a local pane, so a tab that is an ssh connection
could not be told apart. A window's ssh hosts and remote titles are two
options of their own, `@tree_ssh_hosts` and `@tree_ssh_titles` (`#{P:…}` loops
over `@ssh_host`); the window row uses both, and the session row runs the first
over its windows (`#{W:#{E:@tree_ssh_hosts}}`), so the loop is written once.
The loops are what find an ssh pane that is not the active one, which the
test's layout is built to need. An ssh pane row drops the directory,
which is the local one the connection was started in and says nothing.

**Only what the tree does not already show is written.** A session row is a
green `●` when attached, which most are, and `○ no tab` (grey) when not, so the
one that stands out is the one in words. Under the one-tab-one-session rule,
"detached" means no WezTerm tab shows the session, so it is labelled that way;
a symbol accompanies the colour so the difference survives a theme where green
and grey look alike. No window or pane counts: a session's window rows are its
window count, and a window's pane rows are its pane count, though those show
only once the window is expanded (`-w` opens with windows collapsed), so a
collapsed window row no longer says how many panes it has.

A pane row shows `@claude_glyph`, then the pane title, then the directory. **It
shows the title rather than `pane_current_command`, because Claude Code reports
its version number (`2.1.284`) as the command.** The title is replaced by the
command only when it is still the default: tmux sets an unset title to `#{host}`,
matched as `#{host_short}*`. So any program that sets a title (Claude Code, nvim)
is identified by it. The title is trimmed of Claude's leading `✳ ` and cut to 30
columns. `@claude_session_id` looked like a better signal for "this is a Claude
pane", but several live Claude panes turned out not to carry it. The glyph is padded
to 3 columns because 🟢 is two columns with no trailing space, `▶ ` is two with
one, and an idle pane has none.

Two tmux details, verified on 3.7c by rendering the tree in a nested client and
running `capture-pane`:

- `#{pN:…}` pads on the **right** (left-aligned text), and `#{p-N:…}` pads on the
  left. A window row shows its name alone, with no window flags: the `*` of
  the active window was on nearly every row (one window per session), so it
  said nothing.
- `#[…]` styles in the format are rendered in tree rows (seen with
  `capture-pane -e`).

## Purple means "another machine" (`@ssh_view`)

The status bar and the active pane border go purple when the screen in front of
you is a remote's, green otherwise. `@ssh_view` is the single condition behind
both; the styles only ask it.

It is true two ways, because the two ends of an ssh connection know different
things:

- `@ssh_host`, set on the local pane by the `ssh()` / `myssh()` wrappers in
  [zsh/ssh.zsh](../zsh/ssh.zsh). This is the only signal this side has.
- a session name matching `local-*`. **The remote tmux has no idea it is being
  looked at down a wire** — and with `myssh` most of what is on screen is drawn
  by *it*: its own status line, its pane borders. So the local `@ssh_host`
  reaches almost none of it. What the remote does have is the session name
  `myssh` asks for, `local-<pane id>`, which exists only because another
  machine's pane created it.

Two consequences worth knowing before changing this:

- **Switch to a differently-named session on the remote and its chrome goes back
  to green.** Nothing about that session records where its viewer is. The name
  is the whole signal; there is no state to be stale, and nothing to clean up.
- Styles are format-expanded, so a conditional works in `status-style` just as it
  does in `pane-active-border-style` — verified against tmux 3.7c by attaching a
  client inside another tmux and capturing the rendered status line with
  `capture-pane -e`. The whole bar changes background, not just the text.

The same distinction is carried into the WezTerm tab bar by `format-tab-title` in
[wezterm.lua](../wezterm.lua), which keys off the `≫` marker that
`set-titles-string` puts in a remote pane's title and paints the tab on the same
palette. Change the marker and the tab colour goes with it, silently.

## Testing (`tmux-conf.test.sh`)

**The load-bearing discovery: `tmux -f <conf> new-session` swallows config errors
entirely** — exit 0, empty stderr, nothing in `show-messages`. Verified by
feeding it an unknown option and a `bind` with no arguments.

`source-file` is the form that reports: it prints `<file>:<line>: <error>` *and*
exits non-zero. So the test starts a server with `-f /dev/null` and sources the
config into it.

**It sources into a fixture `$HOME`, and both reasons matter.** The config's last
two lines reach into the real one:

```
run '~/.tmux/plugins/tpm/tpm'
run-shell 'f="$HOME/.tmux/plugins/tmux-fzf-url/fzf-url.sh"; … sed -i …'
```

Without the plugin manager installed `tpm` exits 127 and `source-file` reports it
on stderr, so a well-formed config failed this case on every machine but the
developer's — which is what it did in CI, invisibly, for as long as an earlier
failure hid the step. The fixture reproduces the precondition with a no-op `tpm`
instead of excusing the line in the captured stderr; excusing it would have
loosened "stderr must be empty" for everything else too, and that strictness is
the whole reason `source-file` is used here.

The second line is the sharper reason: on a machine where that plugin *is*
installed, this test used to **rewrite it in place** with `sed -i`. A test that
needs something installed should supply it, which also takes it out of the real
`$HOME`. `$HOME` is exported before the server starts, because tmux expands `~`
and `$HOME` from the **server's** environment, not the sourcing client's.

A consequence to know before reading a surprising column count below: **the
throwaway server is now deliberately plugin-free on every machine.** It was not
before — a real `tpm` loaded the developer's plugins into it while CI, where the
load failed, had none, so the cheatsheet cases were measuring a different set of
bindings depending on where they ran.

`tagged notes reach the running server` compares the notes **as a set**: every
note on a prefix-table `bind` in the file must end a row of `list-keys -N -T
prefix` (23 today, with a floor of 15). It used to compare counts, and both of
its patterns were once wrong in a way that kept it green — the server side
counted only lowercase single-letter keys (15) and the file side only the four
lines where `-N` is not the first flag — so it compared 15 >= 4, and the
"equality" this paragraph once claimed was not being checked. Fixing the
patterns made the counts equal (23 each), but a count that matches still misses
a note mangled on the way in, which is why it is now a set. The set does not
see the reverse — a tagged note on the server that the file-side grep never
collected — beyond the floor. Plain `list-keys -T prefix` prints no notes at
all; only `-N` does.

What it asserts:

- **The URL picker's key (`@fzf-url-bind`) collides with nothing.** tmux-fzf-url
  binds its key when tpm runs, after this config, so a clash is settled silently
  in the plugin's favour: `prefix + b` once answered "no urls found" instead of
  opening the agent sidebar. The test server loads no plugins, so its prefix
  table holds only the config's own keys; the keys tpm (`I`/`U`/`M-u`) and
  tmux-resurrect (`C-s`/`C-r`) bind are added from each plugin's own option,
  falling back to its default. **A new plugin that binds keys has to be added
  there**, or a clash with it goes unseen.
- `prefix + d` detaches a popup without asking. This is checked on the binding
  text with the popup branch first, because the rendered cases below never run in
  a popup. Note `list-keys -T prefix d` returns nothing on 3.7 (the key argument
  is not honoured), so the whole table is listed and the row grepped out.
- The ssh-pane menus of `d` / `q` / `F12` are asserted **as rendered**, not as
  binding text. A real client attaches to the test server from a pane of a
  second, config-free server; keys are sent through that pane, and the menu is
  read back with `capture-pane` on the outer one (a menu is a client overlay, not
  pane content). The guarded pane runs `cat -v` with `stty -ixon`, so what the
  remote item sends shows up as `^Qd` / `^Qq` / `^[[24~`. Without `-ixon` the
  `^Q` is eaten as XON. Each LOCAL item and `cancel` are checked by effect
  (client count, pane or window gone), and each of those checks is gated on the
  menu having been seen first, because "nothing detached" also holds when no
  menu ever opened. Panes are targeted by id: the config sets
  `pane-base-index`, so `.0` names nothing.
- `@in_popup` evaluates to 1 against a `_`-named session and 0 against any other,
  and `p`/`t`/`o`/`a`/`A`/`g`/`?` each refuse on it as the TRUE branch. It is checked as a
  format on the loaded server, not as text, because the glob only means anything
  once tmux expands it.
- The pane keys `v`/`s`/`h`/`j`/`k`/`l`/`H`/`J`/`K`/`L`/`q` are pressed in a
  `_`-named session holding three panes and must change nothing: no pane is
  added, moved to, resized or asked about, and "no panes in a popup" shows. A
  popup is one pane, and an agent view shows the real tab's window, so a split
  or kill there lands on the tab behind it. tmux's own `%`, `"`, `;`, `x` and
  arrow keys (plain, `C-`, `M-`) must be unbound, read off the key column of
  `list-keys -T prefix`, or they would split and kill past that guard.
- `@ssh_view` is evaluated the same way, in a plain session, a `local-*` one and
  an ssh pane, through the full `status-style` and `pane-active-border-style`
  values, so a lost `E:` (which reads the unexpanded format as always true)
  shows up.
- `set-titles-string` evaluates to the blocked glyph plus the window name, and
  over ssh to the glyph, the mark and the remote's title. The glyph and the
  mark are read from `wezterm.lua`, which counts and matches them.
- `v` in a `myssh` pane opens the menu, its remote item sends `^Qv` without a
  local split (gated on the menu, since a `v` forwarded with no menu leaves the
  same `^Qv`), cancel on `s` splits nothing on either side, and the LOCAL item
  splits even with a second local pane present. In a local pane `v` splits with
  no menu.
- The focus and resize keys `h j k l H J K L` arrive in a window of one `myssh`
  pane as `^Q<key>` and the window keeps its single pane. With a second local
  pane `j` moves focus locally and sends nothing down.
- `h`/`j`/`k`/`l` at the window's edge stay put: in a 2x2 grid each edge key is
  followed by a probe key along the other axis, which lands elsewhere if the
  first one wrapped, so a guard lost from any one key fails its own case.
- `p`/`t`/`o` send the chord on as the **true** branch of `@ssh_my_machine`,
  matched in place; `A`'s else block runs `tmux-agents --answer-first` through
  `run-shell` by absolute path with `#{client_name}`.
- `g` is pressed through the client: in a `myssh` pane it arrives as `^Qg`,
  elsewhere it runs a stub `~/.local/bin/tmux-open-github` that must receive
  the pane's tty and directory, from a pane in a directory with a space, which is what
  `#{q:…}` is for (see [tmux-open-github](tmux-open-github.md)).
- `C-]` leaves an agent view — read out of the **root** table, since a prefix
  chord there would reintroduce the nested-tmux ambiguity it exists to avoid —
  and `send-keys` the key through outside a view. Both are guarded on
  `_*`/`_agent_*`, so the assertion is on the whole command, not just the target.
- Every non-`-n` binding carries `-N`. A `-n` root binding has no reader, since
  neither `list-keys -T prefix` nor the cheatsheet shows it.
- Every tagged category appears as a heading.
- The page is one column at width 40 and two or three when wide. **Column count
  is measured from the heading rows, not line length**: an entry whose
  description is longer than the terminal, and the fixed footer, both
  legitimately exceed a narrow width.
- The `prefix + w` binding hands `tmux-session-swap open` the picking client's
  tty and pane — see [tmux-session-swap](tmux-session-swap.md).
- `@tree_pane`, `@tree_window` and `@tree_session` lead the ssh pane, the window
  and the session holding it with the host, with no `≫`, and no other row.
- The root `x` sends tree-mode through `pick-kill` and sends `x` on everywhere
  else — the tmux 3.8 choose-tree crash workaround, see
  [tmux-session-swap](tmux-session-swap.md#x-in-the-chooser-is-routed-through-enter-pick-kill).
