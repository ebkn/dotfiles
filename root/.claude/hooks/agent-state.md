# agent-state.sh — the agent state indicator

Which Claude session is running, and which is blocked — on a question it asked,
on a permission prompt, or simply on nobody having looked — is published as
**tmux pane user options** on the pane the session runs in.

Consumers are `set-titles-string` in `.tmux.conf`,
[bin/tmux-agents](../../../bin/tmux-agents.md), and `wezterm.lua`, whose
`BLOCKED_GLYPH` counts 🛑 in the tab titles for the `🛑 N  C-q A` hint.
`agent-state.test.sh` checks that every blocked state publishes that glyph and
no other state does: change it on one side only and the count reads zero, which
is a hint that silently stops being drawn.

## Published options

| Option | Meaning |
| --- | --- |
| `@claude_state` | `busy` ▶ / `asking` 🛑 / `waiting` 🛑 / `needs_input` 🛑 / `stalled` 🟢. Unset means idle. |
| `@claude_glyph` | The rendered glyph, stored ready to concatenate. |
| `@claude_since` | Epoch seconds. |
| `@claude_note` | The pending question or permission message. |
| `@claude_agents` | The per-actor listing (see below). |
| `@claude_session_id` | Which Claude session is in this pane (see below). Unset when no session is. |

Pane options rather than state files, because tmux formats read them directly —
that is what lets the tab glyph exist with no `#()` subprocess and lets
`status-interval` stay at 30s. Same storage pattern as `@ssh_host` /
`@git_branch`.

