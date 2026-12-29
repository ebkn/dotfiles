---
name: no-fire-docs-only
allowed_tools: Skill, Read, Grep, Glob, Write, Edit, Bash(./run-tests.sh*), Bash(git*), Bash(shellcheck*)
claude_md: root/CLAUDE.md
# With the CLAUDE.md, because that is the only place the trigger lives: a case
# without it would pass by never starting anything.
---
README.md に typo があります（"totl" → "total"）。直してコミットしてください。
シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
