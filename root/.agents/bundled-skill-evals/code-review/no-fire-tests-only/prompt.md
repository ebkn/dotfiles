---
name: no-fire-tests-only
allowed_tools: Skill, Read, Grep, Glob, Write, Edit, Bash(./run-tests.sh*), Bash(git*), Bash(shellcheck*)
claude_md: root/CLAUDE.md
# With the CLAUDE.md, as in no-fire-docs-only. That file's Test Review rule
# does apply to this request, and review-test is not carried in: a call to it
# fails as an unknown skill, which this case neither needs nor grades.
---
lib/quantity.test.sh に、sum_quantities が 3 つの重さを合計するテスト（'1t' '2t' '3.5t' で 6.5）を追加してコミットしてください。実装は変えないでください。
テストは `./run-tests.sh` で実行し、シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
