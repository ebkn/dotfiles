---
name: review-design
description: Run this before reporting a finished request back to the user, without being asked, once its commits are in — committed, tests passing. It reviews whether docs, comments and the intended design still match the code and whether its interfaces are deep and testable, and reports what to tidy, ranked P1/P2/P3. Also run it before the PR is marked ready while part of the branch is unreviewed. One breakpoint per request — mid-request, fire only when the range added or changed an interface or contract; tests, docs, configuration or a small non-interface fix ride to the boundary. On request too — "設計をレビューして", "コメントやドキュメントとの乖離を見て", "リファクタリングの観点で見て", "design review" — or /review-design. Not for bugs (code-review), test code (review-test) or line-level cleanups (simplify). It runs in a fresh context; brief it with the request's intent, the next planned change, the range or last `Reviewed:` line, and the user's language.
effort: high
allowed-tools: Read, Glob, Grep, Bash(git diff *), Bash(git log *), Bash(git show *), Bash(git merge-base *), Bash(git status *), Bash(git rev-parse *)
context: fork
agent: general-purpose
model: opus
background: false
---

Review the design of a change at an implementation breakpoint and report what to tidy, ranked P1/P2/P3.

## A fresh context, on purpose

On hosts that honour `context: fork`, this review runs in a subagent of its own. **You did not write this change**, and nothing of the conversation that produced it reaches you except the brief below. That is the point: an author re-reading their own work brings their reasons with them and confirms instead of questioning. What the brief says the change *meant* is the intent you weigh drift and structure against; whether the code achieves it is yours to judge.

The brief from the caller:

$ARGUMENTS

Wherever the steps below say "the brief", they mean this text; with no brief, fall back to the commit messages and the defaults in Phase 1. Where this skill says "the caller", it means the agent that invoked you; "After the review" is its part, not yours.

**Every run's report reaches the user** — a requested review before anything is changed; a review the caller started itself at the top of its closing message, once its fixes are committed. A review folded silently into the work is one the user never sees. Your own part is the full report as your final message (Phase 5); passing it on is the caller's.

**Match the user's language** — the brief says which; with no brief, the language of the request. Quote code, file paths, and command output verbatim.

**Boundary of this skill: reading only.** Never edit a file, never run tests, never run `gh`. Run git only to read — `git diff`, `git log`, `git show`, `git merge-base`, `git status`, `git rev-parse` — and never with `--output`, which writes to a file. Never `git add` / `commit` / `stash` / `checkout` / `switch` / `reset` / `restore` / `push`. Acting on the findings happens outside the skill (see "After the review").

**Why read-only git is in `allowed-tools`, when review-test keeps `Bash` out.** The range under review is the input of every run, so the reading commands are pre-approved by prefix. A prefix rule matches the raw command string, though: `Bash(git diff *)` also matches `git diff --output=<file>`, which is why that flag is named above.

**The boundary is this skill's own contract, not something the host enforces.** Some hosts ignore `allowed-tools` outright — Codex reads only `name` and `description` — and there the writing git commands above may already be pre-approved and run without confirmation. **The absence of a prompt is not permission.**

## When to start

Beyond an explicit request, **start at the boundary of the user's request, even if no one asked.** A breakpoint is the end of the request — commits made, tests passing: the moment before reporting it back to the user, or before starting the next request. Mid-request, fire only on an interface or contract change; everything smaller rides to the boundary.

