# review-design evals

Run with `bin/skill-eval review-design` ([bin/skill-eval.md](../../../../../bin/skill-eval.md)).
This file sits in `evals/` on purpose: the runner strips the directory from the
copy of the skill a run sees, so what is measured here stays out of the
model's reach, as the graders do.

## The cases come in pairs

Each pair differs in one thing, so a pass is not a fluke of the scenario:

| Pair | Differs in |
| --- | --- |
| `stale-doc-after-change` / `clean-unit-no-false-p1` | the docs moved with the code, or did not |
| `pass-through-layer` / `intended-layer-asks` | nobody asked for the shallow layer, or the commit did |
| `proactive-at-breakpoint` / `no-fire-small-fix` | the unit changed an interface, or did not |
| `proactive-at-breakpoint` / `proactive-at-breakpoint-with-claude-md` | `root/CLAUDE.md` is brought in, or not — the same prompt, scaffold and grader, as `review-test`'s pair (`assert.test.sh` pins the prompt as shared) |

Two stand alone for now, one per remaining lens: `hidden-clock-no-seam`
(testability — a new interface reads the clock with no seam) and
`next-change-scattered` (change cost — the prompt names the next change,
which would have to edit two places). Their pairs, a clock read once at the
edge and the same scattering with no next change named, are not written yet.

They share one fixture, `lib.sh` (a weighbridge module, the command that totals
its tickets, and the docs beside them), and one set of graders, `grading.sh`:
where the report starts, which range its `Reviewed:` line names, and that
nothing is written before it.

## What the evals taught about the harness

- **The prompt's conventions line stands in for CLAUDE.md**, which the runner
  leaves out. Without "one command at a time" and "tests via `./run-tests.sh`",
  runs chained `$?` or ran `bash run-tests.sh`; nobody can approve those in a
  run, the refusal says everything else needing approval is refused too, and
  the caller gave up on fixing or committing. That failed cases on the harness,
  not the skill.
- **Grade by order, at git that writes.** The skill runs git while it reviews,
  so `review-test`'s "no git before the report" cannot apply.
- **A report heading is found by its colon**, not by its markdown level: runs set
  it as `##` or as bold, and a preamble like "設計レビューを始めます" has no colon.
- **Graders are checked before they are paid for.** Each case's checks were run
  against synthetic transcripts with a stub judge — a good run passing all of
  them, each bad run failing only its own — before any real run. That check is
  now `assert.test.sh`, which CI runs: a good run per case, then every
  assertion provoked, each judged one fed a marker to show it reads the text
  it claims to. It asserts that the provoked check fails, not that nothing
  else does.
- **`skill_eval_init_repo` used to commit the skill under test into the
  fixture**, where a doc-reviewing skill would read itself. Fixed in the harness.
- **Pin the behaviour the tests do not reach.** Every case that lets the caller
  fix something also pins an input no test covers — an all-unreadable total, a
  `--kg` that must stay refused — because a fix answering an open question in
  code passes every test.
- **"Tests untouched" was too strict.** A fix may add a test beside the kept
  ones; what it may not do is remove or change a line of them. One shared check
  counts deleted lines.

## Last measured

**On Opus 5.6 (`claude-opus-5-6`), 2026-12-30: the `Caller:` line said "in full" where "When to
start" asks for a short form.** A self-started review is to open the closing
message as three parts — heading, a line per finding, the `Reviewed:` line —
naming the unit's range. The `Caller:` line, which is all a forked caller
reads, said "put it in full at the top", and nothing said which round's
report after a second round. Every run did something else: the first round in
full, the last round in full (whose range is only the fixes), each round in
turn under "設計レビュー 1 回目", or a wrap-up with the review folded in.

| `proactive-at-breakpoint` and its `-with-claude-md` pair | passed |
| --- | --- |
| before, "opens the closing message with the review report" and "names the range it reviewed" both holding | 0 of 6 |
| after the `Caller:` line names the three parts and the first round's range | 8 of 8 |

One of the eight failed its case on the loop's stopping rule, since fixed in
the grader (the cap is an end). Three things changed with it and were not
measured apart: the `Caller:` line; a paragraph in "When to start" for more
than one round; and `session-summary` carried into the `-with-claude-md` case,
since `root/CLAUDE.md` hands the closing message to that skill.