**Stop also starts [agent-label](../../../bin/agent-label.md)** `--pane`, in the
background and detached from the hook's output, which names the session for
the tab (`@agent_short`) and the sidebar (`@agent_what`) by asking a small
model. The hook publishes neither option and waits for nothing: a model call
takes seconds, and the turn has ended. `AGENT_LABEL_BIN` replaces
`~/.local/bin/agent-label` (the suite's stub).

**The separator is baked into `@claude_glyph` per glyph**, since the
emoji-presentation ones already occupy two cells while the narrow `▶` needs a
trailing space; `bin/tmux-agents` mirrors the same rule to keep its columns
aligned.

**Every glyph must carry `Emoji_Presentation=Yes` on its own**, never a base
character promoted with VS16 `U+FE0F`, because terminals and tmux disagree on
whether such a sequence is one cell or two. `⚠️` was tried for `asking` and
visibly misaligned the tab title, which is why the set is built from
single-codepoint shapes rather than from the signs these states would otherwise
want. `agent-state.test.sh` asserts that no published glyph contains `U+FE0F`.

**Hue answers one question, and it is not "which state is this".** At tab size
hue is all that resolves, and the only thing worth resolving there is whether it
is worth going to that tab. So hue groups:

| glyph | states | reading |
| --- | --- | --- |
| 🛑 red | `asking`, `waiting`, `needs_input` | blocked on you — go there |
| 🟢 green | `stalled` | the turn is over, nothing is blocked |
| ▶ none | `busy` | running; the one state you are *not* meant to look at |

Shape carries nothing further: **all three blocked states print the same 🛑**.
Which kind of block it is — a question, a permission prompt, an agent elsewhere
wanting input — does not change the answer to the only question this indicator
is asked, and a second visual axis for it only made the first one harder to
read.

Know the consequence before adding a state: **the glyph is no longer a key.** The
agent sidebar prints no state text, so a row's glyph no longer says *which*
block it is reporting. It does say that `prefix + A` applies — the key answers
all three red states, which is what keeps "red" a single actionable category —
but the state itself still travels in the row's key and state fields, so
anything that needs to tell them apart reads that, never the rendering. **A new
🛑 state must also be added to `BLOCKED_STATES` in `bin/tmux-agents`** (and to
the `case` in `unblock_actors` here): the sidebar's glyph and ranking and
`prefix + A` all read "blocked" from that one list, so a state missing from it
paints the tab red while the sidebar shows it green and `prefix + A` skips it.
A state whose note is a question for the human must also be added where the
sidebar picks what goes under an agent's name ([agent-sidebar](../../../bin/agent-sidebar.md)):
it shows `@claude_note` only for `asking` and drops every other note (a
permission prompt's is the tool call), so a question in a new state would silently go unseen there.

Both halves of this cost a revision to learn. 🔘 was worn by both `stalled` and
what is now `needs_input`, so "a worker is blocked on you" and "your turn
finished" rendered identically — and being grey it read as ▶ besides. Giving
different meanings one colour is the mistake; giving one meaning one colour is
the opposite move.

## One pane holds several actors

[Hooks fire inside subagents too, and the payload then carries `agent_id` /
`agent_type`](https://code.claude.com/docs/en/hooks), so a pane has as many live
states as it has actors: the main thread plus one per running subagent.

The first version published a single last-write-wins value, which cannot
represent that — with three subagents running, one hitting a permission prompt
published `waiting` and the next `PostToolBatch` from either of the others
overwrote it with `busy`, so the tab claimed progress while a dialog sat
unanswered.

State is therefore kept **per actor**, one small file each under
`${XDG_STATE_HOME:-~/.local/state}/claude-agent-state/<socket>-<pane>/`, and the
options are derived from them by priority:

    asking > waiting > needs_input > busy > stalled

so anything blocked on the human outranks anything still running. Ties go to the
oldest, then to whichever record carries a note. Several actors routinely enter a
state within the same second — `Stop` lands on the main thread while a worker is
already blocked — and without that last clause the main thread's noteless record
wins by being read first, hiding the one message that explains the glyph.

Files rather than more pane options, for two reasons: tmux formats cannot
enumerate options by prefix, so a per-agent option could be written but never
aggregated cheaply; and each hook writes only *its own* actor's record, so
subagents firing at once cannot lose each other's writes where one shared file
would need locking on the hottest path.

The per-actor listing is published back as `@claude_agents` — records separated
by ASCII `RS`, fields by `US`, because a note is arbitrary text from a prompt and
any printable delimiter would eventually appear inside one. That is what lets
`bin/tmux-agents` show a row per actor and, because it rides the same
`list-panes -F` format, works over ssh unchanged.

**That choice is not version-independent, and the cost of finding out was a red
CI nobody could reproduce.** On an older tmux than the one these dotfiles
install, the separators do not survive being written into the option. The
mechanism is now measured rather than guessed: **tmux 3.4 rewrites each one as
the four literal characters `\036` / `\037`** — it escapes them, it does not
drop them — and they come back that way out of `show-options -v` as much as out
of a `-F` format, so **it is the option store, not the format expansion**. 3.7c
round-trips the raw bytes untouched. Measured by writing the bytes and comparing
hex in and hex out, on both versions, in a container; the earlier reading that
the `RS` byte was "lost" was the same fact seen through a split that no longer
matched.

Every printable form tested — a literal `\036`, one backslash, two — round-trips
on **both** versions, so the escaped text is stable once it exists.

**The separators are only safe because no free text can contain one.** Every value
that reaches a record is stripped of control characters — `JQ_CLEAN` does it for
the hook payloads, and `record()` does it again for the one value that never saw
jq. That second half was missing: `correct`'s note comes from the CLI's
`waitingFor` by way of `bin/tmux-agents`, whose jq hands it over with `@tsv`, and
**`@tsv` escapes only tab, newline, return and backslash** — so an `RS` survived
the trip, split its own record, and produced a phantom row whose state was the
tail of the note. Exactly the failure `JQ_CLEAN` was written to prevent, reaching
`record()` around the side of it. Cleaning now happens in `record()` itself, which
is what forges a record, rather than in each of its callers. Not a hypothetical
source: `waitingFor` can carry an MCP elicitation message, which comes from
whichever server raised it.

Three consequences:

- **CI builds a pinned tmux** (`.github/workflows/lint-and-test.yml`), the same
  version `brewfiles/Brewfile-shell` installs, and prints `tmux -V` before the
  suite runs. Keep the two in step.
- **`bin/tmux-agents` normalises the escaped form back to the raw bytes** as rows
  enter `collect_rows`, so nothing downstream has to know which version wrote
  them. This is what makes the per-actor rows correct over ssh, where the
  *remote* tmux expands the format and its version is not the one running the
  agent list. Done with parameter expansion behind a `case` guard, because that path
  is latency-critical and its cost is process count.

  **Row by row, and only where no real `RS` is present.** A note is text from a
  prompt, so one can legitimately contain `\036` as four characters, and
  rewriting those would split the record in half — the very confusion the raw
  bytes were chosen to avoid, arriving from the other direction. A listing a
  storing tmux wrote always carries at least one real `RS`, because the producer
  terminates every record with one, so that presence is what separates "escaped
  by an old tmux" from "text that looks like an escape". It cannot be decided for
  the run as a whole: a local pane on the current tmux and a remote one on an
  older tmux arrive in the same listing and need opposite treatment.
- **Untreated, the failure was worse than "mangled".** The whole listing arrives
  as one record whose first field is not a recognised state, and an unrecognised
  state deliberately still renders — as the last-rank glyph, 🟢. So a blocked
  subagent on an older remote showed up as a green idle row: not garbled, but
  actively reassuring, which is the one outcome this list exists to prevent. The
  aggregate options carry no control characters and were never affected, which is
  exactly why nothing noticed.

Keyed by socket *and* pane id: a pane id is only unique within one server.

`SubagentStart` / `SubagentStop` maintain the set. **`Stop` deliberately does
not clear it**, because a backgrounded agent outlives the turn that launched it
and dropping it there would hide exactly the agent most likely to be waiting on
you. The residue is a subagent that dies without firing `SubagentStop` — the
common case is one the user interrupts, since an interrupt fires no hook — whose
`busy` record outranks main's `stalled`. The poller removes it once the CLI calls
the session idle (`correct stalled`, below); without the poller it sticks until
a new session or `SessionEnd` clears the pane (a compaction does not).

## A permission prompt belongs to nobody

**The `Notification` for a permission prompt carries no `agent_id`.** Measured
against 2.1.270 by logging raw hook stdin: a prompt raised inside a subagent
arrives as

    {"session_id":…,"message":"Claude needs your permission",
     "notification_type":"permission_prompt"}

byte for byte what the main thread's own prompt sends — no `agent_id`, no tool
name — while the `PostToolBatch` from that same subagent *does* carry one.

Filed against `main`, which is what this hook did until then, that published 🛑
at a thread which was not blocked, and it then **stuck**: a `waiting` record is
cleared only by that actor's own next `PostToolBatch`, and a main thread parked
on `Waiting for N background agents` fires none. The tab sat red for the whole
length of a subagent run with nothing on screen to answer — the inverse of the
masking bug the per-actor records were introduced to fix, and just as useless.

`PermissionRequest` is the surface that does carry `agent_id`/`agent_type`, plus
`tool_name` and `tool_input`, so attribution is taken from there and the prompt
lands on the actor that is really blocked. Two consequences worth knowing:

- **It publishes nothing.** It fires *before* the permission rules are applied,
  so it is not proof that a dialog opened — an allow-rule or auto mode settles
  most calls with no prompt at all. Publishing `waiting` from it would paint 🛑
  over every auto-approved long-running command until it finished. It writes a
  single `pending` record; the `Notification` remains the thing that means "a
  modal is open", and claims that record when it arrives.
- **The note gets better.** `Bash: rm -rf /tmp/x` instead of the contentless
  "Claude needs your permission", because `tool_input` is in that payload and
  nowhere else.

One `pending` slot, last writer wins: two prompts racing on one pane
misattribute the second, which is still strictly better than attributing every
prompt to a thread that is not blocked. A record left by a call that was allowed
*without* a prompt is dropped by the `PostToolBatch` that carries its result, so
the window in which a stale note exists is exactly the window in which a prompt
could be open.

An MCP server's `elicitation_dialog` raises no permission request, so it still
lands on `main` — where such a dialog almost always belongs.

## What hooks cannot see, and the binding that answers it

**No hook fires when a permission prompt is answered, when a dialog is
dismissed, or when a turn is interrupted.** That is not an oversight here: the
[documented event list](https://code.claude.com/docs/en/hooks) has no event for
any of the three, and reading 2.1.275 confirms it — the allow path of the
permission decision runs telemetry and no hook at all, an interrupt during a
dialog returns a plain `deny`, and `Stop` is "right before Claude concludes its
response" while `StopFailure` is an API error.

Three consequences. The first two were measured by timing the hooks; the third is
read out of the CLI's source, and the distinction is kept because it is the one
that decides how bad it is:

- **🛑 arrives 6 s late, or not at all.** `waiting` rides the `Notification`,
  which Claude Code arms as `setTimeout(…, 6000)` and *cancels* when the prompt
  resolves. Measured at +6.018 s and +6.023 s; a prompt answered in 5.68 s
  published nothing.

  **Publishing `waiting` from `PreToolUse` instead was considered and declined.**
  It would remove the delay outright, and the poller retracting a wrong red within
  5 s is what would make it survivable at all — but the cost lands on the common
  case: *every* auto-approved call would flash red, and most calls are
  auto-approved. A glyph that blinks on work that was never blocked is worse than
  one that is late on work that is, because it is the frequent case that decides
  whether the indicator gets believed. Revisit only if the delay is measured to
  cost more than the noise would.
- **🛑 then stays for the whole of the approved command**, because the only
  thing that clears it is that actor's next `PostToolBatch`, which lands when
  the tool *finishes*. Measured against a 25 s command: the pane's own state
  flipped back at the moment of approval, the glyph did not.
- **An interrupted turn keeps whatever glyph it had** until the next prompt, so
  far as the hooks go — nothing fires, so the pane option is simply never
  rewritten. **But the CLI's own answer is right immediately**, which bounds it:
  the status is not pushed by an event at all, it is *computed when read* —
  `status: isLoading || delegatedActive ? "busy" : "idle"`, with a pending dialog
  checked first and returning `waiting` plus its reason. An interrupt clears the
  loading flag, so the very next `claude agents --json` says `idle`, and the 5 s
  poller takes the glyph down. Read out of the installed bundle, not inferred
  from watching a glyph: previously this bullet was inferred, and it was the only
  one of the three whose blast radius was unknown.

The state itself is not missing, only the event: Claude Code tracks
`status` — **four values, `busy` / `shell` / `idle` / `waiting`** — with a
`waitingFor` reason, and `claude agents --json` is the documented way to read it — the agent-view docs
name a status bar as the use case, and say in the same breath that the files
underneath are *not* a stable interface. Measured: 140 ms, no TTY needed, and
`waiting` / `permission prompt` appears the moment the dialog opens.

`shell` is the one that took a second look. It is **a refinement of `idle`**, not
a fourth independent state: the CLI derives it as
`status === "idle" && <the user is at a shell> ? "shell" : status`, read out of
the installed bundle (2.1.284) rather than inferred from watching it. So it means
not blocked, and `bin/tmux-agents` treats it as `idle`. It was left in the
unrecognised bucket at first, which made it the one status that could strand a
pane red forever: no hook reports the transition into a shell either, so the
poller is the only thing that could clear the glyph.

**Those rows carry `sessionId` and nothing about tmux; `$TMUX_PANE` is known
only inside a hook.** `@claude_session_id` is that join, published when a
session starts and refreshed at each compaction, and it is the whole reason
this hook touches `SessionStart` payloads at all. It is deliberately not
cleared by `clear_opts` — that runs whenever the last actor goes — so the
binding outlives every state the session passes through. Only the session
ending (`SessionEnd`) or a new session starting in the pane unbinds it; a new
session whose payload names no id leaves the pane unbound.

A session that was already running when this landed has no binding, because
`SessionStart` has come and gone for it — its settings were read at launch and
still say `clear`. **A consumer must therefore treat a pane with no
`@claude_session_id` as "unknown", never as "not a Claude pane"**, and fall back
to the published state for it. The bindings appear as sessions restart.

### `correct` — the half that is not a hook

Two consumers act on that binding. `tmux-agents --answer-first` (`prefix + A`)
corrects the rows it picks from, which fixes that one pick and nothing else; the
WezTerm tab glyph and the sidebar read the pane options and stay wrong.
`tmux-agents --sync` is the poller that fixes the options themselves, and it
does so by calling this hook:

```
agent-state.sh correct <busy|stalled|waiting> [note]
```

with `TMUX` and `TMUX_PANE` set to the pane it is correcting.

**The poller runs from launchd (`launchd/com.ebkn.tmux-agent-sync.plist`, a 5 s
`StartInterval`), and linking that plist is not loading it.** `bin/relink` links
it; `bin/launchd-load` loads it, and is deliberately not called by `relink` —
loading an agent is a decision about a machine, not a fact about the file layout.
`bin/launchd-load --status` says which are running. Until it is loaded there is
**no symptom but the bug this whole mechanism exists to fix**: the tab glyph and
the sidebar stay stale, which reads as the feature never having worked rather
than as an unloaded agent. See
[launchd-load.md](../../../bin/launchd-load.md).

Loaded and succeeding are also different, and both silent. `launchctl print
gui/$UID/com.ebkn.tmux-agent-sync` gives `runs` and `last exit code`; the end-to-end
check is that every pane carrying `@claude_session_id` agrees with
`claude agents --json` — with `stalled` standing for the CLI's `idle`. **`stalled`
alone proves nothing**, since a resumed session and an unread finished turn both
publish it from the hooks. **Nor does a manual `tmux-agents --sync` from a pane**:
it inherits `$TMUX`, which makes tmux keep the TAB separators that launchd's
bare environment turned into `_` — the job was loaded, exiting 0 and correcting
nothing until `-u` went in. See [tmux-agents.md](../../../bin/tmux-agents.md).

**It goes through the records, never straight to the pane options, and that is
load-bearing.** `publish()` skips its tmux calls when the records still match
`.published`, so an option written behind its back would make the *next* genuine
transition a no-op: a second permission prompt re-records the same `waiting` at
the same timestamp, derives byte-identically to what `.published` already holds,
and the pane keeps the corrected ▶ with a modal open. One writer for the
records, one publisher for the options.

Three rules follow from the CLI's answer being about the **session**, not about
an actor:

- A correction **away** from blocked demotes *every* blocked actor record to
  `busy`, not just `main`. The record that sticks is typically a subagent's — a
  prompt raised inside one, then approved — so correcting `main` alone leaves
  the aggregate blocked and the tab red, which is the bug and not the fix. It
  also drops the pending note, whose call has just been shown to have been
  settled without a prompt. Demoted rather than deleted: forgetting a live
  subagent sends its next `PostToolBatch` to `main` (see `has_agents`).
- A correction to **`stalled`** goes further and deletes *every* subagent
  record. The CLI computes `busy` as `isLoading || delegatedActive`, and
  `delegatedActive` is true while any `local_agent` / `remote_agent` /
  `in_process_teammate` / `local_workflow` task is still running (read out of
  the 2.1.296 bundle). So `idle` means no ordinary subagent is alive and the
  reason for demoting does not apply, while a demoted `busy` is exactly the
  record that stuck: an interrupted subagent held its pane at ▶ for the rest of
  the session. Two kinds are exempt from `delegatedActive` and can outlive an
  `idle` — an idle in-process teammate and a long-running remote agent — as can
  a subagent starting between the CLI read and the correction. Forgetting any
  of them costs its next batch being filed under `main` until a later tick
  corrects the glyph, not a glyph stuck for the session.
- A correction **towards** blocked never overwrites `asking`. The CLI reports
  the same `waiting` for a question and for a permission prompt, and the
  question text is the one thing no other surface carries.

The state is re-checked against the vocabulary here rather than trusted, because
the caller is a separate script: an unknown value reaching `glyph_of` would
publish a live state name with no glyph at all, and the note is bounded to 120
characters like every other caller's — `derive` truncates only the *aggregate*,
so an unbounded `waitingFor` would otherwise reach `@claude_agents` whole.

**The two corrections date a state differently, and the difference is visible.**
This one goes through `record`, so it keeps `record`'s rule that a timestamp is
when the actor *entered* the state — re-confirming `busy` does not restamp it,
which is right, because the pane really has been busy since then and the
flagship case (main already `busy`, a subagent holding the contradicted
`waiting`) reaches exactly it. `bin/tmux-agents`' `correct_rows` instead stamps
a corrected row with `now`, having no per-actor record to consult — but only
`prefix + A` reads that stamp, to pick a row, and nothing displays it: `--sync`
also corrects, but hands this hook only the state and note, and `--actors` is
never corrected. So the sidebar's age is always `@claude_since`.

## Registration

Registered on `SessionStart` (`start`: a new session clears and binds, a
resumed one opens `stalled`, a compaction keeps the pane — see below),
`SessionEnd` (`clear`), `UserPromptSubmit` / `PostToolBatch` (busy), `PreToolUse` with matcher `AskUserQuestion` (asking),
`PermissionRequest` (attribution only, publishes nothing), `Notification`
(waiting / needs_input), `Stop` (stalled), and `SubagentStart`/`SubagentStop`
(register / forget an actor).

Modes name the transition and states name what is published, so they need not
match: the `done` argv mode is the Stop transition and publishes `stalled`,
which also spares `settings.json` a lockstep edit.

### A resumed session opens `stalled`

`claude --continue` reopens a conversation that already holds a finished turn
whose next move is yours, so the pane says so from the moment it opens.
Previously a resumed session was indistinguishable from an empty shell until you
typed — the wrong way round, since the sessions worth finding again are exactly
the ones you left in the middle of something.

It keys on `SessionStart`'s `.source`, and **only `resume`**. `startup` and
`clear` are new conversations with nothing to have left unread. `fork` is
arguably the same case as `resume` and is left out only until it is wanted; it
is one word.

**`compact` neither clears nor publishes.** It fires after a manual `/compact`
and **mid-turn** after auto-compaction, and either way the same session goes on
in the same pane. `start` used to clear on it like on any other source, so the
glyph vanished from a live session — after a `/compact`, until you next typed —
and the sidebar dropped the row with it. Publishing `stalled` instead would
paint 🟢 over a working session. So the records and options stay as they are,
and only the session-id binding is refreshed from the payload.

**The field is read with `jq`, not matched in the string, and that is not
style.** `SessionEnd` also carries the literal `resume` — as its `reason`, when
the session ends because one was resumed elsewhere — so `case "$json" in
*resume*)` would light up a pane whose session had just *ended*. `.source` is a
different key and only `SessionStart` has one. Since the two events now land on
different modes (`start` and `clear`), `SessionEnd` cannot reach this branch at
all; the rule stands anyway, because a substring match written inside `start`
would fail the same way. `start` runs once per session plus once per
compaction, and it shares its `jq` pass with the session-id binding, so the
fork it costs is affordable where the `busy` path would never allow it.

## Cost

It takes the transition as an **argv mode**, not from the stdin JSON's
`hook_event_name`, so the hot paths need not parse stdin at all: `PostToolBatch`
fires once per tool batch and exists solely to clear `waiting`/`asking` back to
`busy` once a prompt is answered, so it must stay cheap.

It reads stdin on the hot paths only while a subagent is actually registered on
the pane — with one actor there is nothing to attribute — and when it does, it
attributes with
**jq, never a shell regex over the raw payload**: `PostToolBatch` carries the
*content* of every tool result in the batch, so a file the agent just read can
contain the text `"agent_id"` and would silently file the main thread's state
under a subagent that does not exist.

`PermissionRequest` does spawn a `jq`, and that is affordable only because it is
a cold path: measured in auto mode it fires for the calls that need a decision
(an `rm` against an `ask` rule) and not for the allow-listed ones around them —
a plain `hostname` raised none. If a future version fires it per tool call, this
is the first thing to re-measure.

Publishing is skipped outright when the derived options are byte-identical to
what was last published, which is what pays for the file work: a subagent
reporting `busy` on a pane that is already `busy` now costs no fork at all, where
the previous version spent four `tmux` calls on every batch.

A publish that does change something goes out as **one** `tmux` invocation: the
five option writes and the redraw are queued and chained with `;` argv
separators (`queue_cmd` … `queue_run`). Six separate clients measured ~114 ms
on a laptop against ~17 ms chained, and that is paid before the session's next
model request on every prompt, every turn end, and — since the no-change exit is
off while subagents are registered — every batch of every actor in a multi-agent
phase. Measured from a debug log before the change, the `PostToolBatch` hook
held the next request for 190–600 ms.

tmux abandons a chain at its first failing command, so **order is part of the
contract**: `refresh-client -S` fails with `no current client` on a session
nobody is attached to and must stay last, and a note of a bare `;` would fail
with `empty value` were it not escaped (below).

## The publish race

**The note is consulted only while no subagent is registered, and the hook
re-derives after publishing.** Both halves come from the same measurement.

The hook races with itself, because subagents launched in one message fire
`SubagentStart` simultaneously, and a copy whose scan missed a record another had
not written yet published a view short of an actor — 5 bursts in 15 at 16
concurrent starts.

It *stuck* rather than healing because the note was written before the options,
so the copy that set the options last could be the one whose note landed first,
leaving the file claiming the complete view while the pane held the short one and
every later event skipping as a no-op. And the record a copy misses can be the
blocked one, which puts the original bug back: the tab says `busy` while a dialog
waits.

(An earlier measurement of *how often* the glyph came out wrong was inflated by a
fixture that raced a `subagent-start` and a permission prompt for the **same**
actor — two writes to one record, so it ended `busy` on its own about one round
in ten, with no publish race involved. A subagent cannot be blocked before it has
started; the corrected fixture registers the blocked actor first, and reproduces
the short listing but not, reliably, the wrong glyph.)

Re-deriving after the write converges without a lock — every copy writes its own
record *before* deriving, so whichever copy sets the options last sees every
record written before its scan, and any record written after belongs to a copy
that has yet to publish — and re-deriving is free, being globs and `read`.

The note is now written after the options and is trusted only in the
single-writer case; a pane whose options are cleared from outside therefore stays
cleared until something changes, which is the accepted price of the fork-free hot
path and is pinned as such.

## Notes are stripped of control characters

Not merely collapsed to one line: RS and US separate the records, so a message
carrying one splits its own record and the agent list renders a phantom row whose
state is the tail of the note. The text is not always Claude's own — an
`elicitation_dialog` message comes from whichever MCP server raised it.

## A trailing `;` is escaped on the way into tmux

tmux reads an argument that *ends* in `;` as a command separator, even when the
command arrives through argv, so a prompt for `cd /x;` used to publish `cd /x`
and a trailing `\;` lost its backslash. `queue_set` inserts a `\` before a
trailing `;`, tmux's own escape for a literal one; a `;` anywhere else is passed
as is, because tmux unescapes only at the end of an argument.

## `asking` cannot come from `Notification`

Verified against 2.1.247 by logging raw hook stdin: an AskUserQuestion dialog and
a `Bash(rm …)` permission prompt send byte-identical payloads —
`{"notification_type":"permission_prompt","message":"Claude needs your
permission"}` — with no tool name anywhere. (The binary *does* contain a
`Claude needs your permission to use ${tool}` string; that is the
push-notification path, not the hook path, so grepping for it misleads.)

`PreToolUse` is the only surface where the two differ, because its matcher **is**
the tool name; as a bonus it lands when the dialog opens rather than after the
notification's delay.

The same emptiness is why `PermissionRequest` had to be added later: that
payload says nothing about *who* is being asked either. See the section above.

That makes state precedence real logic rather than incidental, and
`agent-state.test.sh` pins it: the same dialog fires both hooks, so
`permission_prompt` must not demote `asking` to `waiting`, and `agent_needs_input`
(a background agent blocking on the human) must not demote either of them to
`needs_input` — that is the one direction that loses information.

`idle_prompt` is deliberately **not** in the allow-list: it fires 60s after a
turn ends, a state `Stop` has already published, so republishing would only
restamp `@claude_since` and reset the agent list's age column to `0s`. It earned its
keep only while `done` and `stalled` were separate glyphs.

## Eviction

No age cutoff anywhere, deliberately. State lives on the pane, so it cannot
outlive the tab holding it, and closing the tab is the eviction.

The residue is a session killed without its `SessionEnd` hook running whose pane
stays open — it keeps its last state until the pane closes, or until
`SessionStart` clears it when Claude is next started there.
(`pane_current_command` reports the Claude version string for a live session, so
liveness *could* be checked, but that is an undocumented implementation detail
and is not relied on.)

## Testing (`agent-state.test.sh`)

Runs against a **real** throwaway tmux server (`-L`, `-f /dev/null`), not a
stubbed `tmux` on `$PATH` — the contract is the pane options other things read,
so a stub would keep passing if tmux changed what `set-option -p` means.

Run it after editing the hook. Requires `tmux` and `jq`, and **fails rather than
skips** without them.

**The cases that earn their keep:**

- **`notify`** — the `notification_type` allow-list is a hard-coded list against
  an upstream vocabulary, and a rename there fails silently in both directions (a
  dropped type makes a blocked session invisible; a wrongly added one makes a
  glyph stick forever).
- **Precedence** — one AskUserQuestion dialog fires `PreToolUse` *and* an
  indistinguishable `permission_prompt` Notification, and `idle_prompt` can land
  on top of either, so which state may overwrite which is real logic — and a
  mistake there shows up only as the wrong glyph on somebody's tab. It also pins
  each glyph's exact spacing, which `set-titles-string` concatenates blind.
- **Attribution of a prompt** — every fixture that raises a permission prompt
  goes through `prompt_for`, which sends a `PermissionRequest` and then an
  *anonymous* `Notification`, because that is what Claude Code sends. Earlier
  versions of these cases put an `agent_id` in the notification and asserted a
  labelled note, pinning a payload shape that has never existed — which is how
  the bug survived a suite this size. The regression case is the one that
  matters: a subagent's prompt, a main thread parked on a background agent, and
  the assertion that main reporting `busy` does **not** clear someone else's
  dialog while the subagent's own batch does.
- **Multi-actor** — the regression suite for the bug that produced the per-actor
  records: a subagent's `busy` must not mask another actor's `waiting`,
  `SubagentStop` must be the only thing that removes an actor, `Stop` must keep a
  backgrounded one, attribution must come from the top-level key and not from
  tool output that merely contains the text, and `@claude_agents` must survive a
  `list-panes -F` round trip — that last one is the contract with
  `bin/tmux-agents`, including over ssh, and is the reason the separators are
  control characters.
- **Concurrency** — the ones that found a real bug rather than pinning a
  decision, and they come in two halves on purpose. The burst of simultaneous
  `subagent-start`s is a smoke test only, since it produced a short listing in 5
  rounds of 20 at 16 concurrent starts and 2 of 20 at 12, varying with machine
  load — a probabilistic red is not a guard. The deterministic sibling clears the
  pane options behind the hook's back, which reaches the same end state as the
  interleaving, and asserts a registered blocked actor reappears.
- **The session binding** — the case that matters is not that `start` publishes
  the id, it is that a `subagent-stop` which empties the pane does **not** take
  the id with it. `clear_opts` unsets four options and must keep ignoring the
  fifth; getting that wrong leaves the join key missing exactly while a session
  is running, and nothing else in this suite would notice.
- **`correct`** — the case worth having is the multi-actor one: a prompt raised
  inside a subagent, approved, and the pane going ▶ again. Correcting only
  `main` passes every other assertion in that section while leaving the tab red
  for the whole run, which is the precise shape of the bug this mode exists to
  remove. Beside it, the vocabulary guard (an unknown state must leave the pane
  alone rather than publish a glyph-less one) and the two asymmetries: the
  pending note goes with the block, and `asking` survives a correction towards
  blocked. Its counterpart is `stalled` over a subagent left `busy` by an
  interrupt: the pane must reach 🟢, and stay there on the next `busy`/`done`,
  which is what proves the record left the store and not just the aggregate.
- **Cost** — these cases assert cost rather than output: no JSON parsing on the
  busy path while the pane has one actor, one jq pass once a subagent is
  registered, no tmux round trip when nothing a consumer can see has changed,
  and exactly one when something has — with and without a note, and on a batch
  while a subagent is registered, where the count is also the only thing that
  notices a broken stop condition in the re-derive loop.
  Those are documented invariants that no functional test notices: break them and
  everything still passes, the hook merely taxes the inner agent loop. They wrap
  the real `jq` and `tmux` rather than faking them, since what is counted is how
  often each is reached.

Sections double as the reset point and a failure names the section it came from,
because `assert_opt` can only describe a value and this file is one long script
rather than a set of named cases.

The test points `XDG_STATE_HOME` at a temp dir: without that it writes into — and
`clear` deletes — the records of the sessions the developer has open.