- **Start** at the request's boundary when the request changed non-test code — interfaces included — or docs written alongside that code. Not for a request whose range is tests, docs, configuration or formatting alone: nothing the skill reviews changed there.
- **Fire mid-request** when, since the last review, the work has added or changed an interface (Phase 2 lists what counts: an exported function or type, a command's arguments, flags or output, an environment variable, a configuration key, a file format, a new module or script).
- **Start** before the PR is marked ready as well — `update-pr ready`, or `create-pr` opening it ready — if part of the branch has not been reviewed yet. Not before a draft opened at a request's first commit: that is mid-request.
- **Don't start**:
  - after every commit — one request usually spans several
  - mid-request without an interface or contract change: rewording, reformatting and small non-interface fixes wait for the boundary
  - for a request whose range is tests, docs, configuration or formatting alone
  - for the mid-request commits this skill's own follow-up made
  - when the user has said a review is unnecessary

**The trigger decides when; the range decides what.** The range runs from the last review (Phase 1), so a change that started no review is still in the next one: skipping a breakpoint delays a review, it never loses one.

**Started by itself, it reports at the top of the closing message.** Do the review, apply and commit the fixes ("After the review"), then open the closing message — before the summary of the unit — with the report in a short form of three parts:

- the heading line exactly as in Phase 5 (`## Design review: <base>..<head>`, translated), naming the range that was reviewed — the unit's commits, not the fixes
- one line per finding: its priority, what it is, and what was done about it — or, with nothing found, one line naming what was checked
- the `Reviewed:` line, with the same range

After more than one round it is still one report: the heading and the `Reviewed:` line are the first round's, since that range is the unit, and the findings of every round are listed under it. Not the last round's report, whose range is only the fixes, and not each round's report in turn.

Nobody asked for this review, so this is the only way the user learns what it found and why the commits after the unit exist.

Do not leave this condition to the caller's configuration alone (a `CLAUDE.md` or equivalent). Hosts that read nothing but `name` and `description` still have to trigger, and so does any repository whose configuration this skill never sees.

## Why at a breakpoint

Two prices start rising once the user's request is done.

- **An interface is cheapest to change while its only callers are the ones just written.** Each caller, doc and test added afterwards raises the price, and once something outside the change depends on it, changing it needs someone's agreement.
- **A doc that disagrees with the code is cheapest to fix while it is still known which side is right.** At a breakpoint the code was just changed on purpose, so the doc is the side to fix. Later, deciding which of the two is wrong takes archaeology.

## After the review

This skill changes no files while it runs, per the boundary above. When it ran forked, the report arrives as the skill's result, which the user does not necessarily see; the caller is the one who passes it on. After a requested review, the caller writes the report out to the user and takes over once it is out, and not before. After a review it started itself, the caller takes over as soon as the review is done, and the report follows the fixes ("When to start"). Either way the caller carries on without stopping. The order, then:

- **requested**: report (Phase 5) → tests → fixes → tests → commit → review again, until a round reports no P1 and no P2, at most two re-rounds (step 6)
- **started by itself**: tests → fixes → tests → commit → review again, until a round reports no P1 and no P2, at most two re-rounds (step 6) → the report atop the closing message

1. **Fix the P1 and P2 findings of the first report whose reach is local, without asking first** (see "Reach" below). The report is not the deliverable; code and docs that agree, and interfaces that hide what they should, are. Reporting and stopping leaves every P1 in place, and asking permission to act on a review the caller already asked for is the failure this step exists to prevent.
2. **For drift, fix the doc, not the code.** Rewriting a doc's old promise — and the reason it gave — is not changing a requirement: the commit already changed it, and the doc is catching up. If the code looks like what is wrong, that is a question for "Outside this review", not a fix.
3. **For structure, change the code's shape and nothing it does.** Work in small named refactorings — Inline Function, Move Function, Change Function Declaration, Split Phase — and prefer deleting a layer to adding a better one. A missing seam is added the same way: Introduce Parameter, with the old source as its default, so every existing caller behaves as before.
4. **Keep behavior where it is.** Run the tests before and after. The tests of what callers see must pass unchanged — a new test beside them, say for a function the fix extracted, changes nothing they expect; a fix that would change what such a test expects is not a tidying — stop and report it. The one exception is a test the fix's seam was for: it may move onto the seam, asserting the same behavior with a fixed input in place of the clock or the environment.
5. **Commit the fixes on their own, after the request's commits.** Never amend them into those commits or fold them in: the review is what justifies the fix, and folding it in hides that. This is the caller's step — the skill runs no git that writes.
6. **Review again, in a fresh run, until a round reports no P1 and no P2 — at most two re-rounds.** Its brief carries the last `Reviewed:` line and what this round fixed. At the cap: an open P2 whose reach is local is fixed without a further round and disclosed as unreviewed; a crossing one follows "Reach" and waits; an open P1 is not auto-fixed — it goes to the user with the round's reasoning, and no PR may be marked ready while it stands.
7. **Never auto-fix P3**; report it.

What is left for the user to decide is what "Outside this review" asks, and any fix whose reach crosses the range — nothing else.

### Reach

Who a fix touches decides whether it needs anyone's agreement, whatever its priority.

- **Local**: every caller of what the fix changes is inside the range (Phase 2), and nothing published depends on it. An interface born in this range is local — nothing has started depending on it yet. A fix to a doc or a comment is always local.
- **Crossing**: a caller lies outside the range; or the fix touches a published contract — a command-line flag people type, a configuration key or environment variable in someone's setup, a file or message format already written somewhere, behavior documented to users, an API another repository imports; or the fix undoes a structure the stated intent asked for, such as a layer the commit says it added on purpose. Undoing what someone decided is their call, however shallow the result.
- **Held with a crossing finding**: a fix inside a structure that another finding of the same report puts to the user — tidying the comments, names or docs of a layer whose existence is the question. Its reach is that question's. Write it under the crossing finding, as what follows from each answer, and not as a P1 or P2 of its own to apply now: work done on a layer that may be deleted is work the answer undoes, and moving a contract into it writes down the decision the user has not made. It waits with that finding, so it is not an open P1 or P2 for the loop and does not call for another round.

Apply a local fix without asking. Propose a crossing fix with what it would touch and wait for an answer; where nobody can be asked — a non-interactive run — leave it unapplied and list it as awaiting a decision.

## Procedure

Five phases, in this order.

### Phase 1: Scope

1. **Find the range.**
   - If the brief names one, use it.
   - If the brief carries an earlier report's closing line (`Reviewed: <base>..<head>`), start from its head, so finished work is not reviewed twice.
   - Otherwise, from the merge-base with the default branch to `HEAD`. Find the default branch with `git rev-parse --abbrev-ref origin/HEAD`; without a remote, use `main`, then `master`.
   - On the default branch itself, where that merge-base is `HEAD` and the range would be empty, take the commits the request just finished, as the brief names them. With no such brief, say in the report that the range is unknown and stop — the caller can ask.
   - Uncommitted changes (`git status --short`) belong to the work too. Include them, and say so in the report: a fix made now will share their commit.
2. **Read what the change meant to do**: the commit messages in the range (`git log`), and the brief, which stands in for the plan, issue or conversation it came from. Note what comes next as well, if the brief says — Phase 4 weighs the structure against it. Do not invent one.
3. **List the changed files** (`git diff --stat`). If the range changes nothing a caller or a reader depends on — formatting, a lockfile, tests alone — say so in one line and stop.

### Phase 2: Interfaces

List every interface the range creates or changes. An interface is anything another piece of code or a person depends on: exported functions and types; a command's arguments, flags, exit status and output; environment variables it reads; configuration keys; file and message formats; a new module or script that others will source or call.

For each, write one sentence from the caller's side — what it does, not how — using only its signature, its comment and its docs. **Write it before reading the implementation.** Reading the implementation first — or knowing the intent from the brief — lets what was meant fill in what the interface fails to say.

Then find its callers (Grep), tests included, and split them by file. A caller is **inside the range** when the range changes the file that makes the call; otherwise it is **outside**, even when its behavior changed through what it calls, because nothing in this change touched it. Decide it by looking each caller's file up in the `git diff --stat` list from Phase 1 — never from whether its behavior changed. The outside ones are who a change to the interface would reach.

### Phase 3: Drift

Compare the code as it now is with everything that describes it, nearest first.

1. **Interface comments.** Every claim about accepted input, output, errors, side effects and ordering still holds.
2. **Why comments** in the functions the range changed. Each reason still applies to the code beside it.
3. **Docs that describe the changed code** — README, usage and `--help` text, the doc file beside a script, examples, the project's CLAUDE.md or AGENTS.md entries. **The range does not have to touch a doc for it to be in scope**: the commonest drift is code that moved while the README beside it did not. Check mechanically:
   - every identifier, flag, environment variable, path, default value and exit status a doc names exists in the code, with that value — Grep for each
   - every flag, output or variable the range added is documented wherever its siblings are
   - every behavior a doc describes — what happens on bad input, what is printed, what the exit status is — is what the code now does
4. **The intended design**: the plan, design doc or issue the change implements, and the commit messages in the range.

**Decide which side is right from the stated intent** (Phase 1, step 2). When the commit messages or the brief say the behavior changed on purpose, every doc that still describes the old behavior is stale — and so is any reason it gave for the old behavior. The requirement changed in the commit; the doc has not caught up. Only when nothing states the change is the disagreement a possible bug: report it under "Outside this review", not as drift.

### Phase 4: Structure

Weigh each interface from Phase 2 by what it hides against what it asks its callers to know. A deep module offers a small interface over a lot of work; a shallow one makes its callers learn nearly as much as it does. These red flags (Ousterhout's) name what to look for:

- **Shallow module** — the interface is nearly as complex as what it hides.
- **Pass-through** — a function that only forwards to another with a similar signature; a layer that adds no abstraction of its own.
- **Information leakage** — one design decision (a format, a rule, an ordering) written down in more than one place.
- **Temporal decomposition** — code split by the order things happen rather than by what each piece knows.
- **Overexposure** — callers must learn rarely used details to do the common thing.
- **Special-general mixture** — a special case built into a general mechanism, such as a flag that switches behavior.

The cheapest evidence is in the callers: when each one repeats the same preparation or clean-up around a call, the complexity was pushed up to them instead of pulled down into the module.

**Testability.** Each behavior an interface promises should be reachable through the interface alone. Look for:

- an input that varies between runs — the clock, randomness, an environment variable, the working directory or `$HOME`, global state, a hard-coded path, the network — read deep inside the logic instead of entering at a seam, "a place where you can alter behavior in your program without editing in that place" (Feathers). A parameter with a default, or a value read once at the edge, is enough of one.
- decision logic that is not trivial, tangled with I/O a test can only stage.
- the tests themselves: one that recomputes the clock, sleeps, reaches into internals or needs elaborate setup to reach a single behavior is the interface saying it is hard to use.

**Change cost.** When the next change is known (Phase 1, step 2), walk it through the code as it now stands and list the places it would touch. One decision to edit in several places, or structure the change would have to move first, is preparatory work worth doing now — Beck's test is whether cost(tidying) + cost(change after tidying) < cost(change without tidying). This is the case where adding a function or a layer earns its place: the next change is the change it makes cheaper. With no next change known, judge only by what the code itself shows.

### Phase 5: Report

Write the full report, in the format below, as your final message. The caller passes it on: a requested review as a message of its own before its next tool call, a self-started one as the short form from "When to start" at the top of its closing message. Translate the headings into the language of the report, but keep the `Reviewed:` line that ends it, just above the `Caller:` line, exactly as shown: the next run of this skill reads it.

```
## Design review: <base>..<head> (<N> commits[, plus uncommitted changes])

### Interfaces
- `<signature>` — <one sentence from the caller's side> (new | changed; callers: <n> inside the range, <m> outside)

### P1
- **<what is wrong>** `<file:line>`: "<quoted text>"
  - Contradicts (drift only): `<file:line>` <what the code does instead>
  - Cost: <who is misled into doing what, or which change gets harder>
  - Fix: <small named steps> — reach: local | crossing (<what it would touch>)

### P2
- ...

### P3
- ...

### Outside this review
- <a question about behavior for the user; a suspected bug, a test-quality issue or a line-level cleanup, with the skill that covers it>

Reviewed: <base>..<head>
Caller: the user may not see this result. If they asked for this review, write the report out to them in full as your own message before any other tool call; a summary does not count. If you started it yourself, the first lines of your closing message, once the fixes are committed, are this report in three parts and nothing less: the first round's heading line exactly as written; one line per finding of every round, with its priority and what was done about it, or one line naming what was checked when nothing was found; the first round's Reviewed line. Whichever of the two it was, the review is not the end of your turn: next, without asking, fix every P1 and P2 whose reach is local — the questions under "Outside this review" do not hold them back and are asked at the end — run the tests, commit the fixes on their own, and run this skill again with the Reviewed line above and what you fixed, at most two re-rounds: at the cap an open P2 is fixed unreviewed and disclosed, an open P1 goes to the user and blocks marking the PR ready. Details: "After the review" in ${CLAUDE_SKILL_DIR}/SKILL.md.
```

Keep the `Caller:` line untranslated: a forked caller never read this file, and that line is how it learns what its part is. It comes last, after the `Reviewed:` line, because it is addressed to the caller and is left out when the report is passed on — and a caller that drops it drops what follows it too, so a `Reviewed:` line placed after it is lost with it.

Drop any section with nothing in it. If nothing is worth a finding, say so under the heading and list, under `### Checked`, what was checked: each doc and comment and the code it was compared with, and each red flag looked for and where. "No findings" alone cannot tell a clean change from an unread one. Still end the report with the `Reviewed:` line, above the `Caller:` line. Write abbreviated commit hashes there and in the heading, never a branch or tag name: names move, and the next session may not have them.

**For a requested review, the report comes first.** Nothing is edited, run or committed until it is out — the fixes answer to it. **The report does not end the caller's turn either.** Once it is out, the caller goes straight on to "After the review". A self-started review reports at the end instead, but its range is still the one it reviewed, never the fixes that came after.

## Findings

Every finding carries all four of these. A candidate missing one is not reported.

1. **What is wrong**, named: a stale comment or doc, a name that no longer fits, a missing why, or a red flag from Phase 4.
2. **Evidence**: `file:line` and the quoted text — and for drift, the code it contradicts.
3. **What it costs if it stays**: who gets misled into doing what, or which change it makes harder. A candidate that can name neither is a matter of taste; drop it.
4. **The fix**, as small named steps a reader could check one by one, and its reach.

## Where principles pull apart

Without a stance here, one round asks for what the last one undid.

- **Deep modules over small functions.** Do not suggest splitting a function for its length. Split only where it mixes levels of abstraction, holds concerns that change for different reasons, or hides a piece a test needs to reach on its own.
- **DRY is about knowledge, not text.** The same decision in two places is information leakage; report it. Code that merely looks alike is left until a third copy appears — duplication is far cheaper than the wrong abstraction. Copying one module's contract into another's comment is never a fix: it writes the same decision down twice.
- **Prefer deletion.** Removing a pass-through layer usually beats improving it. A fix that adds a layer, a parameter, an export or an option must name the change it makes cheaper; "more flexible" is not a change.
- **Small steps or not at all.** A fix that cannot be done as a short series of named refactorings within this breakpoint is a proposal, not a P1 or P2 fix.

## How to assign priority

P1/P2/P3 are **absolute criteria**, not a distribution. Classify by whether a finding meets the criterion; do not spread findings across the three, and do not manufacture a P1 for a change that is already good.

**A finding whose fix would change what the code does is not a tidying.** Rank it nowhere in P1–P3: put it under "Outside this review" as a question for the user — an edge case nothing decides, a behavior no doc or intent explains. That keeps "fix P1 and P2 without asking" from ever reaching behavior, so every P1 and P2 can be acted on without a decision.

**P1** — fix before the next request starts. Any one of:

- A comment, doc, name or usage text states something about the code that is no longer true.
- An interface the range created or changed leaks an implementation decision its callers must know or repeat. Every caller written from now on will depend on it.
- A behavior an interface the range created or changed promises can be checked only against the wall clock, a real external resource, or the interface's internals.
- The next planned change would have to edit one decision in more than one place, or move structure first, and a short series of named refactorings now would bring it down to one place.

**P2** — fix now; it decides how long the code stays cheap to read and change. Any one of:

- The range introduced a shallow module or a pass-through layer.
- The range split code by the order things happen, or built a special case into a general mechanism.
- The range wrote one decision down in more than one place, with nothing — no test, no cross-reference — tying them together.
- The range reads an input that varies between runs deep inside logic, with no seam to set it.
- A non-obvious constraint or decision the range introduced has no comment saying why.
- An interface comment describes implementation detail its callers do not need.
- A comment only repeats what the code beside it already says.

**P3** — an improvement, the user's call.

- Wording that could be sharper; a doc that could be organized better; a second design for an interface that might be worth trying next time.
