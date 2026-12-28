# update-all: bring every package manager, plugin manager and language server on
# this machine up to date, then re-sync the dotfiles symlinks via relink.
#
# Apart from the aliases because it is the one thing in here that is run
# deliberately and occasionally rather than typed all day -- and because it is
# the list most likely to need editing.

# Warn when this Mac runs a kernel whose TCP clock stops, and has been up long
# enough for that to be near. On macOS 26.0-26.3 tcp_now stops advancing once it
# overflows, 49.7 days after boot: TIME_WAIT sockets are never reaped again, the
# ephemeral ports leak away, and days later every outbound connection fails with
# "Can't assign requested address" while ping still works. Nothing announces the
# deadline, so this does. macOS 26.4 fixed it, which is why the release is
# checked: on a fixed kernel this would be a false alarm on every run. See
# zsh/README.md.
update-all::uptime_reboot_warning() {
  [[ $OSTYPE == darwin* ]] || return 0
  # One value per line, in the order asked:
  #   25.1.0
  #   { sec = 1785885898, usec = 482779 } Wed Aug  5 08:24:58 2026
  local -a info
  info=("${(@f)$(sysctl -n kern.osrelease kern.boottime 2>/dev/null)}")
  # Darwin 25.0-25.3 is macOS 26.0-26.3. Not $OSTYPE: that is the release zsh
  # was built for, not the kernel that is running.
  [[ ${info[1]-} == 25.<0-3>.* ]] || return 0
  [[ ${info[2]-} == '{ sec = '<->,* ]] || return 0
  local -i boot=${${info[2]#*sec = }%%,*}
  # Wall-clock uptime, although the kernel counts only time awake: on a machine
  # that sleeps this is early, never late. 30 rather than something nearer 49
  # because it is only seen when update-all is run.
  local -i days=$(( ($(date +%s) - boot) / 86400 ))
  (( days >= 30 )) || return 0
  print -u2 -- "warning: up $days days, and this macOS (Darwin ${info[1]}) stops its TCP clock after 49.7 days awake."
  print -u2 -- "         Outbound connections then fail. Reboot before that, or update to macOS 26.4+ (fixed)."
}

# update-all::lazy_restore — `Lazy! restore`, holding on to the lockfile it was given.
# An install that finishes in the same nvim -- at startup, of a plugin missing
# from disk -- rewrites lazy-lock.json from what is installed before the
# restore reads it, undoing every pin bin/lazy-cooldown moved, without an
# error. So the lockfile is read first, put back if the restore changed it,
# and the change reported: the pins that passed the cooldown stay recorded,
# and the next update-all applies them. See bin/lazy-cooldown.md.
update-all::lazy_restore() {
  local lock=${XDG_CONFIG_HOME:-$HOME/.config}/nvim/lazy-lock.json want got
  local -i st=0
  # `read -d ''` always fails at the end of the file, so what it read is the
  # test: missing, unreadable and empty all leave nothing to hold on to.
  IFS= read -rd '' want 2>/dev/null < $lock
  if [[ -z $want ]]; then
    print -u2 -r -- "update-all: cannot read $lock; Lazy! restore not run"
    return 1
  fi
  nvim --headless '+Lazy! restore' +qa || st=$?
  IFS= read -rd '' got 2>/dev/null < $lock
  if [[ $got != $want ]]; then
    if print -rn -- $want > $lock; then
      print -u2 -r -- "update-all: Lazy! restore did not follow lazy-lock.json (a plugin that failed to install?); the lockfile is put back"
    else
      print -u2 -r -- "update-all: Lazy! restore did not follow lazy-lock.json, and it cannot be put back: compare it with git"
    fi
    return 1
  fi
  return st
}

# update-all::is_wsl [version-file] — whether this is WSL. The same test as
# bin/init/common.sh:is_wsl, in zsh builtins, so a run under update.test.zsh's
# empty $path detects WSL as a real run does.
# WSL_DISTRO_NAME alone is not enough: only wsl.exe sets it (zsh/ssh-agent.zsh).
update-all::is_wsl() {
  [[ -n ${WSL_DISTRO_NAME-} ]] && return 0
  local f=${1:-/proc/version} v
  [[ -r $f ]] || return 1
  v=$(<$f)
  [[ ${(L)v} == *microsoft* ]]
}

# Every tool here is named bare, never by absolute path. update.test.zsh runs
# this whole function with an empty $path, which turns each line into "command
# not found" so it reaches the warning at the end without touching the machine;
# a line written as /opt/homebrew/bin/brew would really upgrade the machine the
# test runs on.
update-all() {
  # The pin steps that failed, named again at the end: their own lines scroll
  # away under brew, go and npm. Not "the pins stayed": a failed restore leaves
  # the moved pins in the lockfile, and only the checkout behind.
  local -a failed=()
  brew upgrade
  brew upgrade --cask
  # Drop formulae that came in as a dependency and that nothing installed
  # needs any more, now instead of at Homebrew's next cleanup of its own: an
  # upgrade above can stop needing one. This adds little. `brew uninstall` and
  # `brew cleanup` already autoremove unless HOMEBREW_NO_AUTOREMOVE is set
  # (cmd/uninstall.rb, cleanup.rb), which nothing here sets. So it adds no
  # risk either: a formula used directly but first pulled in as a dependency
  # already goes with its dependent. A line in brewfiles/ keeps such a formula
  # only once `brew bundle install` has run with that line: bundle marks its
  # formulae installed on request, and nothing here runs bundle.
  # `brew tab --installed-on-request <formula>` marks one by hand.
  brew autoremove
  # Move the pins in zsh/plugin.zsh to release tags that have been on their
  # default branch for 7 days (bin/zinit-cooldown.md), then let zinit follow:
  # it moves a plugin only as far as its ver pin, and zinit itself moves to
  # _zinit_pin at the next shell start. A cooldown failure holds the pins it
  # could not decide, so the update after it is still safe to run.
  zinit-cooldown || failed+=(zinit-cooldown)
  zinit update --all
  nvim --headless +'CocUpdate' +qa
  nvim --headless +'TSUpdate' +qa
  # Move each commit in vim/nvim/lazy-lock.json forward to its lockfile
  # branch's tip of 7 days ago -- a branch tip, not a tag -- then let lazy.nvim
  # follow it. Not `Lazy! sync`: its update ignores the lockfile, checks out
  # every branch tip as pushed, and writes those into the lockfile. The
  # restore runs alone in an nvim after the rewrite, because a clean or an
  # install that finishes before it in the same nvim rewrites the lockfile
  # from what is installed; so the clean, and any install at startup, go in
  # an nvim before. update-all::lazy_restore guards the install that can still happen.
  # See bin/lazy-cooldown.md.
  nvim --headless '+Lazy! clean' +qa
  lazy-cooldown || failed+=(lazy-cooldown)
  update-all::lazy_restore || failed+=('Lazy! restore')
  # Move the versions in bin/go-tools.txt to releases whose commit has been on
  # their branch for 7 days, then install exactly those -- never @latest,
  # which builds and runs a release the minute it is published. The install
  # runs whether or not the cooldown decided every module: what it held stays
  # at the version already vetted. See bin/go-cooldown.md.
  # Not tailscale on WSL, as bin/init/wsl.sh: WSL2 uses the Windows app, and a
  # Linux tailscale on $PATH shadows tailscale.exe with no tailscaled behind it.
  local -a go_except=()
  update-all::is_wsl && go_except=(--except tailscale.com)
  go-cooldown || failed+=(go-cooldown)
  go-tools-install $go_except || failed+=(go-tools-install)
  # Check the tmux plugins out at the commits in bin/tmux-plugins.txt. tpm
  # cannot pin one, and its update is a `git pull` to the tip; this is how a
  # moved pin reaches a machine. See bin/tmux-plugins-install.md.
  tmux-plugins-install || failed+=(tmux-plugins-install)
  # Install scripts stay off (~/.npmrc ignore-scripts=true), here as for any
  # install: a script runs with this user's rights, for every package in each
  # tree, and none of these needs one (zsh/README.md). Keep in sync with
  # bin/init/{macos,ubuntu,wsl}.sh.
  npm update --location=global
  npm i -g diagnostic-languageserver
  npm i -g dockerfile-language-server-nodejs
  npm i -g markdownlint-cli
  npm i -g textlint
  npm i -g git-delete-squashed
  npm i -g yarn
  npm i -g @openai/codex
  # Audit the cwd project for known vulnerabilities (skipped outside projects).
  if [ -f package-lock.json ]; then
    npm audit || true
  fi
  # To the release bin/init/pins.sh names, not the newest: a bare `components
  # update` installs whatever was published that minute. Read in a subshell,
  # so the pins do not leak into this shell.
  gcloud components update --quiet \
    --version="$(source "$DOTFILES/bin/init/pins.sh"; print -r -- "$GCLOUD_VERSION")" \
    || failed+=('gcloud components update')
  # After all package updates, re-sync dotfiles symlinks so links added to the
  # repo since this machine was provisioned get created (reports drift, then
  # asks before changing anything). See bin/relink.
  if command -v relink >/dev/null 2>&1; then
    relink
  fi
  if (( ${#failed} )); then
    print -u2 -r -- "update-all: ${(j:, :)failed} failed; their own lines are above."
  fi
  # Last, so it is what is left on screen -- and so that when the clock has
  # already stopped, it explains the network failures scrolled past above.
  update-all::uptime_reboot_warning
}
