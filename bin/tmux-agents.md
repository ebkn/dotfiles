# tmux-agents

Every Claude Code agent by state, in three modes:

| Mode | Used by | Does |
| --- | --- | --- |
| `--actors` | [agent-sidebar](agent-sidebar.md), every tick | the ranked rows, as fields |
| `--sync` | launchd, every 5s | write the CLI's correction back onto the panes |
| `--answer-first <client>` | `prefix + A` | open [tmux-agent-view](tmux-agent-view.md) on the first blocked agent |

Run with no mode it is a usage error. It used to be the `prefix + a` picker, an
fzf popup to jump to an agent or answer it; the sidebar replaced it, since it
lists the same rows all the time and goes to a row on a click.

Rows come from the pane user options that `root/.claude/hooks/agent-state.sh`
publishes (`@claude_state`, `@claude_since`, `@claude_note`, `@claude_agents`,
`@claude_session_id`) — see [agent-state.md](../root/.claude/hooks/agent-state.md)
for what those mean and how they are derived.

## The cost is the process count

There is no real computation here — measured on this machine, a tmux round-trip
is ~5ms and a process spawn ~1.6ms, and those two numbers *are* the runtime.
`--actors` pays it on every sidebar tick, forever. It went from 13 external
calls to 6 (45ms → 25ms) when it was the picker's latency path, by:

- making one `tmux list-panes` carry the ssh columns too, instead of a second
  listing;
- letting the remote tmux write the host column through the format string,
  instead of a local `sed` per host;
- keeping rows in a shell variable, so `mktemp`/`cat` are paid only when a
  remote host actually exists;
- folding rank and render into one awk pass.

Adding a convenient pipeline stage here is not free.

## Traps

**`IFS=$'\t' read -r a b c …` silently mangles the rows.** Tab is an IFS
*whitespace* character however narrow IFS is, so runs of tabs collapse and
leading ones are stripped — and an ordinary pane has `@claude_state`,
`@claude_since` and `@claude_note` all unset, so a ten-field row arrives as six
with everything after the first gap shifted. `awk -F'\t'` does not do this,
which is why the awk version never had to know. Peel trailing columns off with
`${row##*"$TAB"}` instead of counting fields.

**A `,` inside a `#{P:...}` loop body terminates the body.** That is why the
glyph is pre-computed into `@claude_glyph` by the hook rather than derived with
`#{?@claude_state,…}` in the format.

**tmux does not interpret `\t` in a `-F` format**, so the tab is built as a
variable.

**Glyph padding is baked into `@claude_glyph`, and this script mirrors the same
rule** in its glyph field: emoji-presentation glyphs already occupy two cells,
while the narrow `▶` carries a trailing space, so a reader's columns line up
without knowing which is narrow.

## `--actors` — the rows, as fields

[agent-sidebar](agent-sidebar.md) lays the agents out under their WezTerm tab.
Which rows exist (per-actor listing over the aggregate, no `_*` sessions) is
decided once, in `render_list`'s one awk pass, which `prefix + A` picks from
too. The order it prints (`BLOCKED_STATES` first, oldest first within a rank) is
`prefix + A`'s; **the sidebar re-sorts** — blocked first, then newest — by the
`since` and `blocked` fields, and uses this order only to break ties. A change
to what the sidebar shows first is made there, not here.

Fields: key, glyph (padded to two cells), age, host, session, window id, window
name, label, note, pane id, state, since, blocked, dir, what. The key is
`host|window|pane|state`, read by `answer_verdict`; its parts are repeated as
fields so that no reader has to split it. `since` (the raw epoch, empty when
unknown) and `blocked` (`1` or empty) let the sidebar order rows its own way
without parsing the age or the glyph back, or keeping a copy of
`BLOCKED_STATES`. `dir` is the pane's `pane_current_path` (the remote one for a
remote row, since the format is sent as is), empty when tmux cannot tell. The
sidebar bundles agents by it (see [agent-sidebar](agent-sidebar.md)). `what`
is what [agent-label](agent-label.md) says the pane's session is doing
(`@agent_what`), empty unless it was said of the session now in the pane; the
format compares the two in tmux, so it costs no field and no process. It is
last so that a reader older than it reads the rest unchanged.

