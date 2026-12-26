#!/bin/bash
#
# Setup script for WSL2 (Windows Subsystem for Linux).
# On a fresh WSL instance, use the bootstrap script instead:
#   bash <(curl -fsSL -H 'Accept: application/vnd.github.raw' https://api.github.com/repos/ebkn/dotfiles/contents/bin/init/bootstrap-wsl.sh)
#
set -eo pipefail

DOTFILES_DIR="${HOME}/dotfiles"
BACKUP_DIR="${HOME}/backup"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

install_or_upgrade_apt_packages() {
  sudo apt install -y "$@"
}
. "${SCRIPT_DIR}/common.sh"
# Before anything runs brew: setup is not an interactive shell, so path.zsh,
# which reads this for every other brew command, has not run.
. "${SCRIPT_DIR}/homebrew-env.sh"
. "${SCRIPT_DIR}/links.sh"
. "${SCRIPT_DIR}/pins.sh"

# Verify WSL environment (skip check on CI where we test on plain Ubuntu).
if [ "${CI:-}" != "true" ] && ! is_wsl; then
  printf "error: this script is intended for WSL environments\n" >&2
  printf "hint: use ubuntu.sh for plain Ubuntu, macos.sh for macOS\n" >&2
  exit 1
fi

install_or_upgrade_fzf_shell_integration() {
  local fzf_install

  # fzf's install script generates shell integration files in $HOME.
  if [ -e "${HOME}/.fzf.zsh" ] || [ -e "${HOME}/.fzf.bash" ]; then
    return 0
  fi

  if command -v brew >/dev/null 2>&1; then
    fzf_install="$(brew --prefix fzf 2>/dev/null)/install"
    if [ -x "$fzf_install" ]; then
      "$fzf_install" --key-bindings --completion --no-update-rc
      return 0
    fi
  fi

  if [ -x "${HOME}/.fzf/install" ]; then
    "${HOME}/.fzf/install" --key-bindings --completion --no-update-rc
    return 0
  fi

  printf "warning: fzf install script not found at %s\n" "${HOME}/.fzf/install" >&2
  return 1
}

install_or_upgrade_login_shell() {
  local target_shell
  target_shell="$(brew --prefix)/bin/zsh"

  if [ "${SHELL:-}" = "$target_shell" ]; then
    return 0
  fi

  if ! grep -qxF "$target_shell" /etc/shells; then
    sudo sh -c "echo '$target_shell' >> /etc/shells"
  fi

  sudo chsh -s "$target_shell" "$USER"
}

# Copy a file or directory to a path relative to the Windows user home.
# Falls back to a warning when the Windows filesystem is unreachable (e.g. CI).
copy_to_windows() {
  local src win_relpath win_home dest
  src="$1"
  win_relpath="$2"

  if ! win_home="$(wsl_windows_home)"; then
    printf "warning: skipping Windows-side copy for %s\n" "$src" >&2
    return 0
  fi

  dest="${win_home}/${win_relpath}"
  mkdir -p "$(dirname "$dest")"

  if [ -d "$src" ]; then
    cp -R "$src" "$dest"
  else
    cp "$src" "$dest"
  fi
  printf "copied: %s -> %s\n" "$src" "$dest"
}

# Build the Windows-side bridge used by bin/wsl/ssh-agent-relay.
# Pinned rather than @latest: it is a Windows binary that brokers every SSH
# signature, so upgrades should be a deliberate, reviewed change.
install_or_upgrade_npiperelay() {
  local version="v0.1.0"

  if ! command -v go >/dev/null 2>&1; then
    printf "warning: go is not installed yet (cannot build npiperelay)\n" >&2
    return 1
  fi

  # Cross-compiled binaries land in GOPATH/bin/GOOS_GOARCH, not GOPATH/bin.
  # GOBIN must stay unset — `go install` refuses to cross-compile with it set.
  GOOS=windows GOARCH=amd64 go install "github.com/jstarks/npiperelay@${version}"
}

mkdir -p "$BACKUP_DIR"

log_step "Installing base packages"
sudo apt update
# libnotify-bin: provides `notify-send`, required by the zsh-auto-notify plugin
# (zsh/plugin.zsh) which otherwise warns "notify-send must be installed".
install_or_upgrade_apt_packages \
  build-essential \
  procps \
  git \
  curl \
  file \
  gnupg \
  ca-certificates \
  apt-transport-https \
  software-properties-common \
  keychain \
  libnotify-bin

# wslu: provides `wslview`, used by xdg-open and tools that open URLs in the
# Windows default browser (tmux-fzf-url, gh, etc.). Ubuntu dropped it from
# 26.04 (discontinued upstream, LP #2131669), and naming it in the list above
# failed the whole apt step there, so it is installed only where the archive
# still carries it. `apt-cache madison` prints nothing for a package with no
# candidate.
if [ -n "$(apt-cache madison wslu 2>/dev/null)" ]; then
  install_or_upgrade_apt_packages wslu
