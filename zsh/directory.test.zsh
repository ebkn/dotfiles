#!/usr/bin/env zsh
# Unit tests for the dead-cwd recovery at the top of zsh/directory.zsh.
#
# A tmux 3.8 server whose own working directory was deleted (a removed
# worktree) ignores -c: spawn_pane() skips its chdir when getcwd() fails, so
# every new pane starts in that dead directory and zsh sets PWD to '.'. The
# shell then cds to the directory tmux was asked for (#{pane_start_path}).
# The failure is silent -- the prompt shows '.' and nothing errors -- so each
# case asserts where the shell ends up, not an exit status.
#
# Each case runs a fresh `zsh -f` that sources directory.zsh, against a stub
# `tmux` that answers display-message with $STUB_START_PATH and logs its argv,
# so no tmux server is involved.
#
# Run: zsh zsh/directory.test.zsh   (exit 0 = pass)

set -u

typeset -i failures=0
typeset -g work stub_bin tmux_log module="${0:A:h}/directory.zsh"

work=$(mktemp -d)
work=${work:A}
stub_bin="$work/bin"
tmux_log="$work/tmux.log"
mkdir -p "$stub_bin" "$work/target dir"
cat >"$stub_bin/tmux" <<'STUB'
#!/bin/sh
printf '%s\n' "$*" >>"$TMUX_LOG"
case "$1" in
  display-message) printf '%s\n' "$STUB_START_PATH" ;;
esac
STUB
chmod +x "$stub_bin/tmux"
trap '/bin/rm -rf "$work"' EXIT

ok() { print -r -- "ok   $1"; }
no() { print -r -- "FAIL $1: $2"; (( failures++ )); }
eq() { [[ "$2" == "$3" ]] && ok "$1" || no "$1" "want=[$2] got=[$3]"; }

# Start a shell from $1 (deleted first when $2 is "dead"), source the module,
# print where it ended up. TMUX is left unset so only the recovery and the
# OSC 7 emit run; TMUX_PANE is what the recovery keys on.
run_shell() {
  local start=$1 state=$2 pane=$3 answer=${4-$work/target dir}
  : >"$tmux_log"
  mkdir -p "$start"
  (
    builtin cd -q "$start" || exit 1
    [[ $state == dead ]] && rmdir "$start"
    env -u PWD -u TMUX -u SSH_CONNECTION \
      PATH="$stub_bin:$PATH" TMUX_LOG="$tmux_log" \
      STUB_START_PATH="$answer" TMUX_PANE="$pane" \
      zsh -f -c 'source "$1" >/dev/null; print -r -- "$PWD"' zsh "$module"
  )
}

# Precondition, not a case: if a zsh started in a dead directory does not see
# PWD='.', the recovery's trigger is wrong and every case below is moot.
eq "a zsh started in a deleted directory sees PWD='.'" \
  "." "$(cd "$(mktemp -d "$work/pre.XXXX")" && rmdir "$PWD" && env -u PWD zsh -f -c 'print -r -- $PWD')"

eq 'a tmux pane in a dead directory moves to the pane start path' \
  "$work/target dir" "$(run_shell "$work/gone" dead %7)"
eq 'and asks tmux about its own pane' \
  "display-message -p -t %7 #{pane_start_path}" "$(<"$tmux_log")"

eq 'a pane in a live directory stays put' \
  "$work/alive" "$(run_shell "$work/alive" live %7)"
eq 'and costs no tmux call' "" "$(<"$tmux_log")"

eq 'outside tmux a dead directory is left alone' \
  "." "$(run_shell "$work/gone2" dead '')"
eq 'and tmux is not asked' "" "$(<"$tmux_log")"

eq 'when tmux has no start path the shell stays where it is' \
  "." "$(run_shell "$work/gone3" dead %7 '')"

(( failures == 0 )) && { print; print 'all passed'; exit 0; }
print; print "$failures failed"; exit 1
