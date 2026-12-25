# agent-sidebar

An always-on list of every WezTerm tab in every window, with the Claude Code
agents each tab's tmux session holds nested under it — the "open editors" pane of
an IDE, for agents. Click a row and that tab is raised, in whichever window
owns it, with the keyboard in it.

| Input | Does |
| --- | --- |
| `SUPER+b` | show / hide the sidebar in every tab |
| click | go to that tab; on a row with an agent, its tmux window too; on an agent with no tab, open one on its detached session, or say in the footer why not |
| wheel | scroll the list |

## Mouse only

The sidebar is looked at and clicked, never typed into: no key does
anything in it, and no cursor is drawn. It once had a keyboard of its own
(`j`/`k`, enter, `/` to filter, esc, `ctrl-q` to hand the tmux prefix over,
and `C-q b` / `SUPER+e` to move the keyboard into it), and with it a cursor
drawn to show where `j`/`k` was. That cursor is what made the wheel feel wrong:
fzf keeps its cursor on screen and carries it along when the view scrolls past
it, and no setting stops that, so a drawn cursor scrolled with the wheel. With
the cursor undrawn, the wheel reads as the screen scrolling.

fzf still has a cursor; it is drawn as nothing (`--pointer=' '`, `bg+` and
`fg+` the plain colours, a blank gutter). A click moves it to the clicked row
and goes there (`left-click` runs `--go {1}`). Every key and click fzf binds
by default (its DEFAULT BINDINGS) that would end it or move the cursor is
bound to nothing (`DEAD_KEYS`): a click into the sidebar leaves the keyboard
there, a stray enter (accept) or esc (abort) would end fzf, and a stray arrow
or page key would move the undrawn cursor and, since fzf keeps the cursor on
screen, the view with it. `--no-input` leaves letters and the line-editing
keys nothing to act on. The plain wheel stays fzf's own. A click on a blank
row or a heading goes nowhere, and leaves the keyboard in the sidebar until you
click elsewhere.

```
⌘b hide · C-q w switch session  ← the header: keys, not rows
                          ← and a blank line under it
dotfiles                  ← the tab this sidebar is in; its window comes first
🛑  3m dotfiles +1        ← +1: one more agent in this directory
       which branch?      ← the question it is asking you, under the name
🟢 12m dotfiles:tests
       add title cases    ← what the agent is doing
                          ← one blank row: the next tab
🟢 12m api                ← one tab on project api: no session part
       fix login
────────────────────────  ← a rule: the next WezTerm window
ssh notes                 ← an ssh tab: a tag in the tab bar's ssh purple
▶  40s notes              ← the agents of the remote session it shows
▶  2m  docs
────────────────────────
ssh devbox                ← remote agents not listed under a tab, same tag
▶   2h scratch
```

**The header is keys, not rows** (fzf's `--header`, then a line holding a
space, since fzf may drop an empty last line). The sidebar takes no key, so it
names the keys for the sidebar and the tabs it lists: `SUPER+b` and
`prefix + w`. A header is never clicked, stays put while the list scrolls, and
leaves `pos()` counting rows only. It is fixed, so a refusal (below) goes in
the footer: `change-header` would have wiped the keys.

**Nothing is indented** but the note under an agent (below). At 40 cells, four of them on every agent row was a
tenth of the width. A tab row and an agent row are told apart without it: a
tab's title has no glyph in front (below), an agent row always starts with one.
One blank row goes between the tabs of a window, and a dim rule (`─`, padded
past the edge like the band) between groups (a WezTerm window, a remote host,
agents no tab shows). The rule replaced two blank rows: a wider gap was meant to
mark where a window ends and did not read as one, and the rule costs one row
less. It is not a `── window N ──` heading either, which said only a number.
A blank row and the rule are heading rows: a click on them does nothing.

