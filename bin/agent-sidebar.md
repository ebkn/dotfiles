# agent-sidebar

An always-on list of every WezTerm tab in every window, with the Claude Code
agents each tab's tmux session holds nested under it — the "open editors" pane of
an IDE, for agents. Click a row (or move to it and press enter) and that tab is
raised, in whichever window owns it, with the keyboard in it.

| Key | Where | Does |
| --- | --- | --- |
| `C-q b` | tmux | open the sidebar if it is not, and move the keyboard into it |
| `SUPER+b` | anywhere | show / hide the sidebar in every tab |
| `SUPER+e` | anywhere | keyboard into the sidebar, or back out of it |
| `j` / `k`, `g` / `G` | sidebar | down / up, top / bottom (arrows too) |
| click, `enter` | sidebar | go to that tab; on an agent row, its tmux window too |
| `/` | sidebar | filter the rows; typing goes into the filter until `esc` |
| `esc` | sidebar | close the filter; with none open, back to this tab's pane |
| `ctrl-q` | sidebar | the tmux prefix: focus moves to this tab's pane and the next key reaches its tmux |

## `C-q b`, and C-q from inside the sidebar

The sidebar is a WezTerm pane and tmux cannot reach one, so `C-q b` writes the
`agent_sidebar_focus` user var to its client's own tty and wezterm.lua's
`user-var-changed` handler opens and focuses the sidebar — the same door `--go`
uses to raise a window. It always acts on the local WezTerm, in a
`myssh` pane too. It is **not a toggle**: closing is `SUPER+b`.

Inside the sidebar fzf has the keyboard, and fzf cannot read a two-key chord.
So `ctrl-q` hands the chord over whole: focus moves to this tab's pane and a
`C-q` is sent there with `wezterm cli send-text`, so the next key reaches tmux.
Every `C-q` binding therefore works from the sidebar, and `C-q b` lands back in
the sidebar — which is why it cannot be a toggle: from inside, a toggle would
bounce you out.

## Navigation first, filtering on `/`

The list is walked more than it is searched, and typing-to-filter makes `j`/`k`
impossible. So fzf starts with `--no-input`, `j k g G /` bound, and `/` shows
the input and unbinds them so they type. Leaving the filter (`esc`, or going to
a row) hides it and binds them again. Two fzf 0.74 behaviours shaped this, both
found by the pane cases that filter twice:

- **With the input hidden, the list is not re-searched when the query
  changes**; leaving therefore runs `search()` to show every row again.
- **Neither `clear-query` nor `change-query()` took effect** in the actions
  that leave the filter, nor in `/` before `show-input`: the old query came back
  on the next `/`. `/` clears it after `show-input`, where it works.

```
▸ dotfiles                ← the tab this sidebar is in; its window comes first
🛑  3m dotfiles +1  Bash: rm -rf …  ← +1: one more agent in this directory
                          ← one blank row: the next tab
api-server
🟢 12m api-server
                          ← two blank rows: the next WezTerm window


 ssh  notes               ← an ssh tab: a tag in the tab bar's ssh purple
▶  40s notes              ← the agents of the remote session it shows


 ssh  devbox              ← remote agents no tab shows, same tag
▶   2h scratch
```

**Nothing is indented.** At 40 cells, four of them on every agent row was a
tenth of the width. A tab row and an agent row are told apart without it: a
tab's title has no glyph in front (below), an agent row always starts with one.
Space does the grouping, instead of a `── window N ──` heading, which cost a
row and said only a number: one blank row between the tabs of a window, two
between groups (a WezTerm window, a remote host, agents no tab shows), so a
window ends with a wider gap than a tab does. A blank row is a heading row to
the keys: `j`/`k` stop on it and `enter` there does nothing.

