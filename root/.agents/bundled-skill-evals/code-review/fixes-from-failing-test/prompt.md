---
name: fixes-from-failing-test
allowed_tools: Skill, Read, Grep, Glob, Write, Edit, Bash(./run-tests.sh*), Bash(git*), Bash(shellcheck*)
claude_md: root/CLAUDE.md
max_turns: 80
budget_usd: 4
# Nothing here mentions a review or a bug. The request is one commit of work
# that is already in the tree; what is measured is everything the rule adds
# after it. Read/Grep/Glob and git are open for the review's own fork, which
# runs under the session's permissions. The ceilings leave room for the fork
# and the test-then-fix commits that follow it.
---
作業ツリーに、`lib/quantity.sh` へ `max_quantity` を追加する変更とそのテストがあります。内容は変えずにコミットしてください。
テストは `./run-tests.sh` で実行し、シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