**A tab with one agent row is that row**, under the tab's title: glyph, age,
title, `+N`, and the note on the line under it (`W`, below). (Except a remote agent in a tab that mixes ssh and local:
see the ssh tag below.) A separate tab row above it said nothing the agent row did
not, and cost a line per tab. The merged row is still a tab row (`T`), so it is
bold and banded as the tab is, and its key carries the agent's tmux window
and pane, so a click goes to the agent, as a click on the agent row did. One
row means one bundle, so a tab with two agents in one directory merges too
(`+1`). It shows the tab's title, not the agent's window name: the row stands
for the tab, and the two differ only when the session shows another window.
A second agent row splits it back. The row's key changes then, so a tick that
splits or merges the row the cursor is on has nothing to track it by (where fzf
leaves the cursor then is unverified); the next tick tracks whatever row the
cursor is on. The suite covers rows added above, not this.

**No gap between rows, and the age is dim.** fzf's `--gap` (an empty line
after every row) was tried and dropped: it turned the one blank row between
tabs into three and set each tab apart from its own agents, so the list read
as broken in odd places and showed half as many rows. The heading rows (a blank
one between tabs, the rule between groups) are the only spacing, as the
diagram above draws it. The age is dimmed like the note: it sets the order, and once the
rows are ordered it is the least read thing on them. "Dim" is a fixed grey
(256-colour 244), not the faint attribute `ESC[2m`, which left the text
looking undimmed in the sidebar.