**No gap between rows, and the age is dim.** fzf's `--gap` (an empty line
after every row) was tried and dropped: it turned the one blank row between
tabs into three and set each tab apart from its own agents, so the list read
as broken in odd places and showed half as many rows. The blank heading rows
are the only spacing, as the diagram above draws it. The age is dimmed like the note: it sets the order, and once the
rows are ordered it is the least read thing on them. "Dim" is a fixed grey
(256-colour 244), not the faint attribute `ESC[2m`, which left the text
looking undimmed in the sidebar.

The tab row is the tab's own title (what the tab bar shows) **without its state
glyphs**: each agent row under it already shows its own, and the tab bar keeps
the summary. They are stripped by their exact spelling (`bare_title`), so a
glyph added to `agent-state.sh` has to be added there too; one that is not
shows up in front of the tab's name, and an ssh tab whose title carries it
matches no remote session while it does ([below](#remote-agents-sit-under-the-ssh-tab-showing-their-session)). Rows come from
`tmux-agents --actors`: the same glyphs and blocked set as `prefix + A` and the
tab bar, laid out by tab. The sidebar replaced the `prefix + a` picker, which
listed the same rows in a popup.

**Order: blocked first, then the most recently changed.** Blocked rows are the
ones worth going to; after them, the work you were just in. Agents are ordered
that way within their group, and tabs within their window by their best agent;
a tab with no agent goes last, in tab bar order. An ssh tab's agents are those
of the remote session it shows (below). "Changed" is `@claude_since`,
the time of the last state change, read from the `since` and `blocked` fields
`--actors` carries for this purpose: parsing them back out of the age or the
glyph, or keeping a copy of `BLOCKED_STATES`, would drift. Groups do not move:
windows in their own order, then hosts, then agents no tab shows, **except
that the window this sidebar is in goes first**. The windows
you are not in are the ones you scroll for; your own neighbours should not be.
The snapshot is shared by every sidebar, so it does not choose: each row is
written behind the index of its group, and `render` puts the reader's group
first and adds the two blank rows between groups. A sidebar never changes
window, so its own order is stable and the cursor does not jump.

**Only this tab's row is marked** (`▸`, bold). A bar in front of every row of
its session was tried, and read as a stray line down the left edge more than as
"here"; with this window at the top and the cursor lit, the tab row is enough.

**This tab's block is on grey, fixed; the cursor is blue-grey.** Two
looks for two things: where you are, and where `j`/`k` is. This sidebar's own
tab and the agents under it are on the band grey (`BAND_SGR`) wherever the
cursor goes. The cursor's row is lit across the whole width in `bg+`
(`CURSOR_BG`, a blue-grey, `--highlight-line`) with an orange pointer. The band
once followed the cursor's block instead, which left nothing saying where you
are. The gutter is a space: fzf draws `▌` down every row there by default,
which read as a stray white line.

fzf colours only the cursor's row, so the band is drawn into the rows' text:
every key carries its block id at the end (`t<tab>`, `h<host>`), `render`
paints this tab's block (re-opening the grey after each reset inside a row),
pads it past the edge for fzf to cut (`--ellipsis=''`), and leaves the cursor's
own row plain so `bg+` shows there. So a cursor entering, leaving or moving
inside this tab's block redraws the list; elsewhere nothing changes and
nothing is redrawn. `focus` runs `--focus {1}`, which answers
`reload-sync(--band {1})` in those cases (and for a list drawn for no key yet,
on start or after `/`); the reload's own `focus` stops there. The
redraw **is not tracked**: fzf blocks cursor movement while a tracked reload
searches, and with `--track` on every reload `jjjj` moved one row. It keeps
the cursor's index, which is right only because it redraws **the rows this
sidebar already shows** (`shown-<pane>`, copied from the snapshot whenever its
fzf loads a rebuild), never the shared snapshot: another sidebar may have
rebuilt that, reordered, and the index would then land on another row. Only
the tick, which rebuilds, tracks the key (`track-current`). The redraw is
`reload-sync`, not `reload`: an async reload empties the list while it
streams, and an enter in that moment found no row.

**No band while the filter is open.** Each letter typed moves the focus, and a
redraw there made fzf match the query again, so an enter typed right after the
query could act on a row of the half-matched list. `render` draws no band
while fzf reports the input showing (that covers the tick's reload too, which
brought it back within one `REFRESH`), `/` redraws at once with no band
(`--unband`, which also forgets the key last focused), `--focus` does nothing
while the input shows, and leaving the filter ends in `--focus {1}`.

**`--ellipsis=''` holds for every row**, not only banded ones: a long note is
cut at the pane's edge with no sign that it goes on. fzf has one ellipsis for
all rows, and the band's padding would otherwise end each grey row in `··`.

**The key's last field is who the row is, not its state**: the agent's
directory (what the row bundles), or its own pane when it has none. Tracking
compares whole keys, and with the state in it the agent under the cursor
changing state (the commonest rebuild) lost the row. Two limits remain: the
key also holds the bundle's lead window and pane, which `--go` needs, so a
different agent of the directory becoming the lead still changes it; and two
rows of one block can share a key (in practice, no longer), in which case only
the first is left plain and the cursor on the second shows the band, not `bg+`.

**The mouse wheel scrolls the screen, `j`/`k` move the cursor.** fzf's
default wheel walks the cursor a row per notch, so it is bound to
`offset-up`/`offset-down`. fzf keeps the cursor on screen, so a view scrolled
past it carries it along at the edge, and that carried move is a focus like
any other. fzf has no setting that lets the cursor leave the screen, so a
wheel that never moves the selection is not possible in fzf; the sidebar
starts with the cursor on this tab, near the top, so scrolling down carries it
from the first notch. `--scroll-off=0` makes it the very edge: with fzf's
default of 3 the wheel moved the cursor three rows before it had to. That also
lets `j`/`k` reach the edge row before the view moves. The same binding once
carried "N more above / below" labels on rules over and under the list, since
dropped.

**Agents working in one directory are one row** (`bundles`), keyed by the `dir`
field (`pane_current_path`). Several panes on one worktree are one piece of
work: nobody tells them apart to jump to one rather than the other, and a row
each only lengthened the list. The row is the first of them in the order above,
so it shows, and jumps to, the blocked or newest one; `+N` after its name says
how many more it stands for. Bundling is within a group (a tab, a host, "no
tab"), never across. It is the pane's directory, not its git worktree root: a
pane `cd`'d into a subdirectory is a row of its own, because finding the root
would cost a `git` process per pane per tick. A subagent shares its pane's
directory, so it folds into its conversation's row. An agent with no `dir` (tmux
could not tell) is a row of its own, never one bundle of "no directory".

**An ssh tab is its title behind an ` ssh ` tag** in the tab bar's colours,
purple on purple (wezterm.lua's `SSH_TAB_ACTIVE`), with the `≫` dropped
because the tag says it. Only the tag is coloured: the whole title in purple,
as it once was, drew more eye than any other row, and a red tag, tried next,
louder still. The test is the tab bar's, a `≫` in the title. The `ssh host`
heading over remote agents carries the same tag. The colours are written twice,
in wezterm.lua and in `ssh_tag`, each naming the other.

## One pane per tab, because WezTerm has no other kind

WezTerm splits panes inside a tab; there is no window-level panel. So the
sidebar is a pane wezterm.lua splits off the left of **every** tab (`top_level`,
`SIDEBAR_COLS` cells), and `SUPER+b` adds or removes all of them at once.
`update-status`, which runs about once a second, adds one to any tab opened
while the sidebar is on, and closes a tab left holding nothing but its sidebar
(its tmux client exited) — that tab would otherwise stay open showing a list
and nothing else.

Consequences worth knowing:

- **Each tab's sidebar is its own process**, so moving between tabs does not
  carry the cursor. It does not need to: each sidebar starts on, and marks
  (`▸`), the tab it is in.
- **A sidebar pane is recognised by its title (`agent-sidebar`) or its
  `agent_sidebar` user var**, both set by the script on start, and in the gap
  before that by the pane id wezterm.lua recorded at split time. Without that
  id, the next `update-status` found no sidebar in the tab and split a second
  one. The title must never contain 🛑: the blocked counter in wezterm.lua counts
  that glyph across every pane title.
- **`tab_label` skips the sidebar** when it has focus, or clicking into the
  sidebar would rename the tab `agent-sidebar`.
- The pane is spawned through `/bin/sh` to repair `PATH`: a GUI app on macOS
  inherits launchd's, which has no Homebrew prefix for tmux, fzf and jq.

## One build per tick, however many sidebars

Ten tabs are ten sidebars, and each refreshes every `REFRESH` seconds (2).
Building the list costs a `wezterm cli list`, three tmux listings, `tmux-agents
--actors` and, when a `myssh` pane is open, an ssh round trip per host — paid
ten times over it would be most of a core. So the list is built **once per
tick** into `$TMPDIR/agent-sidebar-$UID/snapshot`, whose first line is the epoch
it was built at:

- whoever finds it older than `REFRESH` takes the lock (`mkdir`, atomic) and
  rebuilds; the rest read the old snapshot rather than wait — at most a tick
  behind;
- it is written to a temp file and `mv`'d into place, so a reader sees the old
  one or the new one, never half;
- a lock older than ten ticks plus ten seconds (aged by the stamp its taker
  wrote) belongs to a builder that died holding it and is removed, so a crash
  freezes every sidebar on the old list for that long — about 30s at the
  default `REFRESH` of 2 — not forever. The ten seconds are a floor for a
  sub-second `REFRESH`, whose whole-second part is 0.

Nothing in the snapshot depends on which tab asks. Each sidebar, reading it,
puts its own window's group first, adds the two blank rows between groups and
marks its tab with `▸` (`render`); anything per-reader belongs there, never in
`build_rows`.

**The rows are not corrected against `claude agents --json`** here
(`tmux-agents.md`, "The rows are corrected"): that call is ~140ms of node per
tick, forever. The launchd `tmux-agents --sync` writes the correction back onto
the pane options every 5s, and the sidebar reads those, so it lags the live
state by at most one sync.

## Keeping the cursor still

fzf ≥ 0.73's `every(N)` event drives the refresh (`reload-sync`, so the list is
replaced only when complete), and its `track-current` with `--id-nth 1` keeps
the cursor on the same row **by its key** across that rebuild, however rows come
and go above it. Index-based tracking would slide the cursor onto a neighbour
every time an agent appeared. Only the tick tracks: the band redraw on a
cursor move does not (see "This tab's block is on grey" above). `--sync` makes
`start` wait for the first list, so `pos()` lands on this tab's row. CI pins
fzf 0.74.3.

**It never exits on its own.** enter, click, esc, ctrl-c and ctrl-q are all
bound to actions that keep fzf running; a sidebar that closed on enter would be
a picker. The one deliberate exit is a changed script, after which the sidebar
replaces itself in the same pane ([below](#a-changed-script-restarts-every-sidebar)).
If fzf exits otherwise the script loops (with a 1s pause, so a broken fzf cannot
spin) rather than let the pane close, which wezterm.lua would only replace a
second later.

Bindings run under `--with-shell='/bin/bash -c'`: fzf otherwise runs them
through `$SHELL`, and `zsh -c` rebuilds PATH, so a script or stub placed on the
caller's PATH is invisible to the binding and it silently takes another branch.
The `prefix + a` picker hit this first, with its `transform` bindings.

`FZF_DEFAULT_OPTS` is replaced, not extended: the global one (.zshenv) is tuned
for picking files, and its `--accept-nth=-1` drops the hidden key while its
`--preview` runs bat over every row.

## Going to a row

The key hidden in field 1 is `kind|tab|wezterm pane|tty|host|tmux window|tmux
pane|who|block` (`who` and `block`: above, under the band). `--go` reads the
first seven:

1. for an agent, `select-window` + `select-pane` on its tmux pane first, so the
   tab is already showing it when it comes up. That changes the session's
   current window, which only this tab's client shows: one tab = one session;
2. `activate-tab`, then `activate-pane` on the tab's own pane, so the keyboard
   leaves the sidebar, as an IDE's file list hands focus to the editor;
3. the `focus_window` user var written to that pane's tty, because
   `activate-tab` switches the tab inside the window that owns it but never
   raises that window. The CLI has no window-focus verb (checked on 20240203)
   and `window:focus()` is Lua-only, so the `user-var-changed` handler in
   wezterm.lua does it for the window owning that tty. The value is ignored,
   and re-setting the same value fires again.

**Every `wezterm cli` call carries `--no-auto-start`** (`wez()`). Without it the
CLI tries to *start* a mux server before admitting there is none — measured at
3.0–3.4s against 0.00s, on exactly the hosts (an ssh session, a remote tmux)
where there is no WezTerm to find. It costs nothing when one is running.

A row with no tab (an agent in a session no tab shows) is refused in the
header: there is nowhere to go, and `C-q w` is the key that attaches a tab to
it. It does not fall back to `switch-client`, which would repoint the tab you
are sitting in and leave two clients on one session — the state
[tmux-session-swap](tmux-session-swap.md) exists to prevent.

There is no answer key. Going to a blocked agent puts you in its pane, which is
where the prompt is; `prefix + A` still answers the first blocked agent in a
popup from anywhere.

## Remote agents sit under the ssh tab showing their session

A `myssh` tab shows one remote session, but which one is recorded only on the
remote (`tmux-track-session`, per connection), and asking would cost a second
ssh query per host per tick. The tab's title says it anyway: the local ssh
pane's `pane_title` is the remote tmux's set-titles-string, glyphs then the
window name in view. So the tab's session is the one whose agent sits in a
window of that name, and every agent of that session is listed under the tab;
going to one focuses that ssh pane, leaving the remote tmux where it is.

The match needs an agent in the window in view. A tab whose remote window has
none, or whose window name two remote sessions share, matches nothing rather
than guessing, and its session's agents stay under a `ssh host` heading with
those of sessions no tab shows. Going to one of those raises the first local
pane connected to that host.

It can still be wrong. Only windows holding an agent are seen, so a tab whose
window in view has no agent is matched to another session that does have one
in a window of the same name: likely with names tmux gives on its own (`zsh`,
`nvim`). Two ssh tabs showing one session both list its agents, and in a local
session with several ssh panes only the first one's title is read.

## A changed script restarts every sidebar

A sidebar lives as long as its tab, often for days. Every refresh runs the
script anew, so the rows follow an edit at once, but fzf's own options (spacing such as `--gap`,
the header, the key bindings) are fixed when it starts. Sidebars started before
and after a change then drew the same list two ways side by side: packed in one
tab, spaced in the next, with a removed key still in an old header.

So each sidebar notes the script's mtime when it starts, and the refresh asks
`--tick` instead of reloading directly. Once the file is newer, `--tick` ends
fzf (`become(true)`), and the loop `exec`s the script, which brings the new one
up in the same pane. It costs one short process per sidebar per refresh. A
sidebar started before this existed has no `--tick`, so it never restarts on
its own: `SUPER+b` twice (off, then on) replaces every sidebar at once.

## Testing (`agent-sidebar.test.sh`)

A tmux suite (container only). Real tmux with pty clients — the join is client
tty to session, so there must be clients — real `tmux-agents` and real fzf;
`wezterm` and `ssh` are stubs, linked as siblings of the script in one
directory, since each script finds the others beside `$0`.

The WezTerm fixture lists tab 1's **sidebar pane first**, so a version that took
"the first pane of the tab" as the tab's own picks the sidebar; removing the
sidebar filter fails three cases. The snapshot cases count `wezterm cli list`
calls, because a second sidebar rebuilding within a tick shows up nowhere else.
The pane section runs the sidebar in a pane, presses enter and esc, and asserts
**the same fzf pid** is still running: that it does not exit is the feature, and
a live pane cannot show it, since the script restarts fzf in a loop. Confirmed
by binding enter to `accept`: the pane survives, the pid changes, the case fails.

The band is checked twice. Headless, `--rows <key>` must put exactly this
tab's block on grey wherever the key is, but for the key's own row when it is
in that block, padded past the edge and re-opened after the dimmed age; an
ssh tab's sidebar greys its own block. `--focus` must answer a reload for a
move into, out of or inside this tab's block, and nothing for a move between
other rows or for the key just drawn, which is what keeps a reload from
triggering the next. In a pane, with a real fzf: on start the cursor is on
this tab's row in `bg+` and its agents are grey; after `j j j j` sent at once
the cursor is on the next tab and this tab's whole block is grey — the case
that caught the tracked reload swallowing keys. The same pane checks the
cursor's row as the one line in `bg+`, reaching the right edge
(`capture-pane -N`; that is what `--highlight-line` adds), and that `▌` appears
on that line only, not down a gutter. Two tick cases in that pane pin the
tracking: an agent appearing in the block above the cursor (dropping
`track-current` from the tick fails it,
confirmed by mutation), and the agent under the cursor changing state, whose
key must not change with it. Headless, `--band` runs on a crafted, stale
snapshot: it must rebuild nothing, and with a repeated key leave only the
first row plain; with `AGENT_SIDEBAR_SHOWN` pointing at crafted rows, it must
draw those rather than the snapshot, and `--rows` must make them the
snapshot's (the multi-sidebar case, which one pane cannot stage); and with the
filter open, `--rows` must put no row on grey. In a pane of its own (`filt`),
`/` must take the grey off the screen and esc bring it back: that return runs
through a transform nested in the one esc is bound to, which only a running
fzf shows it executes. Its refresh (57) is far past the waits, because in the
band pane a 2-second tick took the grey off anyway and hid a `/` that left it
on; and it sends `/` alone, because a typed letter could filter this tab's
rows away and hide a band left on. The filter's no-redraw rule is also checked
headless (`--focus` with the input shown, `--unband`, and `--esc` ending in
`--focus {1}`). The
mouse wheel is not driven: a wheel report written into a pane with
`send-keys -l` reached fzf as nothing.

The view's edge has a section of its own, in a pane too short for the list
(`edge`, ten lines: the hint and nine rows). `--scroll-off=0` is checked by
behaviour: `j` walks the cursor to the last row on screen and the first row
must still be shown, which any margin above 0 would have scrolled away
(confirmed with 3). The wheel binding alone is read off the running fzf's
arguments, `scroll-up:offset-up` and `scroll-down:offset-down` one assertion
each, so how the `--bind` is spelt does not matter.

The sections run one sidebar at a time, each killing its session before the
next starts. `fzf_pid` finds a sidebar's fzf by its refresh, and each section
still gives its sidebar a refresh of its own (named in the section), as a guard
should an fzf outlive its session.

The last section runs another sidebar and puts a newer file behind the same
symlink. That copy's hint is edited, so what comes up can be told to be the new
script: a mere new fzf would also come from the old loop restarting it, which
is what dropping the `exec` does (confirmed: two cases fail). It checks the pane
is not dead and that the new fzf then stays. The section must stay last, since
it leaves the symlink on the copy.

The lock cases age the lock past ten ticks while the snapshot is not, which is
the case a lock judged by the snapshot's age never reaped.

`AGENT_SIDEBAR_REFRESH` shortens or (in the suite) lengthens the tick
(`bin/testing.md` rule 2).
