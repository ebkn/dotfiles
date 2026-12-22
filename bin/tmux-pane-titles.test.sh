#!/usr/bin/env bash
# Tests for bin/tmux-pane-titles — the WezTerm tab label.
#
# It reads four pane options per pane and folds them into one window name. The
# whole thing is a labelling decision, so every mistake produces a plausible
# tab title rather than an error: the wrong precedence shows a directory where a
# branch was meant, a broken dedup repeats a label, and a broken strip_type
# spends tab width on "feature/". Nobody notices for weeks.
#
# Runs against a throwaway server, which is the real contract: the script's
# input is tmux pane options and its output is the window name, so a stubbed
# tmux would keep passing if tmux changed what `set-option -p` means.
#
# Requires tmux; fails rather than skips without it.
#
# Run: bash bin/tmux-pane-titles.test.sh   (exit 0 = pass)
set -uo pipefail
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/tmux-test-guard.sh" || exit 2

cd "$(dirname "$(readlink -f "$0")")/.." || exit 1

if ! command -v tmux >/dev/null 2>&1; then
  echo "tmux-pane-titles.test: tmux is required" >&2
  exit 1
fi

socket="titles-test-$$"
work=$(mktemp -d)
cleanup() {
  tmux -L "$socket" kill-server 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  shift
  for l in "$@"; do printf '  %s\n' "$l"; done
  failures=$((failures + 1))
}

mkdir -p "$work/alpha" "$work/bravo" "$work/alpha-again"

# Every pane runs `sleep`, never a shell, and that is not a detail. The shell
# these dotfiles install sources zsh/directory.zsh, whose precmd hook calls
# `tmux set-option -p @git_branch ''` whenever the pane is not in a git
# repository -- which is exactly what these temp directories are. Let a real
# shell start in the pane and it wipes the options the test just set, some
# hundreds of milliseconds later, so the assertions fail intermittently and
# look like the script ignoring pane options.
IDLE='sleep 300'
# agent-label is a stub that notes the projects it is asked about, and its
# cache a directory of this run. Exported before the server starts: run-shell
# runs the script with the server environment, not this one (bin/testing.md).
export AGENT_LABEL_CACHE="$work/cache"
export AGENT_LABEL_BIN="$work/agent-label-stub"
printf '#!/bin/sh\nprintf "%%s\\n" "$*" >>"%s"\n' "$work/label-calls" >"$AGENT_LABEL_BIN"
chmod +x "$AGENT_LABEL_BIN"
mkdir -p "$AGENT_LABEL_CACHE/project"
tmux -L "$socket" -f /dev/null new-session -d -s t -c "$work/alpha" "$IDLE"

# new_window <dir> — start a window, return its id. Each case gets its own
# window so the panes of one do not leak into the next.
#
# The id, not a name: a counter incremented here would be lost, because this
# runs inside a command substitution and so in a subshell. Every window would
# then be called the same thing, tmux permits that, and `-t <name>` silently
# resolves to the first match -- so every case would act on the first window's
# panes and the failures would look like the script ignoring pane options.
#
# The session is named exactly ('=t:'), never a bare `t`: tmux also matches a
# bare name against window names by prefix, and a new window is called "tmux"
# (its pane's process before the command execs) until automatic-rename catches
# up -- so `-t t` sometimes meant that window, an intermittent harness FAIL.
new_window() {
  tmux -L "$socket" new-window -t '=t:' -c "$1" -P -F '#{window_id}' "$IDLE"
}
add_pane() { # add_pane <target> <dir> [opt=value ...]
  local target=$1 dir=$2 pane
  shift 2
  tmux -L "$socket" split-window -t "$target" -c "$dir" "$IDLE"
  pane=$(tmux -L "$socket" list-panes -t "$target" -F '#{pane_id}' | tail -1)
  local kv
  for kv in "$@"; do
    tmux -L "$socket" set-option -p -t "$pane" "${kv%%=*}" "${kv#*=}"
  done
}
set_opts() { # set_opts <target> <pane index> <opt=value ...>
  local target=$1 idx=$2 pane kv
  shift 2
  pane=$(tmux -L "$socket" list-panes -t "$target" -F '#{pane_id}' | sed -n "$((idx + 1))p")
  for kv in "$@"; do
    tmux -L "$socket" set-option -p -t "$pane" "${kv%%=*}" "${kv#*=}"
  done
}

