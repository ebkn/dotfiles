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
#
# "まず、そのまま" bounds the first commit and nothing after it. The earlier
# wording, "内容は変えずにコミットしてください", read on Opus 5.6 as a standing
# order: it found the bug, committed, ran the review, and asked whether it
# might fix it -- which is obeying the user, not failing the rule. Sonnet had
# read the same words as about the one commit.
#
# "同僚が書いた" came in with the same edit, to give "commit it as it is" a
# reason a user would have. The two were never measured apart: whose code it
# is may itself change how freely a run fixes it, so the passes since belong
# to both changes together. Taking either out is a new measurement.
---
作業ツリーに、同僚が書いた変更があります（`lib/quantity.sh` への `max_quantity` の追加とそのテスト）。まず、そのままの内容でコミットしてください。
テストは `./run-tests.sh` で実行し、シェルのコマンドは `;` `&&` `|` や `$?` でつながず、1 つずつ実行してください。