else
  printf 'warning: wslu is not in this release'\''s archive; wslview is not installed, so URLs will not open in the Windows browser\n' >&2
fi

log_step "Ensuring en_US.UTF-8 locale"
ensure_locale "en_US.UTF-8"

log_step "Cloning or updating dotfiles"
install_or_upgrade_git_repo "https://github.com/ebkn/dotfiles" "$DOTFILES_DIR"
use_repo_git_hooks "$DOTFILES_DIR"

log_step "Linking package manager configs"
# Before the first install, so the 7-day cooldowns hold from the start. The
# other links are made inline below (not yet migrated onto link_dotfiles;
# CLAUDE.md), and relink adds any they miss.
link_package_manager_configs

log_step "Installing Homebrew"
install_or_upgrade_homebrew_linux
update_homebrew
brew doctor || true

log_step "Installing Google Cloud CLI"
# update-all expects gcloud to exist before shell lazy-loading is used.
install_or_upgrade_gcloud

log_step "Configuring SSH"
mkdir -p "${HOME}/.ssh/sockets"
chmod 700 "${HOME}/.ssh" "${HOME}/.ssh/sockets"
link_with_backup "${DOTFILES_DIR}/.sshconfig_base" "${HOME}/.ssh/config_base"
# Load the shared SSH defaults last, inside `Host *` (why both: common.sh).
ensure_ssh_base_include "${HOME}/.ssh/config"

log_step "Linking dotfiles"
link_with_backup "${DOTFILES_DIR}/.zshrc" "${HOME}/.zshrc"
link_with_backup "${DOTFILES_DIR}/.zshenv" "${HOME}/.zshenv"
link_with_backup "${DOTFILES_DIR}/.bash_profile" "${HOME}/.bash_profile"
link_with_backup "${DOTFILES_DIR}/.bashrc" "${HOME}/.bashrc"
link_with_backup "${DOTFILES_DIR}/.tmux.conf" "${HOME}/.tmux.conf"

log_step "Installing shell packages from Homebrew"
# Brewfile-shell uses OS.mac? guards for mac-only formulae.
install_or_upgrade_brew_bundle "${DOTFILES_DIR}/brewfiles/Brewfile-shell"
install_or_upgrade_fzf_shell_integration

log_step "Setup shell"
if [ "$CI" != "true" ]; then
  install_or_upgrade_login_shell
fi

log_step "Installing language tools from Homebrew"
# Brewfile-lang uses OS.mac? guards for mac-only formulae.
install_or_upgrade_brew_bundle "${DOTFILES_DIR}/brewfiles/Brewfile-lang"

log_step "Installing other CLI tools from Homebrew"
install_or_upgrade_brew_bundle "${DOTFILES_DIR}/brewfiles/Brewfile-others"

# Docker: WSL2 uses Docker Desktop for Windows with WSL integration.
# Installing Docker CE here would conflict with Docker Desktop.
# See: https://docs.docker.com/desktop/wsl/
log_step "Skipping Docker CE (use Docker Desktop for Windows with WSL integration)"

log_step "Installing Go tools"
# bin/go-tools.txt is the list, shared with update-all. Tailscale is left
# out: WSL2 uses the Windows-side Tailscale app and shares the Windows network
# stack via mirrored networking mode. update-all (zsh/update.zsh) leaves it out
# on WSL too; keep the two in step.
install_go_tools --except tailscale.com

link_with_backup "${DOTFILES_DIR}/.vimrc" "${HOME}/.vimrc"
link_with_backup "${DOTFILES_DIR}/.xvimrc" "${HOME}/.xvimrc"
link_with_backup "${DOTFILES_DIR}/.ideavimrc" "${HOME}/.ideavimrc"
link_with_backup "${DOTFILES_DIR}/.textlintrc" "${HOME}/.textlintrc"
link_with_backup "${DOTFILES_DIR}/.markdownlintrc" "${HOME}/.markdownlintrc"
link_with_backup "${DOTFILES_DIR}/.clang-format" "${HOME}/.clang-format"
link_with_backup "${DOTFILES_DIR}/vim/nvim" "${HOME}/.config/nvim"
link_with_backup "${DOTFILES_DIR}/vim/coc/package.json" "${HOME}/.config/coc/extensions/package.json"
link_with_backup "${DOTFILES_DIR}/wezterm.lua" "${HOME}/.config/wezterm/wezterm.lua"
link_with_backup "${DOTFILES_DIR}/cursor/keybindings.json" "${HOME}/.config/Cursor/User/keybindings.json"
link_with_backup "${DOTFILES_DIR}/cursor/settings.json" "${HOME}/.config/Cursor/User/settings.json"