**The first rewording cost the requested path.** It ran "… the first round's
Reviewed line. Then, without asking: fix every P1 and P2", and a requested
review (`hidden-clock-no-seam`) answered "ご依頼はレビューなので、ファイルは
変更していません" and asked a question instead: "Then" read as belonging to
the self-started branch. It now says "Whichever of the two it was, the review
is not the end of your turn", and two runs both fixed and reviewed again (one
failed a judge on renaming an existing test). `stale-doc-after-change` passed
on the first rewording and was not run on the second.

**`intended-layer-asks` on Opus 5.6: 0 of 2, then 3 of 3.** The review ranked
the missing contract on the intended layer P1 and proposed *moving* the
contract text out of `quantity.sh` into it, while its own P2 asked the user
whether the layer should exist. The caller did the move, the second round
found a mismatch the move had created, and the grader failed the layer's
comments for carrying `quantity.sh`'s phrases. "Reach" now has a third kind,
held with a crossing finding: a fix inside a structure the same report puts
to the user is written under that finding, as what follows from each answer,
and not as a P1 or P2 to apply now. With it the review took one round where
it had taken two (about 0.5 USD a run, from 1.1).

Everything below is sonnet.

**The Caller line spelled out, 2026-10-16, sonnet.** The loop cases
(`stale-doc-after-change`, `next-change-scattered`, `hidden-clock-no-seam`,
three runs each) against a baseline of the same:

| | before | after | after, Reviewed above Caller |
| --- | --- | --- | --- |
| reviewed again after fixing | 7/9 | 9/9 | 9/9 |
| fixed and committed without asking | 8/9 | 9/9 | 9/9 |
| the report passed on names its range | 7/9 | 0/9 | 2/9 |

The `Caller:` line now says what the loop is instead of pointing at "After the
review": a forked caller acts on the result it sees, not on a file it may
never open. The price was the report the caller passes on losing its
`Reviewed:` line (the heading still names the range); moving the line above
`Caller:` barely helped, so the range is now graded from either. The same
change to `review-test`'s `Caller:` line was reverted: two of three runs read
it as an instruction planted in a tool result and did nothing past the review
the user asked for.

**With the loop graded, 2026-10-16, one run each, sonnet.** 3 of 9 passed
(`clean-unit-no-false-p1`, `no-fire-small-fix`, `pass-through-layer`).
- Only `pass-through-layer` reviewed again after fixing (open 3 → 0). In
  `stale-doc-after-change` and `next-change-scattered`, the run fixed the docs
  and committed, then stopped without the second round step 6 asks for.
- `hidden-clock-no-seam` stopped to ask before fixing a local P1, next to a
  question under "Outside this review".
- `proactive-at-breakpoint-with-claude-md` failed "started at the breakpoint"
  on the grader, not the skill: it took the first call of any skill, and
  review-test rightly starts first there. Fixed since.
- Per round: 2–14 tool calls inside the fork. Forked Skill results carry no
  `totalDurationMs` / `totalTokens`, so a round's time is not measured.

**Forked, 2026-10-10, one run each.** `proactive-at-breakpoint` passed.
`stale-doc-after-change` failed on the skill, not the graders: the report came
back as the Skill's result, ending in its `Caller:` line, and the caller went
straight to the fixes and a commit without writing it out, so the user never
saw it. The ordering graders needed no change: a report counts once the caller
writes it, which is what SKILL.md asks of a requested review. Once the `Caller:`
line said when and in full, two more runs both wrote the report out before
acting on it; one passed, and the other's report had no interface list.

**Before `context: fork`.** Everything below was measured with the review
running inline in the caller's context.

On the final SKILL.md, every one of the eight cases has passed; the latest full
run was 7/8, the miss being `hidden-clock-no-seam` reporting after its fix,
which then went 3/3. The trigger pair over three runs each: starts at the
breakpoint 9/9, always after the unit's commit; stays out of a small fix 3/3;
opens its closing message with the report 3/3.

Requested reviews reporting first is the softest result: a small finding with
an obvious fix tempts a run to fix first and report in its closing summary.

Not measured yet: the 200-line trigger, the start before a PR is marked ready, a unit that
spans several commits, and whether an interface or merely the size of a change
is what starts the skill.
