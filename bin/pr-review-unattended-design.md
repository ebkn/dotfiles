# Unattended handling of conflicts and failing checks: design

Status: **proposal, nothing built.** Settles how the PR pipeline should act on a
conflict or a red check when no session is live on that branch — and first,
whether it should act at all. Feedback wanted on the decisions in
[Decisions for the user](#decisions-for-the-user); the rest follows from them.

If built, it touches `bin/pr-review-dispatch`,
`launchd/com.ebkn.pr-review-dispatch.plist` and their docs, and overturns a line
of `bin/pr-state-watch.md` (see
[What this overturns](#what-this-overturns)).

## Problem

The pipeline delivers to a **live** session and to nothing else. When a branch's
session is not live — the tab was closed, the machine restarted — the job waits
for the human, who types the instruction into a resumed session.

### How often that happens

Counted over the conflict and CI jobs in the queue on one machine, which go back
about four months. A job file keeps only its latest state, so each PR counts
once per kind; `sessionId` is null exactly when no session was live as the job
was last queued.

| outcome | jobs | share |
| --- | --- | --- |
| delivered, a session was live when it was queued | 87 | 69% |
| delivered later, no session was live when it was queued | 11 | 9% |
| resolved before any delivery (somebody fixed it by hand, or it went away) | 14 | 11% |
| merged before any delivery | 7 | 6% |
| still pending | 8 | 6% |
| **total** | **127** | |

So a session was there for about seven in ten. The cases this proposal could act
on are the 11, the 14 and part of the 8: **at most 33 jobs in four months, about
two a week.** Of the 8 pending, 5 have a worktree that still exists, and the
newest of those was queued nine days ago; under the 24-hour bound below, the
design would start nothing today.

The other 97 pending jobs in the queue are review feedback, 89 of them for a
worktree that is gone. They are outside this proposal.

### What it costs when it does

Two weeks of transcripts (79 sessions) held nine hand-typed PR-maintenance turns
in five sessions. Five were "merge latest main", which is not a conflict and
which no detector reports; three were "fix conflict"; one was a lint failure. In
one of the three, a conflict job for that PR, queued with no session live,
reached the session 19 minutes after the human typed the same thing. When it was
queued is not recorded, so whether it sat waiting for a session or was only
detected late cannot be told apart (see Open questions).

All of this predates the state watcher's interval going from 300s to 60s, on the
day this was written. There is no measurement after it. That change shortens the
wait for a live session; it does nothing for a dead one.

The cost per case is therefore one line typed by a human who has come back, and
the time the PR sat broken until they did. The second is not measured: the queue
does not record when a job was first queued.

### Why the existing switch does not cover it

`PR_REVIEW_DISPATCH_RESUME=1`:

1. **It resumes almost nothing.** It needs `sessionId` on the job, and both
   detectors write that only when a session was live as they queued — in which
   case the socket delivers and the resume path is never reached. Every job
   pending today has a null `sessionId`. The switch acts only on a session that
   exits in the seconds between queueing and dispatch.
2. **It is all or nothing.** One variable turns on unattended answers to review
   feedback together with merges, and a review comment needs judgement where a
   merge does not.

## Whether to build it

**Recommended: not yet.** Two a week, each costing one typed line, does not pay
for a session that edits and pushes code with nobody watching, nor for the bounds
and the reporting that make such a session safe. The measurement that would
change this is the one missing above: how long a PR sits broken with no session.

The queue cannot give it today. `updatedAt` is the queue time only while a job
is pending: once the PR is mergeable or green again, every pass of
`pr-state-watch` rewrites it to the time of that pass. Two fields in
`pr-state-watch`, the only writer of conflict and CI jobs, are enough:

- `queuedAt`, written when the job is queued and kept through later rewrites;
- `resolvedAt`, written once, on the change into `resolved`.

**Both are in place as of 2026-12-30** (`pr-state-watch.md`, "`queuedAt` and
`resolvedAt`"), with a third, `brokenSince`: a re-queue starts a new `queuedAt`,
so the first sighting is kept separately, or a PR whose session keeps pushing
fixes would measure as broken for less long than one with no session. Look again
after two weeks of jobs.

With `deliveredAt`, which exists, they give queue-to-delivery and
queue-to-resolution for every job, split by whether a session was live
(`sessionId`). Two weeks of that is the number, at no risk. It does not show
what the 60-second interval changed: that change shortens the time from the base
branch moving to the job being queued, and nothing here records when the base
moved.

The rest of this document is the design to build **if** that number, or a
different weighing of the human's time, says to.

## Goal and non-goals

Goal: a conflict or a red check on a branch with no live session is dealt with
without the human, within minutes, at a bounded cost.

Not goals:

- Answering **review feedback** unattended. It stays held for a human.
- Acting on a **merged** job with no live session: its prompt asks the session
  what it left undone, which only the session that did the work can answer.
- Running anything in the cloud, or more than one writer per worktree.

## What is known about `claude --bg`

From the official docs (agent view, sessions, cross-session messaging), read on
2026-12-30. Items marked *unverified* are not stated there and decide parts of
the design; see [Spike](#spike-before-building).

- A `--bg` session starts as a new session in that directory would, so the user
  settings' `permissions.defaultMode` (`auto` here) applies.
- A permission prompt nobody answers **waits**. The session shows as blocked; it
  neither denies nor times out.
- After its turn the session is idle. A supervisor may stop the process once it
  has been idle and unattached for an hour; the conversation stays on disk.
- `claude --resume <id>` in a terminal attaches to a still-running background
  session of that id (2.1.285 and later), so the human's way back in is the
  command they already use.
- Background sessions use the same subscription quota as interactive ones.
- `--bg` in an untrusted directory fails without a terminal. A worktree a
  session has already worked in is trusted.
- `--resume <full id> --bg` continues under the same id, **or starts a copy
  under a new id and prints a note**. When it copies is *unverified*: the docs
  do not list the conditions, nor say whether a session open in a terminal
  counts as running.
- `--continue --bg` always starts a copy.
- A background session's registry entry has `kind: "bg"` and carries
  `messagingSocketPath` (measured on 2.1.352 with `claude --bg` started over
  ssh, while [agent-run](agent-run.md) still used it). The dispatcher counts
  only `kind == "interactive"` as live, so it does not deliver to one today.
- Whether a long, cold conversation shows its "Resume this conversation?"
  dialog under `--bg` is *unverified*.

## Two shapes

### A. Resume the session that wrote the branch

`claude --bg --resume <id> "<prompt>"` from the worktree, as the existing fallback
does, with the id found for a dead session.

It needs a source for that id, and there is none today: the registry
(`~/.claude/sessions/`) holds live sessions only, and the location record
(`claude-session-cwd/<id>.json`) is removed by the `SessionEnd` hook. The record
would have to be kept at `SessionEnd` with an `endedAt`, and the dispatcher would
glob it for the newest ended session in the worktree — a second reader with a
different lookup from the one `session-cwd.md` describes.

- For: the session knows why the branch is the way it is, and what it did is in
  the conversation the human returns to.
- Against: **cost.** A resumed conversation is re-read whole with a cold cache.
  The sessions in question are long (median 108 assistant turns, p90 930 over two
  weeks), so a merge that needs a few tool calls first pays for the entire
  history. Against: the copy condition is unverified, and a copy is a second
  writer in the worktree. Against: the "Resume this conversation?" dialog may
  block exactly the long conversations this is for.

### B. Start a fresh session in the worktree

`claude --bg "<prompt>"` from the worktree. No id, no lookup, no record change.

- For: cost is the task's own, not the history's. No dependence on the copy
  rule or on any undocumented field. The prompt already carries what the job
  needs: both the conflict and the CI prompt are instructions, not relays, and
  name the base branch, the head and the failing checks.
- Against: the session does not know the branch's intent. For a conflict it has
  the diff, the PR title and body and the commit messages, which is usually
  enough and sometimes not. Against: its work is not in the original
  conversation; the human finds it as commits and as a line in the log.

**Recommended: B**, with a prompt that tells the session to stop and report
instead of guessing when a conflict needs a decision about behaviour. A's one
advantage is context, and it is bought at a cost that grows with exactly the
sessions that matter.

## Design (shape B)

### Trigger

In the dispatcher's "no live session" branch, where the worktree exists:

1. the job's `kind` is in the opt-in list (below), and
2. the job is **fresh**: queued at most `MAX_AGE` ago (`updatedAt`), and
3. the PR is under its **attempt cap**, and
4. `git status --short` in the worktree is empty.

Otherwise it holds, as today, and says which condition failed.

Condition 4 is already the first line of both prompts. Checking it before
starting spends nothing on a session whose first act would be to stop.

### Opt-in

`PR_REVIEW_DISPATCH_UNATTENDED`, a comma-separated list of kinds, set in the
dispatcher's plist. Empty or unset means off, which stays the default. Only
`conflict` and `ci` are accepted; any other value is an error at start, so a typo
cannot widen it to review feedback.

`PR_REVIEW_DISPATCH_RESUME` is left as it is. It is a different mechanism (resume
by id) with a different reach (all kinds), and removing it is a separate change.

### Bounds

| bound | value | why |
| --- | --- | --- |
| `MAX_AGE` | 24 h | The pending conflict and CI jobs today date from September to December. Without this, enabling the list would start a session for each abandoned branch. |
| attempt cap | 3 starts per PR per 24 h, both kinds together | A fix that does not fix re-queues on the new head, by design ("told again when a push does not fix it"). Unattended, that is a loop that spends quota until something else stops it. |
| concurrency | 1 unattended session at work per worktree | A second job for the same worktree (CI after conflict) waits while the first session is **working or blocked**. |

"At work" is: a session the dispatcher started that `claude agents --json` shows
as `working` or `blocked`, **or one it started so recently that it is not listed
yet**. Without the second half, one pass can start two: a PR can have a conflict
job and an older CI job pending at once, the loop reaches the second before the
first session is listed, and the tree is still clean. So a start recorded in the
PR's `.attempts` file counts as at work from the moment it is written until the
session is first seen idle or ended. The state names here are taken from the
docs' description, not from output; spike item 7 captures the real thing.

It is not "the process exists". After its turn a background session stays idle until the supervisor
stops it, which may be an hour later; holding the next job for that hour would
miss the goal by the length of the hold. An idle one is finished as far as this
bound goes, and the next job starts its own fresh session.

An attempt is a **start**, whatever came of it. Starts are counted in one file
per PR (`<repo>__<pr>.attempts`, one timestamp a line), not per job: a PR has a
conflict job and a CI job in separate files, and a count beside each would allow
six. It is not kept in a job file for the reason `.gone` is not: the watchers
append to those under their own locks.

### After it starts

The job is marked delivered with `deliveredVia: "unattended"` and the background
session's short id, so the log and `pr-review-watch --print` say what happened
and `claude attach <id>` reaches it.

**Started is not done, and the difference has to be reported.** A permission
prompt nobody answers waits for good, and both prompts end in an outward-facing
act: the conflict prompt in a push, the preamble below in a PR comment. Whether
`auto`, started from launchd, lets those through without asking is unverified
(spike item 6). A session stuck there has a job already marked delivered, so
nothing retries it, and the concurrency bound then holds that worktree's next
job for as long as it lives.

So a pass also looks at each unattended session it started, through `claude
agents --json`, and says once when one is `blocked`, and once when one has ended
with the PR's head unchanged. What it does beyond saying so is not decided here
(see Open questions).

**A session the dispatcher started is never a delivery target.** Each job gets
its own fresh session, so nothing is gained by posting a later job to an earlier
one, and something is lost: `live_sessions_json` does not know who started a
session. A background session registers as `bg` with a socket, so the kind
filter already keeps it out. The risk becomes real the day that filter is
widened: every pending job for that worktree would then go to it — review
feedback and merged jobs included, which are the first two non-goals. So the
dispatcher records the session id of each session it starts and leaves those out
of its live list; the detectors, which also look for a live session, do the
same. Both depend on getting that id from `claude --bg`, which prints a short id
(spike item 2).

### What this overturns

`pr-state-watch.md` ("What it does NOT do") records a decision: "The session does
the merge, in a turn a human can see", taken because a launchd agent fires
unannounced, at a moment the human did not choose. An unattended session is as
unannounced as the `git merge` that section turned down, and nobody watches its
turn. Building this reverses that decision for the kinds opted in, and that
section has to say so.

What is kept from it is the dirty-tree check. What is **not** covered is a human
opening an interactive session in the worktree while the unattended one is
working: the concurrency bound counts unattended sessions only, so that is two
writers, which the non-goals rule out and nothing here prevents. The dispatcher
can see it happen — a live interactive session in a worktree with an unattended
one — and report it; whether it should stop the unattended session then is an
open question.

### The prompt

The existing conflict and CI prompts, plus a preamble for the unattended case:

- there is no earlier conversation; read the PR's title and body and the
  branch's commits before changing anything;
- if resolving the conflict or the failure needs a decision about what the code
  should do, stop: put the worktree back as it was found (`git merge --abort`
  for a merge under way; discard its own uncommitted edits otherwise), then
  leave a comment on the PR saying what the decision is;
- do the task and nothing else: no reviews, no summary, no PR rewrite.

Putting the worktree back differs on purpose from the existing conflict prompt,
which says to leave the conflict unresolved and ask: that assumes somebody is
there to answer. Unattended, a half-done merge is what the next human session
finds, and condition 4 then holds every later job as a dirty tree with nothing
but the PR comment to say why. The tree was clean at the start (condition 4), so
everything uncommitted is the session's own.

The last line matters here more than elsewhere: the global instructions start
three reviews and a closing summary after any change, which is the wrong size for
a merge commit.

## Spike before building

Each of these is a single manual run and decides a part of the design. None
needs code.

1. `claude --bg "<prompt>"` started **from launchd's environment**, in a trusted
   worktree: does it authenticate, and does it run in `auto`?
2. That session's entry in `~/.claude/sessions/`: its `kind`, whether it
   carries `messagingSocketPath`, and how its session id is had from what
   `claude --bg` prints. With a review job pending for the same worktree: does
   the dispatcher, as it is today, deliver it to that session?
3. Whether the user-settings hooks (`session-cwd`, `agent-state`) fire in it.
4. `claude --resume <id>` in a terminal afterwards: does it attach?
5. Only if shape A is chosen: `--resume <id> --bg` against a session open in a
   terminal, to see when it copies; and against a long, cold conversation, to see
   whether the resume dialog appears.
6. From a session started as in item 1: `git push` and `gh pr comment`. Do they
   go through under `auto`, or does the session block on a prompt?
7. `claude agents --json` for that session at each stage — just started, working,
   blocked on a prompt, idle, ended: the field names and the state values. The
   concurrency bound and the blocked/ended reporting are both read from it.

## Decisions for the user

1. **Build it now, or measure first.** Recommended: measure first — record
   `queuedAt`, look again in two weeks.
2. **Shape A or B.** Recommended: B.
3. **Kinds.** Recommended: `conflict` and `ci`. `ci` is the riskier of the two —
   a red check can be a real bug, and the prompt's "never make a check pass by
   weakening it" is the only guard.
4. **`MAX_AGE`.** Recommended: 24 h.
5. **Attempt cap.** Recommended: 3 starts per PR per 24 h.
6. **How a start is made visible.** Recommended for a first version: the log line
   and `claude agents`. A glyph in the agent sidebar or the tab name is a
   separate change.

## Open questions

- Why one conflict job reached its session 19 minutes after the human had typed
  the instruction is not known. If the session was live and in that worktree for
  those minutes, the job should have arrived within one dispatcher pass, and the
  cause is a lookup failure — a smaller fix than anything here. `queuedAt` would
  have answered it.
- Nobody has decided what the dispatcher does about an unattended session that
  is **blocked**, or that ended without pushing, beyond reporting it: stop it,
  retry within the cap, or leave it for the human.
- Nobody has decided what happens when a human opens a session in a worktree
  where an unattended one is working: report only, or stop the unattended one.
- Nobody has decided what an unattended session should do when it **finishes**:
  whether the background session is left for the supervisor to stop, or the
  dispatcher removes it. Left to the supervisor in this proposal.
- A conflict on a branch whose last human instruction was "do not touch this
  yet" has no representation anywhere in the pipeline. The freshness bound
  narrows it; nothing rules it out.
- What the cost of one unattended merge actually is has not been measured. The
  spike's first run gives a first figure.

## Rejected

- **Flip `PR_REVIEW_DISPATCH_RESUME=1`.** Acts on no job that is pending today
  (see Problem).
- **`claude --continue --bg`.** Always a copy, and finds only a conversation that
  was launched in that directory, not one that moved into the worktree.
- **Reading the transcript directory for the last session id.** A second
  undocumented layout; `session-cwd.md` already turned it down for the same
  reason.
- **Having the detector run `git merge` itself.** Turned down in
  `pr-state-watch.md`: it fires unannounced into a worktree that may be mid-edit.
  A session checks the worktree first and can stop.