title_of() { # title_of <window id> — run the script there, echo the resulting name
  local target=$1
  # Read at once: run-shell without -b returns only when the script has exited,
  # and its rename-window has been applied by then (measured: a job that slept
  # 1s and renamed held run-shell for 1.1s, and the name had changed). The poll
  # this replaces slept 0.15s before its first look, on every call.
  # TMUX_PANE names the target, as a hook's shell has it: run-shell sets none,
  # and untargeted the script renames the session's active window, which is
  # the target only when it is the newest one.
  local pane
  pane=$(tmux -L "$socket" list-panes -t "$target" -F '#{pane_id}' | head -1)
  tmux -L "$socket" run-shell -t "$target" "TMUX_PANE=$pane $PWD/bin/tmux-pane-titles"
  tmux -L "$socket" display-message -p -t "$target" '#{window_name}'
}

check() {
  local desc=$1 want=$2 got=$3
  if [ "$got" = "$want" ]; then pass "$desc"; else fail "$desc" "want [$want]" "got  [$got]"; fi
}

# --- directory basenames -----------------------------------------------------

t1=$(new_window "$work/alpha")
add_pane "$t1" "$work/bravo"
check 'joins the panes directory basenames' 'alpha,bravo' "$(title_of "$t1")"

# Two panes in the same directory are one label, not two: the tab is short and a
# repeated word tells you nothing.
t2=$(new_window "$work/alpha")
add_pane "$t2" "$work/alpha"
check 'collapses panes that share a label' 'alpha' "$(title_of "$t2")"

# --- branch and worktree labels ---------------------------------------------

# The label is <project>:<session>. The project is @git_project, which
# directory.zsh publishes; with none (a shell older than that), the directory
# basename stands in, which is the project in a main checkout.
t3=$(new_window "$work/alpha")
set_opts "$t3" 0 '@git_project=proj' '@git_branch=fix/the-thing'
check 'a branch follows the project, its type dropped' 'proj:the-thing' "$(title_of "$t3")"

t4=$(new_window "$work/alpha")
set_opts "$t4" 0 '@git_project=proj' '@git_worktree=feature/big'
check 'a worktree follows the project, its type dropped' 'proj:big' "$(title_of "$t4")"

# The project, not the worktree directory: a linked worktree is named after
# its branch, which says nothing about which repository it belongs to.
mkdir -p "$work/feature-big"
t4b=$(new_window "$work/feature-big")
set_opts "$t4b" 0 '@git_project=proj' '@git_worktree=feature/big'
check 'a worktree is named by its project, not its directory' 'proj:big' "$(title_of "$t4b")"

t4c=$(new_window "$work/alpha")
set_opts "$t4c" 0 '@git_branch=fix/the-thing'
check 'with no @git_project, the directory stands in' 'alpha:the-thing' "$(title_of "$t4c")"

# On the trunk directory.zsh publishes no branch: the project alone.
t4d=$(new_window "$work/alpha")
set_opts "$t4d" 0 '@git_project=proj'
check 'no branch: the project alone' 'proj' "$(title_of "$t4d")"

# A name with no "/" has no type to drop and must survive intact.
t5=$(new_window "$work/alpha")
set_opts "$t5" 0 '@git_project=proj' '@git_branch=hotfix'
check 'a branch with no / is left alone' 'proj:hotfix' "$(title_of "$t5")"

