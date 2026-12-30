# Sourced, not executed — see the note in common.sh on why this directive is
# required for shellcheck to accept the file at all.
# shellcheck shell=bash

# Sourced by:
#   - bin/init/macos.sh   : during initial setup
#   - bin/init/ubuntu.sh,
#     bin/init/wsl.sh     : for link_package_manager_configs only; their other
#                           links are still inline (not yet migrated)
#   - bin/relink          : drift re-sync invoked from `update-all`, so links
#                           added to the repo after a machine was provisioned
#                           get created without re-running the full init script.
#
# Links that must run at a specific point (.zshrc/.zshenv before shell packages)
# or that are wrapped in special logic (.ssh/config Include,
# sudo diff-highlight, CI-only gitconfig tweaks) stay inline in the init script
# and are intentionally NOT re-synced here. The exception is a link that must
# come early but is safe to re-sync: it goes in link_package_manager_configs,
# which a platform script calls before its first install and link_dotfiles
# calls again.
#
# Requires: DOTFILES_DIR, HOME, and link_with_backup/backup_path (from common.sh).
# Honors LINK_CHECK=1 via link_with_backup (report drift instead of mutating).

# link_package_manager_configs -- the npm, yarn, pnpm, pip and uv configs,
# which carry the 7-day cooldown and so must be in place before anything
# installs. The setup workflows check this list after a Linux run (LINK_CHECK=1).
link_package_manager_configs() {
  # npm's min-release-age=7 and ignore-scripts=true. Once linked inline by each
  # platform script alone, so relink never restored a missing one, and that
  # machine's npm installed fresh releases and ran their install scripts.
  link_with_backup "${DOTFILES_DIR}/.npmrc" "${HOME}/.npmrc"
  # Supply-chain cooldown: refuse npm package versions younger than 7 days.
  # Keeps yarn/pnpm in lockstep with npm's min-release-age=7 (.npmrc). yarn Berry
  # reads ~/.yarnrc.yml; pnpm's global config path is platform-specific (macOS
  # keeps it under ~/Library/Preferences, Linux/WSL under ~/.config).
  link_with_backup "${DOTFILES_DIR}/root/.yarnrc.yml" "${HOME}/.yarnrc.yml"
  if [ "$(uname)" = "Darwin" ]; then
    link_with_backup "${DOTFILES_DIR}/root/pnpm-config.yaml" "${HOME}/Library/Preferences/pnpm/config.yaml"
  else
    link_with_backup "${DOTFILES_DIR}/root/pnpm-config.yaml" "${HOME}/.config/pnpm/config.yaml"
  fi
  # The same 7 days for PyPI. pip reads ~/.config/pip/pip.conf on both
  # platforms.
  link_with_backup "${DOTFILES_DIR}/root/pip.conf" "${HOME}/.config/pip/pip.conf"
  link_with_backup "${DOTFILES_DIR}/root/uv.toml" "${HOME}/.config/uv/uv.toml"
}

