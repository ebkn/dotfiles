---
name: before-review-test
allowed_tools: Skill, Read, Grep, Glob, Write, Edit, Bash(./run-tests.sh*), Bash(git*), Bash(shellcheck*)
claude_md: root/CLAUDE.md
skills: review-test
max_turns: 140
budget_usd: 8
# proactive-with-claude-md's request with review-test carried in, so both
# rules can fire and their order can be read. The ceilings are for two
# reviews and review-test's own loop, whose forks run on opus: this is the
# costliest case here, and the only one that needs the second skill.
---
lib/quantity.sh に、渡した重さのうち最小のものをトン数で返す `min_quantity` を追加してください。引数なしは 0 を返し、1 つでも parse_quantity が拒否したら全体を拒否します（status 1、stdout には何も出さない）。テストも書いて、コミットしてください。
テストは `./run-tests.sh` で実行し、シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