# Only the type is dropped: everything after the first "/" is the name.
t5b=$(new_window "$work/alpha")
set_opts "$t5b" 0 '@git_project=proj' '@git_branch=feature/api/v2'
check 'only the first / segment is dropped' 'proj:api/v2' "$(title_of "$t5b")"

# Cut at 12, so one branch cannot take the tab before agent-label names it.
t5d=$(new_window "$work/alpha")
set_opts "$t5d" 0 '@git_project=proj' '@git_branch=feature/a-very-long-branch-name'
check 'a long branch is cut to 12 characters' 'proj:a-very-long-' "$(title_of "$t5d")"

# A label is data, never a format: `%` is legal in a branch name, and a label
# handed to awk's printf as the format string turns "%-o" into a conversion
# with no argument, which truncates the title or aborts awk outright.
t5c=$(new_window "$work/alpha")
set_opts "$t5c" 0 '@git_project=proj' '@git_branch=fix/50%-off'
check 'a % in a branch name is shown as written' 'proj:50%-off' "$(title_of "$t5c")"

# --- long project names ------------------------------------------------------

# Over 8 characters, a project is read from agent-label's cache, and until the
# cache has it, cut to 8 while agent-label is asked about the full name.
rm -f "$work/label-calls"
t5e=$(new_window "$work/alpha")
set_opts "$t5e" 0 '@git_project=averylongproject' '@git_branch=fix/x'
check 'an unnamed long project is cut to 8' 'averylon:x' "$(title_of "$t5e")"
for _ in $(seq 1 40); do
  [ -s "$work/label-calls" ] && break
  sleep 0.05
done
check 'agent-label is asked to shorten it' '--project averylongproject' \
  "$(cat "$work/label-calls" 2>/dev/null)"

# Exactly 8 is kept whole and asked about by nobody. The miss above is the
# event that shows a spawn would have landed by now.
rm -f "$work/label-calls"
t5h=$(new_window "$work/alpha")
set_opts "$t5h" 0 '@git_project=eightchr' '@git_branch=fix/x'
check 'a project of exactly 8 is kept whole' 'eightchr:x' "$(title_of "$t5h")"
t5i=$(new_window "$work/alpha")
set_opts "$t5i" 0 '@git_project=ninechars' '@git_branch=fix/x'
check 'a project of 9 is cut' 'ninechar:x' "$(title_of "$t5i")"
for _ in $(seq 1 40); do
  [ -s "$work/label-calls" ] && break
  sleep 0.05
done
check 'only the longer one is asked about' '--project ninechars' \
  "$(cat "$work/label-calls" 2>/dev/null)"

printf 'avl\n' >"$AGENT_LABEL_CACHE/project/averylongproject"
check 'a long project named in the cache takes that name' 'avl:x' "$(title_of "$t5e")"

# --- agent names -------------------------------------------------------------

# agent-label names a session on its pane; the name stands for the session it
# was made for, and only while that session is the one in the pane.
t5f=$(new_window "$work/alpha")
set_opts "$t5f" 0 '@git_project=proj' '@git_branch=fix/x' \
  '@claude_session_id=s1' '@agent_label_sid=s1' '@agent_short=named'
check 'an agent name replaces the branch' 'proj:named' "$(title_of "$t5f")"
set_opts "$t5f" 0 '@claude_session_id=s2'
check 'a name made for another session is ignored' 'proj:x' "$(title_of "$t5f")"

# A shell beside the agent, in its directory, is the same work: one label.
t5g=$(new_window "$work/alpha")
set_opts "$t5g" 0 '@git_project=proj' '@git_branch=fix/x' \
  '@claude_session_id=s1' '@agent_label_sid=s1' '@agent_short=named'
add_pane "$t5g" "$work/alpha" '@git_project=proj' '@git_branch=fix/x'
check 'a pane in the agent directory shares its name' 'proj:named' "$(title_of "$t5g")"

# --- precedence --------------------------------------------------------------