It skips `correct_rows`. The sidebar refreshes forever, and ~140ms of `claude
agents --json` per tick is not a cost an always-on view may impose; `--sync`
below writes the correction onto the panes these rows are read from.

## The rows are corrected, because the hooks cannot be

**Three transitions have no hook at all**: a permission prompt being answered, a
dialog being dismissed, and a turn being interrupted. The
[documented event list](https://code.claude.com/docs/en/hooks) contains none of
them, and reading 2.1.275 confirms it. So the pane options go stale in exactly
the situations an agent list exists to show — measured, 🛑 arrives 6s after the
dialog (a `setTimeout` the app cancels if you answer sooner), then stays for the
entire run of the command you approved. See
[agent-state.md](../root/.claude/hooks/agent-state.md).

`claude agents --json` is the documented way to read the live answer: the
[agent-view docs](https://code.claude.com/docs/en/agent-view) name a status bar
as the use case, and say in the same breath that the files underneath are not a
stable interface. It costs ~140ms and returns `status` (`busy` / `waiting` /
`idle`) with a `waitingFor` reason.

**It says nothing about tmux**, which is why `agent-state.sh` publishes
`@claude_session_id` on the pane: the hook is the only thing that knows
`$TMUX_PANE`, and the CLI is the only thing that knows the state. The join is
the whole mechanism. `correct_rows` does the merge; `--sync` and
`--answer-first` are the two callers that pay for it.

What the merge does, and does not, do:

- **"Blocked" here means every state that prints 🛑** — `asking`, `waiting` and
  `needs_input` — which is the same set `prefix + A` answers. Leaving one out
  leaves exactly that state stuck red, and it is the kind of gap a merge opens
  quietly: `needs_input` arrived after this correction was written, and the
  pinned case is what caught it.
- **When both say blocked, the hook data is kept whole** — its note names the
  tool (`Bash: rm -rf …`) and its per-actor listing names *which subagent* is
  blocked, and the CLI knows neither.
- **Running versus idle is corrected too, but only from `busy` or `stalled`.**
  This was originally left alone as "both unblocked", and a pane then sat at ▶
  for the rest of a session: a subagent the user interrupted fires no
  `SubagentStop` (an interrupt fires no hook at all), so its `busy` record
  outranked main's `stalled` while the CLI said `idle`. The opposite case — a
  turn woken by a background task fires no `UserPromptSubmit` — left 🟢 on a
  running session. A blank pane is deliberately excluded (a running session
  whose hooks published nothing must not light up), and so is a state a newer
  hook invented.
- **A contradicted per-actor listing is dropped**, not re-rendered: it is
  derived from the same records that were just contradicted, so keeping it would
  put the stale rows straight back and the correction would be invisible.
- **An unrecognised status is left alone.** The vocabulary belongs to the CLI,
  and mapping an unknown one onto a glyph invents a state.
- **`shell` is not one of those**, though it was treated as one at first. The CLI
  publishes four statuses — `busy`, `shell`, `idle`, `waiting` — and derives the
  third as `status === "idle" && <the user is at a shell> ? "shell" : status`, so
  it is a flavour of `idle`, which already means not blocked. Read out of the
  installed bundle (2.1.284), not inferred from watching it. Leaving it
  unrecognised made it the one value that could **strand a pane red forever**: no
  hook reports the transition into a shell either, so this poller is the only
  thing that could clear the glyph, and it declined to. A genuinely unknown value
  still has a case, with a status no CLI would emit.
- **Only local rows are corrected.** A remote pane's session is known to the
  remote machine, and asking it would be an ssh round trip per tick.
- **Every failure degrades to the uncorrected rows** — a missing CLI, a rename,
  malformed JSON. An indicator that disappears when a CLI changes is worse than
  one that is late.
- **The age of a corrected row means "since this was last confirmed"**, not
  "since the state was entered": the CLI publishes no timestamp for its status,
  and keeping the hook's would date a state it disagrees with.

## `--sync` — the correction, written back onto the panes

The WezTerm tab glyph is read straight out of `@claude_glyph` by
`set-titles-string`, and the sidebar out of the same pane options, so without
this a tab stays red for the whole of an approved command and keeps whatever
glyph it had through an interrupt.

`--sync` is run from launchd
(`launchd/com.ebkn.tmux-agent-sync.plist`, every 5s). **It is a mode of this
script, not a script of its own**, and that is the point: the rule deciding what
to correct would otherwise exist in two copies that drift — which is precisely
how `needs_input` once came to be missing from one of them.

- **It applies the correction by calling the hook** (`agent-state.sh correct`),
  never by setting the options here. `publish()` skips its tmux calls while the
  records still match what it last published, so an option written behind its
  back would make the *next* genuine transition a no-op. Which actor records a
  correction reaches is [the hook's rule](../root/.claude/hooks/agent-state.md),
  not this script's.
- **Only rows the correction actually changed are applied.** `correct_rows`
  prints every row either way, so the two listings are compared; without that, a
  tick would set four options and force a redraw on every pane, forever. Pinned
  by a case that counts hook invocations, because nothing about the *result*
  differs.
- **A tick with no Claude session under tmux costs one `tmux list-panes`.** The
  CLI call is guarded by "does any pane carry a binding", so an idle machine
  pays essentially nothing and the interval can stay short.
- **A pane the CLI agrees with is left alone, and so is a blank one.** A session
  whose hooks published nothing must not acquire a 🟢 or ▶: leaving blank panes
  alone is what stops a poller lighting up every Claude pane on the machine.
- **It never reaches a remote pane** (`collect_rows local`): an ssh round trip
  per tick is not a cost a background timer may impose, and a remote session's
  state is not this machine's to correct anyway.

`$TMUX` is constructed rather than inherited — under launchd there is none — and
the hook reads only its first field, the socket, to key its records.

**Every tmux call whose output is split on TAB passes `-u`.** A tmux client
prints control characters in a `-F` format as `_` — TAB included — unless it
believes the terminal is UTF-8, and it believes that if the locale says so **or
if `$TMUX` is set**. launchd provides neither, so until `-u` the job read every
row as one field, found no pane bound to a session, and returned early on every
tick: loaded, `last exit code = 0`, an empty log, and the tab red while the list
was green — the exact symptom this mode exists to remove, for as long as it had
existed. Nothing run from inside tmux could see it, a manual `--sync` included,
because `$TMUX` alone is enough to hide it. `-u` is a flag rather than an
exported locale because a locale name valid on macOS need not exist on Linux,
and it adds no process. The case pinning it runs `--sync` with **both** the
locale and `$TMUX` removed, against a server on the default socket of a private
`TMUX_TMPDIR` (`bare_tmux` in the suite) — run_sync's `$TMUX` would mask it. The
remote listing needs the flag for the same reason, since an ssh exec has no
`$TMUX` and a locale only if SendEnv and AcceptEnv agree; the canned ssh stub
never runs the remote tmux, so a second case has its stub run the command for
real under that stripped environment.

To check the live job end to end, publish a stale 🛑 through the hook on an
**idle** session's pane (one whose own hooks will not fire and clear it first)
and watch it go back within a tick:
`TMUX=<socket>,0,0 TMUX_PANE=<pane> ~/.claude/hooks/agent-state.sh correct waiting probe`.

**The three corrected columns are read back with `IFS=$'\t' read`**, which works
only because `pane` and `state` are never empty and the note is last: tab is an
IFS *whitespace* character, so an empty field anywhere else shifts the rest by
one. That is the same trap the pane listing documents above, and it is the thing
to check before adding a column. The note itself is safe because the CLI's
`waitingFor` reaches it through jq's `@tsv`, which escapes a tab rather than
emitting one.

## `--answer-first` (`prefix + A`)

The one move you make when the tab bar has gone red: collect, correct, rank,
open the answer view on the top blocked row. No list is drawn and nothing is
picked — the ranking already puts the agent blocked longest on top, which is the
row you would have picked. All three blocked states share the top rank, so
"longest" means across kinds of block too. When more than one is blocked,
leaving the view closes it, and the next `prefix + A` answers the next one.

**It pays the CLI up front.** It acts on one row without showing you any of
them, so it cannot afford a stale state — it would open a session that has
already been answered, or report "nothing is waiting on you" while a dialog
whose 🛑 is still 6s away sits open. 140ms before a popup opens is not
noticeable.

The row is chosen by `answer_verdict` (`ok` / `remote` / `idle`), applied to
each row's key field in ranked order; the first `ok` is the pick. "Blocked" is
`BLOCKED_STATES`, the one list the 🛑 glyph, the ranking, `correct_rows` and the
sidebar's `blocked` field read too.

**The client is passed in.** It runs under `run-shell`, whose child's `$TMUX`
names the **server**, not which of its clients pressed the key. `run-shell`
*does* expand `#{...}` in its command (`display-popup` does not; see
[tmux-popup.md](tmux-popup.md)), so the binding hands over `#{client_name}`. The
binding also spells the script's **absolute path**, because `run-shell` uses the
tmux server's environment and its `$PATH` need not hold `~/.local/bin`.

**Every way of choosing the wrong row is silent**, which is what the tests assert
against: a busy row opens the view on an agent that is not blocked, no row makes
the key dead, a remote row hands `display-popup` a window id from another
server. So `tmux-agents.test.sh` asserts on *which window the mirror is showing*,
never merely that a mirror exists.

Not finding a row is three different silences, and they are told apart on the
status line — nothing running, something red this key cannot reach (a remote
agent; the message points at the sidebar, which lists it), and everything
running fine. A key that does nothing and says nothing is indistinguishable from
tmux having dropped it.

**The remote fan-out is paid with nothing on screen**, so a `myssh` pane to a
host that is asleep costs up to `ConnectTimeout=3` of a key that looks dead.
Kept deliberately — a shortcut that could not see a remote agent would be a
second, quieter definition of "red".

## The count in the WezTerm tab bar

`prefix + A` is named by an indicator in WezTerm's tab bar (the `update-status`
handler in `wezterm.lua`), which shows `🛑 N  C-q A` whenever any agent is
blocked and nothing at all otherwise.

It is derived from the **tab titles**, not from tmux, and that is the only reason
it can exist at all: tmux formats have no loop over panes outside the current
window (`#{P:...}` is per-window), so a global count cannot be a format, and the
fallback is a `#()` subprocess on `status-interval` — exactly what the pane-option
design in [agent-state.md](../root/.claude/hooks/agent-state.md) exists to avoid.
Reading titles WezTerm already holds costs no process and no tmux round trip.

The consequence is that it agrees with the tab bar **by construction**, including
when the tab bar is wrong. That is the right direction to be wrong in for an
indicator whose only job is to explain what the tabs are already showing.

What it adds over the glyphs on the tabs themselves: one fixed place to look
rather than a row of titles that shrink and reorder, a count, the key, and
**every WezTerm window** — a red tab in a window behind this one has no other way
of reaching you.

## Remote hosts

Remote hosts need no transport of their own for the tab glyph — the same
dotfiles run there, so the remote tmux's `set-titles` already embeds its glyph
and it arrives inside the local `#{pane_title}` via OSC 2 (rendering as
`≫ 🛑 name`, glyph after the ssh marker, since the remote sends one opaque string).

The cost is that a remote contributes only its client's *active* window. This
script sees all remote windows because it queries over ssh, restricted to
`@ssh_my_machine` hosts and using a ControlMaster socket separate from the one
`myssh` deliberately disables.

No age cutoff is applied, deliberately: state lives on the pane, so it cannot
outlive the tab holding it, and closing the tab is the eviction. A list that hid
old-but-open sessions would disagree with the tab bar it exists to explain.

## Testing (`tmux-agents.test.sh`)

Runs against a throwaway tmux server carrying real pane options, since that is
the actual contract. It needs no seam in the script: the listing is read from
`--actors` (`run_actors`, through `run-shell`, which returns once the script
has), `claude` and `ssh` are stubs on `PATH`, and the hook is reached through a
fixture `$HOME`.

**Each phase starts on a fresh server** (`fresh_server`): listing, correction
and `--sync`, remote hosts, and `prefix + A` each rebuild the fixtures rather
than inheriting what the phase before added, renamed or killed. The cases
against a real client stay on one server, since they share the attached pty
client.

Two traps found while writing it, both of which made the scripts look broken
when they were not:

1. **A pane running a real shell fights the test.** The shell sources
   `zsh/directory.zsh`, whose precmd hook clears `@git_branch` when the pane is
   not in a git repository — which a temp directory never is — so options set
   right after creating a window are wiped a few hundred milliseconds later.
   Every pane in these tests runs `sleep`, never a shell.
2. A window-name counter incremented inside `$( )` is lost to the subshell, so
   every window ends up with the same name and `-t <name>` silently resolves to
   the first. Window **ids** are used instead.

**Field cases** compare the glyph field exactly, trailing space included, and
check `since` against the epoch the fixture wrote and `blocked` for every state
in both directions — a field that said `1` for everything would pass on the
blocked rows alone.

**Remote cases** cover the half with no local equivalent, and they exist because
that path went from an awk pass to a shell loop. Its failure is the quiet kind —
remote agents simply stop appearing, on a machine where you rarely have a remote
pane open to notice. The stub `ssh` stands in for the remote tmux and derives the
host column from the `-F` argument it was handed rather than hard-coding it,
because the host is prefixed by the *remote* side through the format string;
get that wrong and the host field comes out empty and the row reads as local.
The dedup case (two panes, one host, one `ssh` invocation) pins the `case` in
the host loop. These caught the `IFS=$'\t'` collapse above on the first run,
which is the whole argument for having them.

**Per-actor cases** pin the other direction: a pane carrying `@claude_agents`
contributes one row per actor and **not** an extra row for the aggregate, which
is derived from exactly those records and would otherwise count one of them
twice; a record with an empty state is skipped rather than rendered as a
plausible grey circle; the blocked subagent keeps its own glyph and note rather
than the pane's, and its key carries **its** state, so `prefix + A` answers the
row that is actually blocked and not a busy sibling in the same pane; and it
joins the same ranking, so it sorts above every busy row including the two from
its own pane. A pane without that option — an older session, or a remote host
running older dotfiles — must still render from the aggregate, so both paths are
exercised in one run. One remote pane carries a listing too, which is the only
place those control-character separators cross an ssh transport and a remote
tmux's own format expansion.

**A listing that arrived escaped** gets a case of its own, because a remote tmux
older than the pinned one stores the separators as the literal characters `\036`
/ `\037` (measured on 3.4; see
[agent-state.md](../root/.claude/hooks/agent-state.md)). `collect_rows`
normalises them back, and the case is written as that literal text rather than by
installing an old tmux: what the consumer has to cope with is the bytes that
arrive, and those are measured elsewhere. It asserts three things, and the count
is the weakest of them — a mutation that normalised `RS` but not `US` still
produced one row per actor, and was caught only by the assertions that the fields
are separated and that no escape sequence survives into the row. The real 3.4 is
checked by hand, end to end, not from CI, which has one pinned version by design.

**Its mirror image has a case too**: a listing the current tmux wrote whose
*note* contains `\036` as literal text. Normalising that would split the record,
so the rule is per row and keyed on whether a real `RS` is present. Without it
the fixture renders three rows for two actors, the third a plausible green idle
one made of the note's tail — which is how the case was written.

**Correction cases** run `--sync` with a stub `claude` — the real one would
answer about the sessions the developer has open, which are not the fixtures —
and assert the pane **options**, because that is the surface the tab glyph and
the sidebar read. They run the real hook, reached through a fixture `$HOME`
rather than a variable pointing the script elsewhere, so what is pinned is the
end of the whole path rather than an intention to call something. They pin both
directions of the disagreement (a stale 🛑 cleared, a dialog the hooks have not
reported yet reaching the pane), both directions of running versus idle, every
red state rather than just `waiting` (which is what caught `needs_input` being
left out of the merge), agreement keeping the hook's note and listing, and the
cases where nothing may change: an unrecognised status, a pane with no
`@claude_session_id`, a session the CLI does not list, and a CLI that fails or
answers with non-JSON. Another case drives `prefix + A` against a red the CLI
calls gone, because that key picks its row from the corrected list.

**Including `@claude_agents`, not only the aggregate.** The option left on the
pane is what the *next* reader sees. A pane whose `@claude_state` says busy
while its listing still holds a `waiting` record goes red again the moment
anything expands it, and nothing noticed that until a case asserted it. Asserted
in both directions, because "no longer says waiting" is also what an empty
option says, and clearing the listing would be a different bug wearing the same
result. Confirmed by stopping the hook writing the option: the stale record
survives and the case fails.

**Four of them assert cost, and they are the ones that earn their keep**, since
none of them changes anything an option-level assertion could see:

- A tick that agrees with every pane spawns **no hook at all**, and a tick with
  one disagreement reaches that pane and no other. Re-applying a state a pane
  already holds is a no-op by the time it reaches tmux, so dropping the
  comparison that finds the changed rows is invisible except to a counting stub.
- A tick **never opens an ssh connection**. The remote fixtures live further
  down the file, so at that point there is no `@ssh_my_machine` pane for a
  missing `collect_rows local` to fan out to — the case makes one.
- A tick with no pane bound to a session **does not run the CLI**. Asserted just
  after the fixtures are killed, which is the only moment in the file where that
  is true.

Beside them: the binding survives a correction (losing it makes the pane
permanently uncorrectable, which no glyph would show), a bound but blank pane
the CLI calls idle stays blank, and a tick with **no tmux server at all** — the
state a launchd job spends most of its life in — exits 0 saying nothing, or the
log named in the plist grows by a line every five seconds forever.

**`--answer-first` cases** run through `run-shell` with the client passed in,
because that is how the binding runs it, and they assert on **which window the
mirror is showing** rather than on a mirror existing: choosing a busy row opens
the view on an agent that is not blocked, and choosing a remote one hands
`display-popup` a window id from another server — which does not fail, since
`@9` exists locally too, so the key would quietly mirror an unrelated window.
The first also measures that the view is **inset**: sized to the terminal it is
indistinguishable from having jumped, which a percentage geometry cannot express.
The refusals are read out of `show-messages`, server-wide rather than
`-t <client>`: the command log records `display-message` with its argument,
which answers the question the test is really asking — *which branch ran* — where
"no view opened" would pass just as well for a script that died on line one. The
needle is the whole sentence, since that log keeps growing across sections —
and for the same reason **its presence proves nothing; its count does.** Two
cases refuse with the same sentence, so the second was satisfied by the first
one's line whether or not its own run got as far as deciding. Each refusal case
records the count before acting and waits for it to rise (`wait_said`).

Two harness traps, both of which made these pass or fail for the wrong reason:

1. **Detaching a mirror is asynchronous.** A case that leaves one attached to
   `ask-win` makes the next one, which expects exactly that window, pass in full
   with `--answer-first` never having run — so `drop_mirrors` waits for the count
   to reach zero. **Opening one is asynchronous too, in two steps:**
   `tmux-agent-view` creates the mirror session and attaches to it after, so
   "the session exists" is not "the view is open". `wait_mirror` waited for the
   session and then read the clients, which under load found none ("the view is
   showing []") — and the attach that landed late had no client yet when
   `drop_mirrors` detached, so it outlived the drop and failed the next case
   too. That was the suite's flake under amd64 emulation. `wait_mirror` now waits
   for an attached client, and `drop_mirrors` repeats its detach inside the
   wait. Measured by delaying that attach by 3s: four cases failed before, none
   after.
2. **The remote section deletes its `ssh` stub** when it is done, deliberately,
   so the local cases cannot pick it up. The remote `--answer-first` case
   therefore brings its own in `$work/sshstub`. Sharing `$work/stub` looked like
   it worked and silently used the **real** `ssh`, which fails a connection to
   `bakery` three seconds after the assertion has already given up.

The suite's own long-standing flake — about one run in ten failing with no pty
client — turned out to be **a platform probe**: the BSD/GNU `script(1)` split was
decided by *running* `script -q /dev/null true` and seeing whether it succeeded,
and that probe spawns a pty of its own. When it failed, the code fell through to
the GNU spelling on a BSD `script`, which answers `illegal option -- c` and
leaves no client behind. A platform is not something to discover by trial; it is
`$OSTYPE` now. Two more silent traps sat behind it: `script` copies its own
stdin into the pty and exits when that closes, so a `sleep` is piped in to hold
it open (killed by the trap, or it would hold the caller's stdout for two
minutes); and **`$TMUX` has to be cleared for the attach**, because the suite is
normally run from inside tmux and tmux then refuses the attach as nested even
though the socket differs — again with no client and no message anywhere the
test could see.