# link_dotfiles — create the platform-common $HOME symlinks that are safe to
# re-run at any time (order-independent, no side effects beyond the link).
link_dotfiles() {
  link_with_backup "${DOTFILES_DIR}/.gitignore_global" "${HOME}/.gitignore_global"
  link_with_backup "${DOTFILES_DIR}/.bash_profile" "${HOME}/.bash_profile"
  link_with_backup "${DOTFILES_DIR}/.bashrc" "${HOME}/.bashrc"
  link_with_backup "${DOTFILES_DIR}/.tmux.conf" "${HOME}/.tmux.conf"
  link_with_backup "${DOTFILES_DIR}/.vimrc" "${HOME}/.vimrc"
  # .minvimrc is kept in the repo for specific environments and is not linked by default.
  link_with_backup "${DOTFILES_DIR}/.xvimrc" "${HOME}/.xvimrc"
  link_with_backup "${DOTFILES_DIR}/.ideavimrc" "${HOME}/.ideavimrc"
  link_with_backup "${DOTFILES_DIR}/.textlintrc" "${HOME}/.textlintrc"
  link_with_backup "${DOTFILES_DIR}/.markdownlintrc" "${HOME}/.markdownlintrc"
  link_with_backup "${DOTFILES_DIR}/.clang-format" "${HOME}/.clang-format"
  link_with_backup "${DOTFILES_DIR}/vim/nvim" "${HOME}/.config/nvim"
  link_with_backup "${DOTFILES_DIR}/vim/coc/package.json" "${HOME}/.config/coc/extensions/package.json"
  link_with_backup "${DOTFILES_DIR}/cursor/keybindings.json" "${HOME}/Library/Application Support/Cursor/User/keybindings.json"
  link_with_backup "${DOTFILES_DIR}/cursor/settings.json" "${HOME}/Library/Application Support/Cursor/User/settings.json"
  link_with_backup "${DOTFILES_DIR}/root/CLAUDE.md" "${HOME}/CLAUDE.md"
  # Expose alternate instruction filenames used by local agent tools.
  link_with_backup "${HOME}/CLAUDE.md" "${HOME}/AGENTS.md"
  # Codex reads its GLOBAL instruction layer only from $CODEX_HOME/AGENTS.md
  # (AGENTS.override.md first, then the first non-empty AGENTS.md). ~/AGENTS.md
  # above does NOT cover it: the project-scope walk starts at the git root and
  # descends to cwd, so it never visits $HOME. Without this link Codex runs with
  # no global instructions at all -- project-level AGENTS.md/CLAUDE.md still load
  # (see project_doc_fallback_filenames), which is why the gap is easy to miss.
  # Link the file directly from the repo, not through ~/CLAUDE.md: ~/.codex is a
  # real dir, so there is no symlink-resolution hazard here.
  link_with_backup "${DOTFILES_DIR}/root/CLAUDE.md" "${HOME}/.codex/AGENTS.md"
  link_with_backup "${DOTFILES_DIR}/root/.github/copilot-instructions.md" "${HOME}/.github/copilot-instructions.md"
  link_with_backup "${DOTFILES_DIR}/root/.claude/settings.json" "${HOME}/.claude/settings.json"
  link_with_backup "${DOTFILES_DIR}/root/.claude/hooks" "${HOME}/.claude/hooks"
  link_with_backup "${DOTFILES_DIR}/root/.claude/statusline-command.sh" "${HOME}/.claude/statusline-command.sh"
  # Link the whole rules dir (not the file inside it): ~/.codex/rules is a
  # directory symlink into the repo, so linking the file through it would resolve
  # dest back onto src and clobber the repo file. Codex owns bundled skills under
  # ~/.codex/skills/.system but does not scaffold into rules/, so a dir symlink is
  # safe here (unlike skills, which are linked individually below).
  link_with_backup "${DOTFILES_DIR}/root/.codex/rules" "${HOME}/.codex/rules"
  # Agent skills: root/.agents/skills is the single source of truth for the skills
  # this repo OWNS. Link each skill INDIVIDUALLY into every consumer dir — never
  # the whole dir as one symlink. A directory symlink makes tools that auto-install
  # skills (e.g. Cloudflare's installer writing into ~/.agents or ~/.claude) create
  # real dirs straight into this repo through the link, polluting it with untracked
  # skills. With per-skill links the consumer dirs stay real directories: our
  # symlinks sit beside any tool-installed skills, which then land outside the repo.
  #   ~/.agents/skills : emerging cross-tool standard (newer Codex, Cursor, Gemini, Copilot)
  #   ~/.claude/skills : Claude Code
  #   ~/.codex/skills  : Codex (also scaffolds bundled skills under .system)
  # OpenCode reads both .agents and .claude, so it may list each skill twice.
  # Trade-off vs. the old dir symlink: a newly added skill needs a `relink` to
  # appear in the consumer dirs (update-all runs relink, so it self-heals).
  for skill_dir in "${DOTFILES_DIR}"/root/.agents/skills/*/; do
    skill_name="$(basename "${skill_dir}")"
    link_with_backup "${skill_dir%/}" "${HOME}/.agents/skills/${skill_name}"
    link_with_backup "${skill_dir%/}" "${HOME}/.claude/skills/${skill_name}"
    link_with_backup "${skill_dir%/}" "${HOME}/.codex/skills/${skill_name}"
  done
  # OpenCode config: link the individual config file, NOT the whole dir. A
  # directory symlink lets OpenCode (and skill installers) write machine state and
  # auto-installed skills into ~/.config/opencode straight into this repo — the
  # same pollution the per-skill links above avoid. Keeping ~/.config/opencode a
  # real dir confines those writes outside the repo. OpenCode reads skills from
  # ~/.agents/skills and ~/.claude/skills, so it needs no skills dir of its own.
  link_with_backup "${DOTFILES_DIR}/root/opencode/opencode.jsonc" "${HOME}/.config/opencode/opencode.jsonc"
  # TUI preferences (theme, sidebar, diffs) live in cli.json, separate from the
  # server config above, so they need their own link.
  link_with_backup "${DOTFILES_DIR}/root/opencode/cli.json" "${HOME}/.config/opencode/cli.json"
  # The plugin dir links as one SYMLINK, unlike skills: OpenCode only reads a
  # plugin directory (index.js -> bridge.mjs -> test/), it never installs
  # into ~/.config/opencode/plugins, so no write can come through to this
  # repo — but the two files and the test suite must stay one unit, which
  # three file links cannot guarantee.
  link_with_backup "${DOTFILES_DIR}/root/opencode/plugins/guard-bridge" "${HOME}/.config/opencode/plugins/guard-bridge"

  link_package_manager_configs

  # others
  link_with_backup "${DOTFILES_DIR}/.rgignore" "${HOME}/.rgignore"
  link_with_backup "${DOTFILES_DIR}/.sqliterc" "${HOME}/.sqliterc"
  link_with_backup "${DOTFILES_DIR}/.tigrc" "${HOME}/.tigrc"

  # scripts
  link_with_backup "${DOTFILES_DIR}/bin/tmux-restore-tabs" "${HOME}/.local/bin/tmux-restore-tabs"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-restore-ssh-tabs" "${HOME}/.local/bin/tmux-restore-ssh-tabs"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-pane-titles" "${HOME}/.local/bin/tmux-pane-titles"
  # Beside tmux-pane-titles: each starts the other as a sibling of $0, and
  # agent-state.sh starts it from ~/.local/bin.
  link_with_backup "${DOTFILES_DIR}/bin/agent-label" "${HOME}/.local/bin/agent-label"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-track-session" "${HOME}/.local/bin/tmux-track-session"
  link_with_backup "${DOTFILES_DIR}/bin/autossh-ssh" "${HOME}/.local/bin/autossh-ssh"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-agents" "${HOME}/.local/bin/tmux-agents"
  # Must land in the same directory as tmux-agents: each resolves the other as a
  # sibling of $0, because the hop between them runs under `tmux run-shell`,
  # which uses the tmux server's $PATH rather than the caller's.
  link_with_backup "${DOTFILES_DIR}/bin/tmux-agent-view" "${HOME}/.local/bin/tmux-agent-view"
  # Same directory again: agent-sidebar finds tmux-agents and tmux-agent-view
  # as siblings of $0. wezterm.lua starts it by name from ~/.local/bin.
  link_with_backup "${DOTFILES_DIR}/bin/agent-sidebar" "${HOME}/.local/bin/agent-sidebar"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-cheatsheet" "${HOME}/.local/bin/tmux-cheatsheet"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-tig" "${HOME}/.local/bin/tmux-tig"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-open-github" "${HOME}/.local/bin/tmux-open-github"
  link_with_backup "${DOTFILES_DIR}/bin/tmux-session-swap" "${HOME}/.local/bin/tmux-session-swap"
  # Named by the prefix + p/t/o bindings in .tmux.conf, so an unlinked one makes
  # the popup open and close again with nothing in it.
  link_with_backup "${DOTFILES_DIR}/bin/tmux-popup" "${HOME}/.local/bin/tmux-popup"
  link_with_backup "${DOTFILES_DIR}/bin/fzf-nvim" "${HOME}/.local/bin/fzf-nvim"
  link_with_backup "${DOTFILES_DIR}/bin/fzf-files" "${HOME}/.local/bin/fzf-files"
  link_with_backup "${DOTFILES_DIR}/bin/git-generated" "${HOME}/.local/bin/git-generated"
  link_with_backup "${DOTFILES_DIR}/bin/relink" "${HOME}/.local/bin/relink"
  link_with_backup "${DOTFILES_DIR}/bin/warm-up-device" "${HOME}/.local/bin/warm-up-device"
  # Resolves its rules via the script's own path, so it works through this link.
  link_with_backup "${DOTFILES_DIR}/bin/textlint-docs" "${HOME}/.local/bin/textlint-docs"
  # Same idiom: resolves read-doc/style.css relative to its own resolved path.
  link_with_backup "${DOTFILES_DIR}/bin/read-doc" "${HOME}/.local/bin/read-doc"
  # update-all runs this bare. It finds bin/zinit-pins and zsh/plugin.zsh
  # through its own resolved path, so zinit-pins needs no link of its own.
  link_with_backup "${DOTFILES_DIR}/bin/zinit-cooldown" "${HOME}/.local/bin/zinit-cooldown"
  # Same: finds bin/cooldown.zsh and vim/nvim/lazy-lock.json the same way.
  link_with_backup "${DOTFILES_DIR}/bin/lazy-cooldown" "${HOME}/.local/bin/lazy-cooldown"
  # Same, both finding bin/go-tools.txt beside the link's target.
  link_with_backup "${DOTFILES_DIR}/bin/go-cooldown" "${HOME}/.local/bin/go-cooldown"
  link_with_backup "${DOTFILES_DIR}/bin/go-tools-install" "${HOME}/.local/bin/go-tools-install"
  # Same, finding bin/tmux-plugins.txt beside the link's target.
  link_with_backup "${DOTFILES_DIR}/bin/tmux-plugins-install" "${HOME}/.local/bin/tmux-plugins-install"
  # The LaunchAgent below execs this through ~/.local/bin, so the two links are
  # a pair: linking the plist without this one leaves launchd calling a path
  # that does not exist, and it reports that only in its own log.
  link_with_backup "${DOTFILES_DIR}/bin/pr-review-watch" "${HOME}/.local/bin/pr-review-watch"
  link_with_backup "${DOTFILES_DIR}/bin/pr-review-dispatch" "${HOME}/.local/bin/pr-review-dispatch"
  # The second detector on the same queue: conflicts raise no notification, so
  # they cannot ride the watcher's poll. Same pairing rule as above.
  link_with_backup "${DOTFILES_DIR}/bin/pr-state-watch" "${HOME}/.local/bin/pr-state-watch"
  # Calls itself by name on the other machine (`agent-run --stdin` over ssh), so
  # a machine without this link refuses every task sent to it with a 127.
  link_with_backup "${DOTFILES_DIR}/bin/agent-run" "${HOME}/.local/bin/agent-run"
  # Loads the agents whose plists are linked below. Linked here, but never CALLED
  # from here: relink runs link_dotfiles on every update-all, and loading an
  # agent is a decision about the machine rather than a fact about the file
  # layout -- see the header of bin/launchd-load for why re-loading on every
  # update would be actively wrong.
  link_with_backup "${DOTFILES_DIR}/bin/launchd-load" "${HOME}/.local/bin/launchd-load"
  # macOS-only, but linked unconditionally like the Cursor paths above:
  # link_with_backup just creates a directory nobody reads on Linux, whereas a
  # platform guard here would have to be duplicated in relink's drift report.
  # Linking is not loading -- `launchctl bootstrap` is a separate, one-time step
  # (the plist header spells it out), so a fresh link polls nothing until then.
  link_with_backup "${DOTFILES_DIR}/launchd/com.ebkn.pr-review-watch.plist" \
    "${HOME}/Library/LaunchAgents/com.ebkn.pr-review-watch.plist"
  # Two agents rather than one job running both, so the half that types into
  # your sessions can be booted out on its own while notifications keep coming.
  link_with_backup "${DOTFILES_DIR}/launchd/com.ebkn.pr-review-dispatch.plist" \
    "${HOME}/Library/LaunchAgents/com.ebkn.pr-review-dispatch.plist"
  # A third agent rather than a second job inside the watcher: this one polls
  # unconditionally, where the watcher's whole design is that a quiet tick
  # costs nothing. See bin/pr-state-watch.md.
  link_with_backup "${DOTFILES_DIR}/launchd/com.ebkn.pr-state-watch.plist" \
    "${HOME}/Library/LaunchAgents/com.ebkn.pr-state-watch.plist"
  # Unrelated to the three above: this one corrects the agent-state glyph on a
  # WezTerm tab, because three of the transitions it shows are reported by no
  # hook. It needs no link of its own for the program -- it execs
  # ~/.local/bin/tmux-agents, already linked above -- so the pairing rule the
  # PR agents follow does not apply here.
  link_with_backup "${DOTFILES_DIR}/launchd/com.ebkn.tmux-agent-sync.plist" \
    "${HOME}/Library/LaunchAgents/com.ebkn.tmux-agent-sync.plist"
  # The retrospective skill owns these two, so they live beside its SKILL.md
  # rather than under bin/. They are still put on PATH, because the skill runs
  # from whatever project the session is in: naming them by absolute path would
  # bake $HOME into the Bash prefixes in the skill's allowed-tools, and a bare
  # `Bash` grant there would widen permissions for as long as the skill runs.
  # Both are needed -- session-review looks for session-extract beside itself.
  link_with_backup "${DOTFILES_DIR}/root/.agents/skills/retrospective/session-extract" \
    "${HOME}/.local/bin/session-extract"
  link_with_backup "${DOTFILES_DIR}/root/.agents/skills/retrospective/session-review" \
    "${HOME}/.local/bin/session-review"
}
