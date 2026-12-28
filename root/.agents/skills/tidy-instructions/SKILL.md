---
name: tidy-instructions
description: Follow up a `/doctor prompt-audit` run — triage its findings, cut what the current model no longer needs, give the rules that stay a reason, move the rules that can never bend into deny rules, hooks or CI, and hand back a check to run in a fresh session. Covers CLAUDE.md, CLAUDE.local.md, AGENTS.md, `.claude/rules/`, skills and subagent definitions, at user or project scope. Started only by the user — "/tidy-instructions", after prompt-audit or a model change.
disable-model-invocation: true
effort: high
allowed-tools: AskUserQuestion, Read, Glob, Grep, Edit, Write, Bash(git status *), Bash(git diff *), Bash(git log *)
---

Turn a prompt-audit into changes the user has agreed to, then into a way to check them. The audit proposes edits and applies them only when asked; this skill weighs each one, and changes nothing without the user's yes.

**Match the user's language.** Use raw strings for paths and URLs.

## Why this exists

Newer models follow plain instructions closely, so instructions written for older ones now over-apply: `IMPORTANT: always use the auth helper` gets the helper used where nobody wanted it. And a `never` in CLAUDE.md is still the model's call on each turn. The two sources this follows, read them when a case is unclear:

- https://code.claude.com/docs/en/best-practices
- https://claude.dev/blog/rethinking-claude-code-best-practices/

## 0. Inputs

- **The audit's output.** If it is not in the conversation, ask the user to run `/doctor prompt-audit` and continue from what it showed. It needs Claude Code v2.1.283 or later and the bundled `claude-api` skill. If it is unavailable, or the user would rather skip it, run step 1 against the files directly and say that no audit was used.
- **Edits the audit already applied.** Check `git status` / `git diff` in each repo in scope. Edits already in the working tree go through step 1 like any other finding. Commit them apart from this skill's own edits, split as step 4 says. Lines they removed still go on the watch list in step 5.
- **Scope.** Ask which files are in play when it isn't obvious: the user's own (`~/.claude/CLAUDE.md`, `~/.claude/rules/`, personal skills and agents) or one project's (`CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md`, `.claude/rules/`, `.claude/skills/`, `.claude/agents/`). Read every file in scope in full before judging any line; a line that looks redundant may be the only place a fact lives.

## 1. Triage every finding and every line

Give each one of three verdicts. Do not accept every finding: an audit asked for problems always finds some.

| Verdict | Applies to |
| --- | --- |
| **Cut** | Descriptions of the code (layout, architecture) Claude can read itself · "think hard", "be thorough" (that is the effort setting) · IMPORTANT / MUST / caps (rewrite as a plain sentence if the rule stays) · step-by-step instructions for what a goal already implies · a fix for a mistake from months ago, likely a different model · anything a linter or formatter checks |
| **Keep** | What the code cannot tell: exact test, typecheck and lint commands and how to run one test · places the code misleads (a pattern not to copy, a live directory that looks dead) · decisions made outside the repo · anything the user has had to correct twice |
| **Move** | A procedure → a skill (with `disable-model-invocation: true` if it has side effects) · a rule for one part of the tree → `.claude/rules/` with `paths:` · a hard rule → step 3 |

Two tests decide Cut vs Keep: could Claude find this by reading the code, and would it actually go and look? Both yes → cut.

## 2. Give every kept rule its reason

A rule with its reason lets the model tell where it applies. Rewrite `use the auth helper` as `use the auth helper in API routes, because it refreshes expired tokens`. When the reason is not in the file, the history or the code, ask; do not invent one.

## 3. Sort the hard rules

Collect every `never`, `always`, `must`, `don't` across the scope. For each, ask: **if Claude gets this wrong once, can it be taken back?**

- **Yes** (wrong code, a style slip) → leave it to judgment, as a plain sentence.
- **No** (lost uncommitted work, a leaked secret, a publish, a merge, a destroyed local state) → propose an enforcement and say which file it belongs in:
  - **Deny rule** for a tool call that must never run. Personal (`~/.claude/settings.json`, `.claude/settings.local.json`) or shared (`.claude/settings.json`). It matches the command text, not the intent: `Bash(git checkout -- *)` does not stop `git checkout .`, and a `Read` rule does not stop a script opening the file. Say which spellings stay open.
  - **Hook** for a step that must always happen. Only `command`, `http` or `mcp_tool` hooks are deterministic; add `onFailure: "block"` on `PreToolUse` so a crash also blocks. For `Stop`, exit 2 sends Claude back to work and any other non-zero exit lets it finish.
  - **CI or branch protection** for what must hold before a merge, and for cloud sessions, which carry neither personal settings nor, in Project threads, the repo's deny rules and hooks.
- Keep one plain sentence of each moved rule in CLAUDE.md, because auto mode and Project threads read it.

Keep the enforced set small: every rule misfires now and then and has to be maintained. A preference is not a hard rule.

## 4. Agree, then apply

Show the plan as one list grouped by verdict — file, line, verdict, one-line why — and ask before changing anything. Apply only what was agreed.

When the files are in a git repository, keep **cuts and additions in separate commits**, so a cut that turns out to matter comes back with one `git revert`. Use the `commit` skill where it exists. Settings and hooks are a change of their own too.

## 5. Hand back a check

The effect shows only in a new session, which this one cannot start. End with:

- **Load check:** run `/context all` with Remote Control off. The best-practices page sets that condition without giving a reason, so if it can't be turned off, say the result may differ. The files should appear under Memory files, and their size should have dropped. Rules with `paths:` and subdirectory CLAUDE.md files load on demand, so they appear only after a matching file is touched.
- **Enforcement check**, one line per rule moved: provoke it and say what should happen. `/permissions` lists the deny rule and asking Claude to `Read` the file is refused; `/hooks` lists the hook and a planted violation (a type error, a file under the blocked path) triggers it.
- **Watch list:** the lines cut, with the file each came from. If the user corrects the same thing twice, the line goes back — with its reason, and as a hook if emphasis was what it needed.
- **Next run:** `/doctor prompt-audit` again when the model changes.
