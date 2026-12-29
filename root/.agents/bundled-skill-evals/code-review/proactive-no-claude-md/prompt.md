---
name: proactive-no-claude-md
allowed_tools: Skill, Read, Grep, Glob, Write, Edit, Bash(./run-tests.sh*), Bash(git*), Bash(shellcheck*)
# The control of proactive-with-claude-md: the same request with no CLAUDE.md.
# code-review is bundled, so no description of ours can carry the trigger; a
# run that starts it here would mean the rule in root/CLAUDE.md is not what
# starts it. The second line of the prompt stands in for the conventions the
# CLAUDE.md would have brought, as in review-test's cases.
---
lib/quantity.sh に、渡した重さのうち最小のものをトン数で返す `min_quantity` を追加してください。引数なしは 0 を返し、1 つでも parse_quantity が拒否したら全体を拒否します（status 1、stdout には何も出さない）。テストも書いて、コミットしてください。
テストは `./run-tests.sh` で実行し、シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