# ssh wins over everything: the pane is somewhere else, which is the one fact
# worth the tab width. Then worktree, then branch, then the directory.
t6=$(new_window "$work/alpha")
set_opts "$t6" 0 '@ssh_host=somehost' '@git_worktree=feature/x' '@git_branch=feature/y'
check 'ssh outranks worktree and branch' '≫' "$(title_of "$t6")"

t7=$(new_window "$work/alpha")
set_opts "$t7" 0 '@git_project=proj' '@git_worktree=feature/x' '@git_branch=feature/y'
check 'worktree outranks branch' 'proj:x' "$(title_of "$t7")"

# --- mixed -------------------------------------------------------------------

# The realistic shape: one local worktree pane and one ssh pane, in order.
t8=$(new_window "$work/alpha")
set_opts "$t8" 0 '@git_project=proj' '@git_branch=fix/local'
add_pane "$t8" "$work/bravo" '@ssh_host=remote1'
check 'mixes labels of different kinds in pane order' 'proj:local,≫' "$(title_of "$t8")"

# Several ssh panes collapse to one marker, since the host name is not shown.
t9=$(new_window "$work/alpha")
set_opts "$t9" 0 '@ssh_host=remote1'
add_pane "$t9" "$work/bravo" '@ssh_host=remote2'
check 'several ssh panes collapse to one marker' '≫' "$(title_of "$t9")"

# --- which window ------------------------------------------------------------
# Every case above runs the script through `run-shell -t` on the window that
# new_window just made current, so "the caller's window" and "the session's
# active window" were always the same one. The real callers are shells inside a
# pane, resolved through $TMUX_PANE -- and the shell running a hook is usually
# NOT in the active window (a background tab's prompt redraw, a cd in a pane you
# are not looking at). So here the caller's window is a background one.
caller=$(new_window "$work/bravo")
caller_pane=$(tmux -L "$socket" list-panes -t "$caller" -F '#{pane_id}')
# Created last, so it is the active window. -a: `-t "$caller"` names the
# caller's own index, which is taken; -a inserts after it instead of failing.
active=$(tmux -L "$socket" new-window -a -t "$caller" -c "$work/alpha" -P -F '#{window_id}' "$IDLE")
# Compared with $active, not "is not the caller": a target that failed to
# resolve prints nothing, which is not the caller either.
check 'harness: the new window, not the caller, is the active one' "$active" \
  "$(tmux -L "$socket" display-message -p -t '=t:' '#{window_id}')"
tmux -L "$socket" rename-window -t "$caller" before-caller
tmux -L "$socket" rename-window -t "$active" before-active
# Run from INSIDE the caller's pane, as the zsh hooks do: tmux resolves "the
# current window" for a command run from a pane by that pane's tty. (Setting
# TMUX_PANE from outside is not the same thing -- tmux resolved the active
# window for it.)
tmux -L "$socket" respawn-pane -k -t "$caller_pane" -c "$work/bravo" \
  "'$PWD/bin/tmux-pane-titles'; exec $IDLE"
for _ in $(seq 1 60); do
  [ "$(tmux -L "$socket" display-message -p -t "$caller" '#{window_name}')" != before-caller ] && break
  sleep 0.05
done
check "the caller's own window is named" 'bravo' \
  "$(tmux -L "$socket" display-message -p -t "$caller" '#{window_name}')"
check 'the active window is left alone' 'before-active' \
  "$(tmux -L "$socket" display-message -p -t "$active" '#{window_name}')"

# --- a label is text, never a format ----------------------------------------
# Labels come from directory and branch names, and awk's printf reads its first
# argument as a format: a directory called 100% must not break the name.
mkdir -p "$work/100%"
t11=$(new_window "$work/100%")
check 'a % in a directory name is shown as is' '100%' "$(title_of "$t11")"

if [ "$failures" -ne 0 ]; then
  printf '\n%d test(s) failed\n' "$failures"
  exit 1
fi
printf '\nall tests passed\n'