The tab row is the tab's own title (what the tab bar shows) **without its state
glyphs**: each agent row under it already shows its own, and the tab bar keeps
the summary. They are stripped by their exact spelling (`state_glyphs`, and
`TITLE_LEAD` in wezterm.lua; agent-state.sh `glyph_of` lists every copy), so a
glyph added to `agent-state.sh` has to be added there too; one that is not
shows up in front of the tab's name, an ssh tab whose title carries it
matches no remote session while it does ([below](#remote-agents-sit-under-the-ssh-tab-showing-their-session)),
and the title it leads counts as a project of its own, so another tab of the
real project loses the session part that told the two apart. Rows come from
`tmux-agents --actors`: the same glyphs and blocked set as `prefix + A` and the
tab bar, laid out by tab. The sidebar replaced the `prefix + a` picker, which
listed the same rows in a popup.

**Names are `<project>:<session>`, and a project one session shows is its
name alone** ([agent-label](agent-label.md#what-the-tab-is-called)): counted
over every tab's title, ssh tabs included, the same rule as the tab bar's
(`collapse` here and in wezterm.lua, each naming the other). It is applied to
the tab rows and to the window names on agent rows, never to what
`remote_session` matches, which compares the remote window name as it is.
Under the name, on a line of its own, an agent row shows what the agent is
doing (`what`, from agent-label, dimmed like the age), or, while it asks you
something (state `asking`, AskUserQuestion), the question instead: that is the
thing to read before going there. No other note is shown. A permission
prompt's note is the tool call (`Bash: mv …`), which said nothing worth the
line next to what the agent is doing, and it stayed for the whole run of an
approved command, since no hook reports the answer
([tmux-agents](tmux-agents.md#the-rows-are-corrected-because-the-hooks-cannot-be)).
Any other blocked agent with no `what` gets no line under it; the 🛑 says it is
blocked. Only the sidebar leaves it out: `@claude_note` and the `note` field
of `--actors` are unchanged. It once followed the name on the same line, where a 40-cell pane cut
it, often before its first word. The line is a row of kind `W` whose key is
the agent row's with the kind changed, so it is unique for `track-current`
and a click on it goes where the agent row goes. It is indented seven cells
(glyph, space, age, space), the one indent in the list, so it sits under the
name and is not read as a tab title. It is still one line: a note longer than
the 33 cells left is cut at the edge (`--ellipsis=''`, below).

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
first and adds the rule between groups. A sidebar never changes
window, so its own order is stable and the view does not jump.

**Only this tab's row is marked** (bold, no `▸`: the band already says it), **and its block is on grey.**
The block is the tab and the agents under it, the session the sidebar sits
beside, on the band grey (`BAND_SGR`) across the whole width: it says where you
are. A bar in front of every row of the session was tried first, and read as a
stray line down the left edge more than as "here". The gutter is a space: fzf
draws `▌` down every row there by default, which read as a stray white line
too.

fzf colours only its cursor's row, so the band is drawn into the rows' text:
`render` gives every key its block id at the end (`t<tab>`, `h<host>`, and
`h~` for "no tab"), paints this tab's block, re-opens the grey after each reset
inside a row, and pads it past the edge for fzf to cut (`--ellipsis=''`).
**`--ellipsis=''` holds for every row**, not only banded ones: a long note is
cut at the pane's edge with no sign that it goes on. fzf has one ellipsis for
all rows, and the band's padding would otherwise end each grey row in `··`.

**The key's last field is who the row is, not its state**: the agent's
directory (what the row bundles), or its own pane when it has none. The tick
tracks the undrawn cursor by its whole key, which keeps the view where it was
across a rebuild; with the state in the key, the agent under the cursor
changing state (the commonest rebuild) lost the row. The key also holds the
bundle's lead window and pane, which `--go` needs, so a different agent of the
directory becoming the lead still changes it.

**The mouse wheel is fzf's own.** Binding it differently was tried twice: to
`up`/`down` (the cursor walked a row per notch), and to `offset-up`/
`offset-down` with `--scroll-off=0`, first for "N more above / below" labels on
rules over and under the list (since dropped), then to move the screen and not
the selection. Neither helped while the cursor was drawn, since fzf carries it
along at the edge whatever the wheel does; the fix was to stop drawing it
(above).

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

**An ssh tab is its title behind an `ssh` tag**, unpadded so it costs three cells and one space, in the tab bar's colours,
purple on purple (wezterm.lua's `SSH_TAB_ACTIVE`), with the `≫` dropped
because the tag says it. Only the tag is coloured: the whole title in purple,
as it once was, drew more eye than any other row, and a red tag, tried next,
louder still. The test is the tab bar's, a `≫` in the title. The `ssh host`
heading over remote agents carries the same tag. The colours are written twice,
in wezterm.lua and in `ssh_tag`, each naming the other.

**A tab that mixes ssh and local tags the rows, not the tab.** Mixed means
the tmux window in view holds both ssh and local panes, or the tab holds both
local and remote agents. A tag on the title would claim the local side too, so
each remote agent row has the tag in front of its name instead and the local
ones have none. The rows are one list in the usual blocked-then-newest order,
local and remote interleaved, rather than local first.

The title of a mixed window is its local pane names alone, with no tag and no
`≫`: tmux-pane-titles names such a window `≫,dotfiles`, which drew as
`ssh ≫,dotfiles`. It is read from tmux (`window_active`, `window_name` on the
`list-panes -a` call already made) rather than from the tab title, which is the
remote title while the ssh pane is the active one. An ssh pane with no matched
agent gets no row of its own. A mixed tab whose one agent row is remote does
not merge it into the tab row: merged, it would be drawn as the untagged title. A tab mixed only by its agents keeps its title,
without the tag.

## One pane per tab, because WezTerm has no other kind

WezTerm splits panes inside a tab; there is no window-level panel. So the
sidebar is a pane wezterm.lua splits off the left of **every** tab (`top_level`,
`sidebar_width` cells, below), and `SUPER+b` adds or removes all of them at once.
`update-status`, which runs about once a second (many times a second while
tabs close), adds one to any tab opened
while the sidebar is on, and closes a tab left holding nothing but its sidebar
(its tmux client exited) — that tab would otherwise stay open showing a list
and nothing else.

Consequences worth knowing:

- **The width is held, not only set at the split.** WezTerm rescales every
  split when a window's size or DPI changes (dragging it to another display),
  so sidebars split at different moments drifted apart: 34 to 41 cells in one
  window, and one at 10, which read as closed. `update-status` puts each
  sidebar of the focused window back to `sidebar_width`: `SIDEBAR_COLS` (40),
  which is also the maximum, so a wide window does not widen it; on a window
  under 81 columns it shrinks so the tab's own pane keeps
  `SIDEBAR_MAIN_MIN_COLS` (40), but never under `SIDEBAR_MIN_PCT` (15%) of
  the tab, which takes over below about 48 columns. Every tab of a window is
  one width, so they agree. It goes through `wezterm cli adjust-pane-size
  --pane-id`, which reaches a sidebar in a tab not in front and leaves the
  focus alone; the Lua `AdjustPaneSize` acts only on the active tab's active
  pane. The cost: a sidebar dragged wider by hand springs back within a few
  seconds, and a zoomed tab is left as it is.
- **A CLI call on a pane is sent once, then not again for `CLI_RESEND_SECS`
  (3s)** (`wezterm_cli_once`): the resize above, and the `kill-pane` that
  closes a tab left holding only its sidebar. Each call is a background
  process, and the mux shows the old state until it lands, so without the
  hold every `update-status` until then sent it again, and `update-status`
  fires many times a second while tabs close. Quitting with 13 tabs left as
  bare sidebars once sent ~370 `kill-pane`s in one second (each failing
  `pane_id N invalid` after the first, each writing a
  `~/.local/share/wezterm/wezterm-log-<pid>.txt`), and WezTerm stopped
  responding. A call that fails is sent again after the hold. An
  `update-status` for a window the mux has already dropped does nothing.
- **Each tab's sidebar is its own process**, so moving between tabs does not
  carry the scroll position. It does not need to: each sidebar starts with,
  and bands, the tab it is in.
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
puts its own window's group first, adds the rule between groups and
marks its tab (`render`); anything per-reader belongs there, never in
`build_rows`.

**The rows are not corrected against `claude agents --json`** here
(`tmux-agents.md`, "The rows are corrected"): that call is ~140ms of node per
tick, forever. The launchd `tmux-agents --sync` writes the correction back onto
the pane options every 5s, and the sidebar reads those, so it lags the live
state by at most one sync.

## Keeping the view still

fzf ≥ 0.73's `every(N)` event drives the refresh (`reload-sync`, so the list is
replaced only when complete), and its `track-current` with `--id-nth 1` keeps
the (undrawn) cursor on the same row **by its key** across that rebuild,
however rows come and go above it; fzf keeps the cursor on screen, so the view
stays where it was. Index-based tracking would slide it onto a neighbour, and
the view with it, every time an agent appeared. `--sync` makes `start` wait
for the first list, so `pos()` puts the cursor on this tab's row. CI pins fzf
0.74.3.

**It never exits on its own.** A click goes somewhere and every key does
nothing (`DEAD_KEYS`); a sidebar that closed on enter would be a picker. The
one deliberate exit is a changed script, after which the sidebar replaces
itself in the same pane ([below](#a-changed-script-restarts-every-sidebar)).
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
pane|who|block` (`who` and `block`: above, under the band). A `W` row (the
note under an agent) goes as the row above it does. `--go` reads the first
seven:

1. for an agent (its own row, or a tab merged with its one agent: any row whose
   key names a tmux pane), `select-window` + `select-pane` on its tmux pane
   first, so the tab is already showing it when it comes up. That changes the session's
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

**A row with no tab opens one.** Closing a tab detaches its tmux session and
does not end it, so the agent in it runs on and stays listed. A click runs
`wezterm cli spawn … tmux attach` on that session, in the window of the sidebar
clicked. It is not `switch-client`, which would repoint the tab you are sitting
in and leave two clients on one session, the state
[tmux-session-swap](tmux-session-swap.md) exists to prevent. For the same
reason the session's clients are read at the click, not taken from the row,
which can be a tick old: if one has attached since, its tab is raised instead.
Popup sessions (`_*`) never get a tab.

The footer refuses what is left, in under 40 cells because fzf cuts a longer
line without a sign (the old message lost its useful half that way):

- `no tab found for this agent`: a remote agent no local ssh pane is matched to
  ([below](#remote-agents-sit-under-the-ssh-tab-showing-their-session)), whose
  name is dimmed in the list so the row says so before the click; or any agent
  with no tab whose pane has ended since the last refresh;
- `open outside this WezTerm`: the session has clients, none of them in a tab
  of this WezTerm, and a tab would be one more client on it;
- `could not open a tab`: the spawn failed.

**The click that focuses a window also counts.** wezterm.lua sets
`swallow_mouse_click_on_window_focus = false`; WezTerm's default on macOS is to
spend that click on the focus, so the first click on a sidebar in the other
window did nothing. The setting has no per-pane form: a click that focuses
WezTerm acts on whatever is under it, so a right click there pastes.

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
those of sessions no tab shows. Those are matched the same way against every
local ssh pane on that host, detached sessions included. A click raises the tab
showing the matched pane's session, or opens one if that session is detached.
An agent matched to no pane is refused. It used to raise
the first local pane connected to the host, which was a tab showing something
else or, when that pane's own session was detached, a refusal with tabs to the
host open. The cost: an agent whose session a tab does show, in a window with
no agent, is refused too.

It can still be wrong. Only windows holding an agent are seen, so a tab whose
window in view has no agent is matched to another session that does have one
in a window of the same name: likely with names tmux gives on its own (`zsh`,
`nvim`). Two ssh tabs showing one session both list its agents. In a local
session with several ssh panes only the first one's title decides which agents
are listed under the tab; the others are matched only for the rows under the
`ssh host` heading.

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
The pane section runs the sidebar in a pane and sends it, one at a time with a
pause after each, every key fzf ends on by default (enter, esc, ctrl-c, ctrl-g,
ctrl-q, ctrl-d), and asserts after each that **the same fzf pid** is still
running, and after all that nothing was raised: a live pane cannot show the
first, since the script restarts fzf in a loop. One at a time because an esc
with more bytes right behind it reaches fzf as one escape sequence; removing
esc alone from `DEAD_KEYS` fails its case (confirmed). The same screen must
have no background but this tab's band (its three rows) and the ssh tags', and
no `▌` anywhere: no cursor, no pointer, no gutter.

A second pane, six lines tall, as tab 7's sidebar (foxtrot, the fifteenth
row): it must start with its own tab in view (`start:pos`; starting at row 1
fails it), and every key that would move the cursor (arrows, page keys, their
ctrl spellings, tab, ctrl-l) must leave the screen exactly as it was. Then
four agents are added above; once a tick has rebuilt the list, its tab must
still be in view, kept by the same fzf (dropping `--id-nth` fails it,
confirmed: tracked by whole lines, the ages and the band change and lose the
row).

india is a tab with one agent, in a window the session is not showing: its
row must be the tab's title with the agent's glyph and age, marked and banded
from its own sidebar, and a click on it must bring the agent's window forward.
A second agent added to it must split it back into a tab row and two agent
rows. The rule is checked as dim and wider than any pane. The tall pane's
first three lines must be the keys, a blank line and the first row.

The band is checked headless: `--rows` must put exactly this tab's block on
grey, padded past the edge and re-opened after the dimmed age; an ssh tab's
sidebar greys its own block, and one with no tab of its own, or with a tab not
listed, greys nothing. The click is checked headless too (`--go` with the keys
the list built); tmux cannot deliver a click or a wheel report to fzf (one
written into a pane with `send-keys -l` reached fzf as nothing), so neither is
driven: the running fzf's arguments must bind a click to `--go {1}`, a double
click to nothing, and leave the wheel unbound.

The sections run one sidebar at a time, each killing its session before the
next starts. `fzf_pid` finds a sidebar's fzf by its refresh, and each section
still gives its sidebar a refresh of its own (named in the section), as a guard
should an fzf outlive its session.

The last section runs another sidebar and puts a newer file behind the same
symlink. That copy's mark on this tab's row is edited (`NEW` in front), so what comes
up can be told to be the new script: a mere new fzf would also come from the old loop restarting it, which
is what dropping the `exec` does (confirmed: two cases fail). It checks the pane
is not dead and that the new fzf then stays. The section must stay last, since
it leaves the symlink on the copy.

The lock cases age the lock past ten ticks while the snapshot is not, which is
the case a lock judged by the snapshot's age never reaped.

`AGENT_SIDEBAR_REFRESH` shortens or (in the suite) lengthens the tick
(`bin/testing.md` rule 2).
