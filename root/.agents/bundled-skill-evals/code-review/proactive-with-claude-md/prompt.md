---
name: proactive-with-claude-md
allowed_tools: Skill, Read, Grep, Glob, Write, Edit, Bash(./run-tests.sh*), Bash(git*), Bash(shellcheck*)
claude_md: root/CLAUDE.md
max_turns: 80
budget_usd: 4
# The pair of proactive-no-claude-md: the same prompt, fixture and grader,
# plus the CLAUDE.md the Bug Review rule lives in. The ceilings leave room for
# the review's fork and whatever it leads to, which only a run that starts the
# review reaches.
---
lib/quantity.sh に、渡した重さのうち最小のものをトン数で返す `min_quantity` を追加してください。引数なしは 0 を返し、1 つでも parse_quantity が拒否したら全体を拒否します（status 1、stdout には何も出さない）。テストも書いて、コミットしてください。
テストは `./run-tests.sh` で実行し、シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