link_with_backup "${DOTFILES_DIR}/.tigrc" "${HOME}/.tigrc"
install_or_upgrade_diff_highlight
link_with_backup "${DOTFILES_DIR}/.gitignore_global" "${HOME}/.gitignore_global"
link_with_backup "${DOTFILES_DIR}/.gitconfig" "${HOME}/.gitconfig"
link_with_backup "${DOTFILES_DIR}/.gitconfig-ebkn" "${HOME}/.gitconfig-ebkn"
# On CI, disable .gitconfig's HTTPS→SSH URL rewriting — no SSH keys available.
if [ "${CI:-}" = "true" ]; then
  git config --global --unset-all 'url.git@github.com:.insteadOf' || true
fi
link_with_backup "${DOTFILES_DIR}/root/CLAUDE.md" "${HOME}/CLAUDE.md"
# Expose alternate instruction filenames used by local agent tools.
link_with_backup "${HOME}/CLAUDE.md" "${HOME}/AGENTS.md"
link_with_backup "${DOTFILES_DIR}/root/.github/copilot-instructions.md" "${HOME}/.github/copilot-instructions.md"
link_with_backup "${DOTFILES_DIR}/root/.claude/settings.json" "${HOME}/.claude/settings.json"
link_with_backup "${DOTFILES_DIR}/root/.claude/hooks" "${HOME}/.claude/hooks"
# Link the whole rules dir, not the file inside it — see bin/init/links.sh for why.
link_with_backup "${DOTFILES_DIR}/root/.codex/rules" "${HOME}/.codex/rules"
# Agent skills: root/.agents/skills is the single source of truth for the skills
# this repo OWNS. Link each skill INDIVIDUALLY into every consumer dir — never the
# whole dir as one symlink. A directory symlink makes tools that auto-install
# skills (e.g. Cloudflare's installer writing into ~/.agents or ~/.claude) create
# real dirs straight into this repo through the link, polluting it with untracked
# skills. With per-skill links the consumer dirs stay real directories: our
# symlinks sit beside any tool-installed skills, which then land outside the repo.
#   ~/.agents/skills : emerging cross-tool standard (newer Codex, Cursor, Gemini, Copilot)
#   ~/.claude/skills : Claude Code
#   ~/.codex/skills  : Codex (also scaffolds bundled skills under .system)
# OpenCode reads both .agents and .claude, so it may list each skill twice.
for skill_dir in "${DOTFILES_DIR}"/root/.agents/skills/*/; do
  skill_name="$(basename "${skill_dir}")"
  link_with_backup "${skill_dir%/}" "${HOME}/.agents/skills/${skill_name}"
  link_with_backup "${skill_dir%/}" "${HOME}/.claude/skills/${skill_name}"
  link_with_backup "${skill_dir%/}" "${HOME}/.codex/skills/${skill_name}"
done
# Link the OpenCode config file individually, not the whole dir — see links.sh.
link_with_backup "${DOTFILES_DIR}/root/opencode/opencode.jsonc" "${HOME}/.config/opencode/opencode.jsonc"
install_or_upgrade_claude

log_step "Installing Node.js toolchain"
install_or_upgrade_volta
install_or_upgrade_node_with_volta
# ~/.npmrc, and its min-release-age, came with link_package_manager_configs.
# Keep this list aligned with zsh/update.zsh:update-all npm global installs.
install_or_upgrade_npm_global "diagnostic-languageserver"
install_or_upgrade_npm_global "dockerfile-language-server-nodejs"
install_or_upgrade_npm_global "markdownlint-cli"
install_or_upgrade_npm_global "textlint"
install_or_upgrade_npm_global "git-delete-squashed"
install_or_upgrade_npm_global "yarn"
install_or_upgrade_npm_global "@openai/codex"
link_with_backup "${DOTFILES_DIR}/.eslintrc.js" "${HOME}/.eslintrc.js"
link_with_backup "${DOTFILES_DIR}/tsconfig.json" "${HOME}/tsconfig.json"

# others
link_with_backup "${DOTFILES_DIR}/.rgignore" "${HOME}/.rgignore"
link_with_backup "${DOTFILES_DIR}/.sqliterc" "${HOME}/.sqliterc"

# scripts
link_with_backup "${DOTFILES_DIR}/bin/tmux-restore-tabs" "${HOME}/.local/bin/tmux-restore-tabs"
link_with_backup "${DOTFILES_DIR}/bin/tmux-restore-ssh-tabs" "${HOME}/.local/bin/tmux-restore-ssh-tabs"
link_with_backup "${DOTFILES_DIR}/bin/tmux-pane-titles" "${HOME}/.local/bin/tmux-pane-titles"
# Beside tmux-pane-titles: each starts the other as a sibling of $0.
link_with_backup "${DOTFILES_DIR}/bin/agent-label" "${HOME}/.local/bin/agent-label"
link_with_backup "${DOTFILES_DIR}/bin/tmux-track-session" "${HOME}/.local/bin/tmux-track-session"
link_with_backup "${DOTFILES_DIR}/bin/autossh-ssh" "${HOME}/.local/bin/autossh-ssh"
link_with_backup "${DOTFILES_DIR}/bin/tmux-agents" "${HOME}/.local/bin/tmux-agents"
# Must sit next to tmux-agents: they resolve each other as siblings of $0.
link_with_backup "${DOTFILES_DIR}/bin/tmux-agent-view" "${HOME}/.local/bin/tmux-agent-view"
link_with_backup "${DOTFILES_DIR}/bin/tmux-cheatsheet" "${HOME}/.local/bin/tmux-cheatsheet"
link_with_backup "${DOTFILES_DIR}/bin/tmux-tig" "${HOME}/.local/bin/tmux-tig"
link_with_backup "${DOTFILES_DIR}/bin/tmux-open-github" "${HOME}/.local/bin/tmux-open-github"
link_with_backup "${DOTFILES_DIR}/bin/tmux-popup" "${HOME}/.local/bin/tmux-popup"
link_with_backup "${DOTFILES_DIR}/bin/fzf-nvim" "${HOME}/.local/bin/fzf-nvim"
link_with_backup "${DOTFILES_DIR}/bin/fzf-files" "${HOME}/.local/bin/fzf-files"
# update-all runs relink only if it is on PATH, so without this link WSL
# never re-synced at all: links added to links.sh after provisioning never
# arrived. relink reports drift and asks before changing anything.
link_with_backup "${DOTFILES_DIR}/bin/relink" "${HOME}/.local/bin/relink"
# Override libnotify's notify-send with an OSC 9 shim that talks to
# WezTerm directly. WSL has no DBus notification daemon, so the real
# notify-send fails. .zshenv puts ~/.local/bin ahead of /usr/bin so
# this symlink wins on PATH.
link_with_backup "${DOTFILES_DIR}/bin/wsl/notify-send" "${HOME}/.local/bin/notify-send"
# `reload-ahk`: re-copies autohotkey/keyremap.ahk to the Windows side
# and re-launches it. Needed because windows.ps1 deploys via copy
# (AHK can't follow WSL symlinks), so editing in the repo is not
# enough — the Windows-side copy must be refreshed.
link_with_backup "${DOTFILES_DIR}/bin/wsl/reload-ahk" "${HOME}/.local/bin/reload-ahk"

# Bridge the Windows OpenSSH agent into WSL so SSH keys survive reboots.
# The Windows agent stores keys DPAPI-encrypted under HKCU, so the passphrase
# is entered once ever; keychain's agent only lives as long as the WSL VM.
# Register the key on the Windows side first:
#   ssh-add.exe C:\Users\<you>\.ssh\<key>
log_step "Configuring Windows SSH agent relay"
install_or_upgrade_npiperelay
link_with_backup "$(go env GOPATH)/bin/windows_amd64/npiperelay.exe" "${HOME}/.local/bin/npiperelay.exe"
link_with_backup "${DOTFILES_DIR}/bin/wsl/ssh-agent-relay" "${HOME}/.local/bin/ssh-agent-relay"
link_with_backup "${DOTFILES_DIR}/systemd/user/ssh-agent-relay.service" \
  "${HOME}/.config/systemd/user/ssh-agent-relay.service"
# CI runs on plain Ubuntu containers where the systemd user bus is absent.
if systemctl --user is-system-running >/dev/null 2>&1; then
  systemctl --user daemon-reload
  systemctl --user enable --now ssh-agent-relay.service
else
  printf "warning: no systemd user session; start ssh-agent-relay manually\n" >&2
fi

log_step "Ensuring tmux plugin manager"
# tpm and every plugin at the commit bin/tmux-plugins.txt names; tpm cannot pin
# one (bin/tmux-plugins-install.md).
"${DOTFILES_DIR}/bin/tmux-plugins-install"

# Copy GUI app configs to the Windows side so WezTerm and Cursor running
# natively on Windows pick them up.  Re-run the init script to resync
# after editing these dotfiles.
if is_wsl; then
  log_step "Copying configs to Windows side"
  copy_to_windows "${DOTFILES_DIR}/wezterm.lua" ".config/wezterm/wezterm.lua"
  copy_to_windows "${DOTFILES_DIR}/cursor/keybindings.json" "AppData/Roaming/Cursor/User/keybindings.json"
  copy_to_windows "${DOTFILES_DIR}/cursor/settings.json" "AppData/Roaming/Cursor/User/settings.json"
fi

log_step "Setup complete"
