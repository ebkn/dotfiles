#!/usr/bin/env bash
# Tests for .tmux.conf itself, and for the link between it and bin/tmux-cheatsheet.
#
# Nothing here checks behaviour that a person would notice quickly. It checks
# the three ways this config breaks *quietly*:
#
#   1. A syntax error or an unknown option. tmux reports it once, on the client
#      that loads the config, and then carries on with everything after the bad
#      line unapplied. Nobody re-reads the config on a working machine, so the
#      first symptom is a key that stopped working weeks later.
#   2. A `bind` that lost its `-N` note. `tmux list-keys -N` only lists keys
#      that carry one, so bin/tmux-cheatsheet simply does not show it. The
#      binding still works; it just becomes undiscoverable, which is the exact
#      failure the cheatsheet exists to prevent.
#   3. The cheatsheet rendering nothing, or dropping a group. Its own failure
#      modes (an awk subscript slip, a width misread) print an empty or short
#      page and exit 0.
#
# Runs against a throwaway server (-L, its own socket) so it cannot touch the
# real one. Requires tmux and fails rather than skips without it.
#
# Run: bash bin/tmux-conf.test.sh   (exit 0 = pass)
set -uo pipefail
# A tmux suite: container or CI only (see bin/tmux-test-guard.sh).
# shellcheck source=bin/tmux-test-guard.sh
. "$(dirname "$0")/tmux-test-guard.sh" || exit 2

cd "$(dirname "$(readlink -f "$0")")/.." || exit 1

if ! command -v tmux >/dev/null 2>&1; then
  echo "tmux-conf.test: tmux is required" >&2
  exit 1
fi

socket="conf-test-$$"
work=$(mktemp -d)
cleanup() {
  tmux -L "$socket-outer" kill-server 2>/dev/null
  tmux -L "$socket-popup" kill-server 2>/dev/null
  tmux -L "$socket" kill-server 2>/dev/null
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
fail() {
  printf 'FAIL %s\n' "$1"
  shift
  [ $# -gt 0 ] && printf '  %s\n' "$@"
  failures=$((failures + 1))
}
pass() { printf 'ok   %s\n' "$1"; }

# --- 1. the config loads cleanly --------------------------------------------

# The obvious form of this check does not work. `tmux -f ./.tmux.conf
# new-session -d` swallows config errors completely -- exit 0, empty stderr,
# and nothing in `show-messages` -- verified here by feeding it a config
# containing both an unknown option and a `bind` with no arguments. That is the
# same silence a person gets on a real machine, which is why a broken line can
# sit in this file unnoticed.
#
# `source-file` is the form that reports: it prints "<file>:<line>: <error>" on
# stderr AND exits non-zero. So the server starts empty and the config is
# sourced into it, which also leaves it loaded for the checks below.
#
# A FIXTURE $HOME, because the config's last two lines reach into the real one
# and both of them make this case lie:
#
#   run '~/.tmux/plugins/tpm/tpm'
#   run-shell 'f="$HOME/.tmux/plugins/tmux-fzf-url/fzf-url.sh"; ... sed -i ...'
#
# Without the plugin manager installed, tpm exits 127 and `source-file` reports
# that on stderr -- so a perfectly well-formed config fails this case on every
# machine that is not the developer's, which is what turned CI red. Excusing the
# line in the captured stderr was the alternative, and it would have loosened
# "stderr must be empty" for everything else too; that strictness is the entire
# reason source-file is used here rather than `new-session -f`.
#
# The second line is the better argument: on a machine where that plugin IS
# installed, this test rewrites it in place with `sed -i`. A fixture $HOME
# reproduces the precondition and takes the test out of the real one at the same
# time.
#
# Exported before the server starts: tmux expands `~` and `$HOME` from the
# SERVER's environment, not from the client that sources the file.
mkdir -p "$work/home/.tmux/plugins/tpm"
printf '#!/bin/sh\nexit 0\n' >"$work/home/.tmux/plugins/tpm/tpm"
chmod +x "$work/home/.tmux/plugins/tpm/tpm"
export HOME="$work/home"

tmux -L "$socket" -f /dev/null new-session -d
load_err=$(tmux -L "$socket" source-file ./.tmux.conf 2>&1)
load_rc=$?
if [ "$load_rc" -ne 0 ] || [ -n "$load_err" ]; then
  fail ".tmux.conf loads without errors" "exit $load_rc" "$load_err"
else
  pass ".tmux.conf loads without errors"
fi

# --- 2. every prefix binding carries a note ---------------------------------

# Checked against the file rather than the server because the file is what
# someone edits. `-n` binds live in the root table, which neither the cheatsheet
# nor `list-keys -T prefix` shows, so a note there would have no reader.
unnoted=$(grep -nE '^[[:space:]]*(bind|bind-key)[[:space:]]' .tmux.conf |
  grep -v -- ' -n ' |
  grep -v -- ' -N ')
if [ -n "$unnoted" ]; then
  fail "every non-root binding in .tmux.conf has -N" \
    "these are invisible to bin/tmux-cheatsheet:" "$unnoted"
else
  pass "every non-root binding in .tmux.conf has -N"
fi

# Popups are exempt from d's guard: there d closes a popup, which is what it
# looks like it does. Checked as the FIRST branch, because the guard's own cases
# below never run in a popup -- with the branches swapped, every ordinary pane
# would detach at once and only popups would ask. `list-keys -T prefix d`
# returns nothing on 3.7 -- the key argument is not honoured there -- so the
# whole table is listed and the row picked out. The note sits between the table
# and the key, hence the optional group.
d_binding=$(tmux -L "$socket" list-keys -T prefix 2>/dev/null |
  grep -E '^bind-key +(-N "[^"]*" +)?-T prefix +d ' | head -1)
case "$d_binding" in
  *'if-shell -F "#{E:@in_popup}" detach-client '*)
    pass "prefix + d detaches a popup without asking"
    ;;
  *) fail "prefix + d detaches a popup without asking" "got: ${d_binding:-<unbound>}" ;;
esac

# --- 2b. local d/q/F12 ask which machine you meant, in an ssh pane ----------

# In an ssh pane, d / q / F12 act on THIS tmux, not the remote one, and each of
# them ends the ssh session or drops the local client -- a re-login to undo. So
# there they open a menu naming the host instead of a generic y/n, which is easy
# to answer on reflex because it reads the same everywhere.
#
# Asserted on a rendered menu, not on the binding text: what matters is what
# shows up and what each item does, and display-menu drops an item whose name
# expands empty -- the mechanism that hides "remote" on a plain ssh pane -- only
# at draw time. A menu needs a real client, so one is attached from a pane of a
# second, config-free server: keys sent to that pane reach our server as typed,
# and the menu is drawn into it where capture-pane can read it.
#
# The guarded pane runs cat -v with flow control off, so the keys a "remote"
# item sends arrive visibly (^Q would otherwise be eaten as XON) -- standing in
# for the nested tmux that would receive them over ssh.
outer="tmux -L $socket-outer"
probe_cmd="sh -c 'stty -ixon; exec cat -v'"
# By id, not index: the config sets pane-base-index, so `.0` names no pane.
ssh_pane=$(tmux -L "$socket" new-session -d -P -F '#{pane_id}' -s guard -x 100 -y 30 "$probe_cmd")
tmux -L "$socket" set-option -p -t guard: @ssh_host devbox
tmux -L "$socket" set-option -p -t guard: @ssh_my_machine 1
$outer -f /dev/null new-session -d -x 100 -y 30 "env -u TMUX tmux -L $socket attach -t guard"

# Polls: menus and prompts are drawn asynchronously. screen_has is the client's
# view (menus are overlays, not pane content); pane_has is the guarded pane's.
screen_has() {
  local _
  for _ in $(seq 100); do
    grep -qF -- "$1" <<<"$($outer capture-pane -p 2>/dev/null)" && return 0
    sleep 0.05
  done
  return 1
}
screen_lacks() {
  local _
  for _ in $(seq 100); do
    grep -qF -- "$1" <<<"$($outer capture-pane -p 2>/dev/null)" || return 0
    sleep 0.05
  done
  return 1
}
pane_has() {
  local _
  for _ in $(seq 100); do
    grep -qF -- "$2" <<<"$(tmux -L "$socket" capture-pane -p -t "$1" 2>/dev/null)" && return 0
    sleep 0.05
  done
  return 1
}
clients() { tmux -L "$socket" list-clients 2>/dev/null | wc -l | tr -d ' '; }
screen() { $outer capture-pane -p 2>/dev/null; }

if screen_has 'SSH: devbox'; then
  pass "a client attaches for the guard cases"
else
  fail "a client attaches for the guard cases" "$(screen)"
fi

# prefix + g, pressed rather than read off the binding: what has to hold is
# that run-shell expands #{pane_current_path} and #{pane_tty} for the script
# (bin/tmux-open-github.md), and binding text cannot show that. In a myssh
# pane the repo is the remote's, so the chord goes down instead.
$outer send-keys C-q g
if pane_has guard: '^Qg'; then
  pass "prefix + g in a myssh pane is passed to the remote"
else
  fail "prefix + g in a myssh pane is passed to the remote" "$(tmux -L "$socket" capture-pane -p -t guard:)"
fi
mkdir -p "$HOME/.local/bin"
cat >"$HOME/.local/bin/tmux-open-github" <<EOF
#!/bin/sh
printf '%s|%s' "\$2" "\$1" >"$work/g.out"
EOF
chmod +x "$HOME/.local/bin/tmux-open-github"
# A local pane in a directory with a space, the case #{q:...} exists for. A
# window of its own, killed after, so the ssh pane the cases below drive stays
# as it was.
mkdir -p "$work/a repo"
g_pane=$(tmux -L "$socket" new-window -P -F '#{pane_id}' -t guard: -c "$work/a repo" "$probe_cmd")
g_want=$(tmux -L "$socket" display-message -p -t "$g_pane" '#{pane_current_path}|#{pane_tty}')
$outer send-keys C-q g
for _ in $(seq 100); do
  [ -s "$work/g.out" ] && break
  sleep 0.05
done
g_got=$(cat "$work/g.out" 2>/dev/null || :)
if [ -n "$g_want" ] && [ "$g_got" = "$g_want" ]; then
  pass "prefix + g elsewhere runs tmux-open-github in the pane's directory, given its tty"
else
  fail "prefix + g elsewhere runs tmux-open-github in the pane's directory, given its tty" \
    "want: $g_want" "got: ${g_got:-<not run>}"
fi
tmux -L "$socket" kill-pane -t "$g_pane"
rm -f "$HOME/.local/bin/tmux-open-github"

# d in a myssh pane: the host is named, and both machines are offered.
$outer send-keys C-q d
if screen_has 'this pane is ssh to devbox' &&
  screen_has 'detach on devbox (remote)' &&
  screen_has 'detach the LOCAL client'; then
  pass "prefix + d in a myssh pane opens a menu naming the host"
else
  fail "prefix + d in a myssh pane opens a menu naming the host" "$(screen)"
fi
# "remote" passes the chord down, and must not detach here.
$outer send-keys r
if pane_has guard: '^Qd' && screen_lacks 'this pane is ssh to' && [ "$(clients)" = 1 ]; then
  pass "the remote item sends C-q d to the pane and keeps this client"
else
  fail "the remote item sends C-q d to the pane and keeps this client" \
    "clients: $(clients)" "$(tmux -L "$socket" capture-pane -p -t guard:)"
fi

# On a plain ssh pane there is no nested tmux to send it to, so no remote item.
tmux -L "$socket" set-option -p -u -t guard: @ssh_my_machine
$outer send-keys C-q d
menu_seen=0
screen_has 'detach the LOCAL client' && menu_seen=1
if [ "$menu_seen" = 1 ] && ! grep -qF '(remote)' <<<"$(screen)"; then
  pass "prefix + d in a plain ssh pane offers no remote item"
else
  fail "prefix + d in a plain ssh pane offers no remote item" "$(screen)"
fi
$outer send-keys c
# Gated on the menu having been up, or this passes with no menu at all.
if [ "$menu_seen" = 1 ] && screen_lacks 'detach the LOCAL client' && [ "$(clients)" = 1 ]; then
  pass "cancel closes the menu and detaches nothing"
else
  fail "cancel closes the menu and detaches nothing" "clients: $(clients)" "$(screen)"
fi
tmux -L "$socket" set-option -p -t guard: @ssh_my_machine 1

# q: same menu shape; "remote" sends C-q q down.
$outer send-keys C-q q
if screen_has 'kill the pane on devbox (remote)' && screen_has 'kill this LOCAL pane'; then
  pass "prefix + q in a myssh pane opens a menu naming the host"
else
  fail "prefix + q in a myssh pane opens a menu naming the host" "$(screen)"
fi
$outer send-keys r
if pane_has guard: '^Qq' && tmux -L "$socket" has-session -t guard 2>/dev/null; then
  pass "the remote item sends C-q q to the pane and keeps it"
else
  fail "the remote item sends C-q q to the pane and keeps it" "$(tmux -L "$socket" capture-pane -p -t guard:)"
fi
# Each binding carries its own copy of the cancel item, and a broken one in q
# would kill the very pane the menu exists to protect.
pane_alive() { grep -qxF "$1" <<<"$(tmux -L "$socket" list-panes -a -F '#{pane_id}' 2>/dev/null)"; }
$outer send-keys C-q q
menu_seen=0
screen_has 'kill this LOCAL pane' && menu_seen=1
$outer send-keys c
if [ "$menu_seen" = 1 ] && screen_lacks 'kill this LOCAL pane' && pane_alive "$ssh_pane"; then
  pass "cancel on q's menu keeps the ssh pane"
else
  fail "cancel on q's menu keeps the ssh pane" "$(screen)"
fi

# F12 (Cmd+W): a root key, and it kills the WINDOW, so it guards when any pane
# in the window is ssh -- including one that is not the active pane.
$outer send-keys F12
if screen_has 'close the window on devbox (remote)' && screen_has 'close this LOCAL window'; then
  pass "F12 in a myssh window opens a menu naming the host"
else
  fail "F12 in a myssh window opens a menu naming the host" "$(screen)"
fi
$outer send-keys r
if pane_has guard: '^[[24~' && tmux -L "$socket" has-session -t guard 2>/dev/null; then
  pass "the remote item sends F12 to the pane and keeps the window"
else
  fail "the remote item sends F12 to the pane and keeps the window" "$(tmux -L "$socket" capture-pane -p -t guard:)"
fi
# v/s in a myssh pane could mean either tmux, so they ask with the same menu
# shape as d/q. "remote" sends the chord down and splits nothing here; cancel
# does neither.
panes() { tmux -L "$socket" display-message -p -t guard: '#{window_panes}'; }
$outer send-keys C-q v
menu_seen=0
if screen_has 'split on devbox (remote)' && screen_has 'split this LOCAL pane'; then
  menu_seen=1
  pass "prefix + v in a myssh pane opens a menu naming the host"
else
  fail "prefix + v in a myssh pane opens a menu naming the host" "$(screen)"
fi
$outer send-keys r
# Gated on the menu: a v forwarded with no menu also puts ^Qv in the pane.
if [ "$menu_seen" = 1 ] && pane_has guard: '^Qv' && [ "$(panes)" = 1 ]; then
  pass "the remote item of v sends C-q v and splits nothing locally"
else
  fail "the remote item of v sends C-q v and splits nothing locally" \
    "panes: $(panes)" "$(tmux -L "$socket" capture-pane -p -t guard:)"
fi
$outer send-keys C-q s
menu_seen=0
screen_has 'split this LOCAL pane' && menu_seen=1
$outer send-keys c
if [ "$menu_seen" = 1 ] && screen_lacks 'split this LOCAL pane' && [ "$(panes)" = 1 ] &&
  ! grep -qF '^Qs' <<<"$(tmux -L "$socket" capture-pane -p -t guard:)"; then
  pass "cancel on s's menu splits nothing on either side"
else
  fail "cancel on s's menu splits nothing on either side" "panes: $(panes)" "$(screen)"
fi

# Focus and resize are not ambiguous the same way: a window that is nothing but
# one myssh pane has no local panes to move between or resize, so those chords
# go straight to the remote. Checked by effect: the chord arrives in the pane
# and the local window still has one pane.
for k in h j k l H J K L; do
  $outer send-keys C-q "$k"
  if pane_has guard: "^Q$k" && [ "$(panes)" = 1 ]; then
    pass "prefix + $k in a window of one myssh pane goes to the remote"
  else
    fail "prefix + $k in a window of one myssh pane goes to the remote" \
      "panes: $(panes)" "$(tmux -L "$socket" capture-pane -p -t guard:)"
  fi
done
plain_pane=$(tmux -L "$socket" split-window -P -F '#{pane_id}' -t guard: "$probe_cmd")
$outer send-keys F12
menu_seen=0
screen_has 'close this LOCAL window' && menu_seen=1
if [ "$menu_seen" = 1 ] && ! grep -qF '(remote)' <<<"$(screen)"; then
  pass "F12 guards a window whose ssh pane is not the active one"
else
  fail "F12 guards a window whose ssh pane is not the active one" "$(screen)"
fi
# Cancel keeps the whole window, both panes of it -- F12 kills windows.
$outer send-keys c
if [ "$menu_seen" = 1 ] && screen_lacks 'close this LOCAL window' &&
  pane_alive "$ssh_pane" && pane_alive "$plain_pane"; then
  pass "cancel on F12's menu keeps the window"
else
  fail "cancel on F12's menu keeps the window" "$(tmux -L "$socket" list-panes -t guard: 2>&1)"
fi

# With a second local pane the pane keys are local again, even from the myssh
# pane: there is now a local layout they mean something in. The split was
# -v, so the ssh pane is above the plain one.
# The loop above already put one ^Qj in that pane, so a forwarded chord shows
# as a second one.
qj_count() { tmux -L "$socket" capture-pane -p -t "$ssh_pane" | grep -oF '^Qj' | wc -l | tr -d ' '; }
tmux -L "$socket" select-pane -t "$ssh_pane"
qj_before=$(qj_count)
$outer send-keys C-q j
for _ in $(seq 100); do
  [ "$(tmux -L "$socket" display-message -p -t guard: '#{pane_id}')" = "$plain_pane" ] && break
  sleep 0.05
done
if [ "$(tmux -L "$socket" display-message -p -t guard: '#{pane_id}')" = "$plain_pane" ] &&
  [ "$(qj_count)" = "$qj_before" ]; then
  pass "prefix + j with a second local pane moves focus locally"
else
  fail "prefix + j with a second local pane moves focus locally" \
    "active: $(tmux -L "$socket" display-message -p -t guard: '#{pane_id}')"
fi

# Every focus and resize key still acts outside a popup. Each now sits inside
# the popup guard's else block, so a brace or quote lost in one of them would
# only show as a key that does nothing. Four panes tiled make a 2x2 grid, so
# every pane has a neighbour on two sides and an edge on the other two.
tl=$(tmux -L "$socket" new-session -d -P -F '#{pane_id}' -s local_panes -x 100 -y 30 "$probe_cmd")
for _ in 1 2 3; do tmux -L "$socket" split-window -t "$tl" "$probe_cmd"; done
tmux -L "$socket" switch-client -t '=local_panes'
local_state() { tmux -L "$socket" display-message -p -t local_panes: '#{pane_id} #{window_layout}'; }
active_pane() { tmux -L "$socket" display-message -p -t local_panes: '#{pane_id}'; }
# The pane in the given corner of the grid, as "<top|bottom> <left|right>".
grid_pane() {
  tmux -L "$socket" list-panes -t local_panes: -F "#{pane_at_$1}#{pane_at_$2} #{pane_id}" |
    awk '$1 == "11" { print $2; exit }'
}
state_moves() {
  local _
  for _ in $(seq 100); do
    [ "$(local_state)" != "$1" ] && return 0
    sleep 0.05
  done
  return 1
}
active_is() {
  local _
  for _ in $(seq 100); do
    [ "$(active_pane)" = "$1" ] && return 0
    sleep 0.05
  done
  return 1
}
tmux -L "$socket" select-layout -t local_panes: tiled >/dev/null
tl=$(grid_pane top left)
tr=$(grid_pane top right)
bl=$(grid_pane bottom left)
br=$(grid_pane bottom right)

# Focus does not wrap: at the window's edge the key does nothing, rather than
# jumping to the far side. "Nothing happened" cannot be waited for, so each
# edge key is followed by a key along the other axis, from a side that has a
# neighbour: it moves either way, and where it lands tells whether the first
# key wrapped. E.g. from top-left, h then j lands bottom-left; had h wrapped to
# top-right, j would land bottom-right.
for c in "h $tl j $bl" "k $tl l $tr" "j $br h $bl" "l $br k $tr"; do
  read -r edge_key start probe_key want <<<"$c"
  tmux -L "$socket" select-pane -t "$start"
  $outer send-keys C-q "$edge_key" C-q "$probe_key"
  if [ -n "$want" ] && active_is "$want"; then
    pass "prefix + $edge_key at the window's edge stays put"
  else
    fail "prefix + $edge_key at the window's edge stays put" "active: $(active_pane), want $want"
  fi
done

# h and k start bottom-right, the rest top-left: each from a pane with a
# neighbour on its side.
for k in h j k l H J K L; do
  case $k in
    h | k) tmux -L "$socket" select-pane -t "$br" ;;
    *) tmux -L "$socket" select-pane -t "$tl" ;;
  esac
  tmux -L "$socket" select-layout -t local_panes: tiled >/dev/null
  before=$(local_state)
  $outer send-keys C-q "$k"
  if state_moves "$before"; then
    pass "prefix + $k acts on a local window outside a popup"
  else
    fail "prefix + $k acts on a local window outside a popup" "state: $(local_state)"
  fi
done
# L is a -r key: the client is still in its repeat window, where the next
# case's C-q would be read as a prefix-table key. Enter is bound in no table, so it
# ends the repeat and only reaches cat -v.
$outer send-keys Enter
tmux -L "$socket" switch-client -t '=guard'
tmux -L "$socket" kill-session -t local_panes

# The split menu does not depend on the pane count: with a second local pane
# the myssh pane is still ambiguous. Its LOCAL item splits here.
tmux -L "$socket" select-pane -t "$ssh_pane"
$outer send-keys C-q v
menu_seen=0
screen_has 'split this LOCAL pane' && menu_seen=1
$outer send-keys l
for _ in $(seq 100); do
  [ "$(panes)" = 3 ] && break
  sleep 0.05
done
if [ "$menu_seen" = 1 ] && [ "$(panes)" = 3 ]; then
  pass "the LOCAL item of v splits the myssh pane locally"
else
  fail "the LOCAL item of v splits the myssh pane locally" "panes: $(panes)" "$(screen)"
fi
# The split took focus; drop it so the window is back to ssh + plain.
tmux -L "$socket" kill-pane -t guard:

# The LOCAL items still do what the keys always did. The split left the plain
# pane active, so the ssh pane is selected first; killing it leaves the plain
# one for the unguarded cases after.
tmux -L "$socket" select-pane -t "$ssh_pane"
$outer send-keys C-q q
screen_has 'kill this LOCAL pane' >/dev/null
$outer send-keys l
for _ in $(seq 100); do
  grep -qxF "$ssh_pane" <<<"$(tmux -L "$socket" list-panes -t guard: -F '#{pane_id}' 2>/dev/null)" || break
  sleep 0.05
done
if ! grep -qxF "$ssh_pane" <<<"$(tmux -L "$socket" list-panes -t guard: -F '#{pane_id}' 2>/dev/null)" &&
  tmux -L "$socket" has-session -t guard 2>/dev/null; then
  pass "the LOCAL item of q kills the ssh pane"
else
  fail "the LOCAL item of q kills the ssh pane" "$(tmux -L "$socket" list-panes -t guard: 2>&1)"
fi

# Outside an ssh pane nothing changes: d and q keep their y/n prompts.
$outer send-keys C-q d
if screen_has 'detach this client? (y/n)'; then
  pass "prefix + d in a local pane keeps its y/n prompt"
else
  fail "prefix + d in a local pane keeps its y/n prompt" "$(screen)"
fi
$outer send-keys n
$outer send-keys C-q q
if screen_has 'kill-pane? (y/n)'; then
  pass "prefix + q in a local pane keeps its y/n prompt"
else
  fail "prefix + q in a local pane keeps its y/n prompt" "$(screen)"
fi
$outer send-keys n
# And v splits at once, with no menu, outside a myssh pane.
$outer send-keys C-q v
for _ in $(seq 100); do
  [ "$(panes)" = 2 ] && break
  sleep 0.05
done
if [ "$(panes)" = 2 ] && ! grep -qF 'LOCAL tmux' <<<"$(screen)"; then
  pass "prefix + v in a local pane splits without asking"
else
  fail "prefix + v in a local pane splits without asking" "panes: $(panes)" "$(screen)"
fi
tmux -L "$socket" kill-pane -t guard:

# F12's LOCAL item is the most deeply quoted command here -- run-shell inside a
# menu item inside a brace block -- and a quote lost there makes it do nothing,
# silently. A second window keeps the session (and the client) alive after.
window_gone() {
  local _
  for _ in $(seq 100); do
    grep -qxF "$1" <<<"$(tmux -L "$socket" list-windows -a -F '#{window_id}' 2>/dev/null)" || return 0
    sleep 0.05
  done
  return 1
}
ssh_window=$(tmux -L "$socket" new-window -P -F '#{window_id}' -t guard: "$probe_cmd")
tmux -L "$socket" set-option -p -t "$ssh_window" @ssh_host devbox
$outer send-keys F12
menu_seen=0
screen_has 'close this LOCAL window' && menu_seen=1
$outer send-keys l
if [ "$menu_seen" = 1 ] && window_gone "$ssh_window"; then
  pass "the LOCAL item of F12 closes the window"
else
  fail "the LOCAL item of F12 closes the window" "$(tmux -L "$socket" list-windows -t guard: 2>&1)"
fi
# And a window with no ssh pane closes on F12 with no menu, as it always did.
# Gated on the window having existed and the client surviving it: with an
# empty id window_gone holds trivially, and a dead client shows no menu either.
plain_window=$(tmux -L "$socket" new-window -P -F '#{window_id}' -t guard: "$probe_cmd")
$outer send-keys F12
if [ -n "$plain_window" ] && window_gone "$plain_window" &&
  [ "$(clients)" = 1 ] && ! grep -qF 'LOCAL tmux' <<<"$(screen)"; then
  pass "F12 in a window with no ssh pane closes it without asking"
else
  fail "F12 in a window with no ssh pane closes it without asking" "$(screen)"
fi

# Inside a popup (tig, the shell, fzf-nvim, an agent view) the pane keys
# refuse: a popup is one pane, and in an agent view the window is the real
# tab's, so a split or kill there lands on the tab behind it. Pressed for real
# in a popup-named session holding three panes -- made from the CLI, since the
# keys under test cannot -- so every refusal has something it could have done:
# a split adds a third pane, a focus key moves the active one, a resize changes
# the layout, q asks to kill. The panes are top-left, below it, and right, full
# height. Focus stops at the window's edge, so each focus key starts from a
# pane with a neighbour on its side, or an unguarded one would also leave the
# state alone.
popup_pane=$(tmux -L "$socket" new-session -d -P -F '#{pane_id}' -s _popup_panes -x 100 -y 30 "$probe_cmd")
popup_right=$(tmux -L "$socket" split-window -h -P -F '#{pane_id}' -t "$popup_pane" "$probe_cmd")
popup_below=$(tmux -L "$socket" split-window -v -P -F '#{pane_id}' -t "$popup_pane" "$probe_cmd")
tmux -L "$socket" switch-client -t '=_popup_panes'
popup_state() {
  tmux -L "$socket" display-message -p -t _popup_panes: '#{window_panes} #{pane_id} #{window_layout}'
}
refusal='no panes in a popup'
for k in v s h j k l H J K L q; do
  case $k in
    h) tmux -L "$socket" select-pane -t "$popup_right" ;;
    k) tmux -L "$socket" select-pane -t "$popup_below" ;;
    *) tmux -L "$socket" select-pane -t "$popup_pane" ;;
  esac
  before=$(popup_state)
  $outer send-keys C-q "$k"
  if screen_has "$refusal" && [ "$(popup_state)" = "$before" ] && screen_lacks 'kill-pane?'; then
    pass "prefix + $k refuses inside a popup"
  else
    fail "prefix + $k refuses inside a popup" "before: $before" "after:  $(popup_state)" "$(screen)"
  fi
  # Any key clears a status message; Enter only reaches cat -v. Not Escape:
  # within escape-time it fuses with the next C-q into M-C-q. Waited for, so
  # the next key's check cannot read this one's message.
  $outer send-keys Enter
  screen_lacks "$refusal" >/dev/null
done

# The guard comes before the ssh branches, not inside them. An agent view shows
# the real tab's window, which may be one myssh pane; there v/s would otherwise
# open the LOCAL/remote menu, and h..L and q would send C-q down to the remote
# tmux. One myssh pane makes @remote_panes true, the case that forwards.
ssh_popup=$(tmux -L "$socket" new-session -d -P -F '#{pane_id}' -s _popup_ssh -x 100 -y 30 "$probe_cmd")
tmux -L "$socket" set-option -p -t "$ssh_popup" @ssh_host devbox
tmux -L "$socket" set-option -p -t "$ssh_popup" @ssh_my_machine 1
tmux -L "$socket" switch-client -t '=_popup_ssh'
for k in v h q; do
  $outer send-keys C-q "$k"
  if screen_has "$refusal" && ! grep -qF 'LOCAL tmux' <<<"$(screen)" &&
    ! grep -qF '^Q' <<<"$(tmux -L "$socket" capture-pane -p -t "$ssh_popup")"; then
    pass "prefix + $k refuses in a popup showing a myssh pane, before asking or forwarding"
  else
    fail "prefix + $k refuses in a popup showing a myssh pane, before asking or forwarding" \
      "$(screen)" "pane: $(tmux -L "$socket" capture-pane -p -t "$ssh_popup")"
  fi
  $outer send-keys Enter
  screen_lacks "$refusal" >/dev/null
done
tmux -L "$socket" switch-client -t '=guard'
tmux -L "$socket" kill-session -t _popup_panes
tmux -L "$socket" kill-session -t _popup_ssh

# Last, because it ends the client: the LOCAL item of d detaches.
tmux -L "$socket" set-option -p -t guard: @ssh_host devbox
$outer send-keys C-q d
menu_seen=0
screen_has 'detach the LOCAL client' && menu_seen=1
$outer send-keys l
for _ in $(seq 100); do
  [ "$(clients)" = 0 ] && break
  sleep 0.05
done
# Gated on the menu: with none, a client that died for any other reason passes.
if [ "$menu_seen" = 1 ] && [ "$(clients)" = 0 ]; then
  pass "the LOCAL item of d detaches this client"
else
  fail "the LOCAL item of d detaches this client" "clients: $(clients)"
fi
$outer kill-server 2>/dev/null
tmux -L "$socket" kill-session -t guard 2>/dev/null

# "Am I in a popup?" is one option, @in_popup, because bin/tmux-popup and
# bin/tmux-agent-view name their sessions `_...` and every binding that reads it
# (the roster is at the @in_popup line in .tmux.conf) has to agree on what that
# means. Written out per binding it
# was six copies of a glob (g and ? had none at all), and a
# seventh binding copied wrong would stack popups with no error anywhere. So the
# value is checked as a FORMAT, against a popup-named session and an ordinary
# one, and each binding is checked for asking it with the refusal as the TRUE
# branch (d is checked above, the other way round).
tmux -L "$socket" new-session -d -s _popup_probe
tmux -L "$socket" new-session -d -s plain_probe
in_popup=$(tmux -L "$socket" display-message -p -t _popup_probe: '#{E:@in_popup}')
not_popup=$(tmux -L "$socket" display-message -p -t plain_probe: '#{E:@in_popup}')
if [ "$in_popup" = 1 ] && [ "$not_popup" = 0 ]; then
  pass "@in_popup is true in a popup session and false in any other"
else
  fail "@in_popup is true in a popup session and false in any other" \
    "_popup_probe: [$in_popup], plain_probe: [$not_popup]"
fi
tmux -L "$socket" kill-session -t _popup_probe
tmux -L "$socket" kill-session -t plain_probe

# Where prefix + p / t open is @popup_dir: the Claude session's own cwd when the
# pane runs one (@claude_cwd, published by root/.claude/hooks/session-cwd.sh),
# the pane's path otherwise. #{pane_current_path} alone is the claude process's
# directory, which a Bash-tool cd (`gw`) never moves, so the popups opened in
# the checkout a session had already left. Evaluated as a format against a pane
# with the option and one without; a lost E: or a swapped branch fails silently.
#
# The option is written by the REAL hook, against this server: session-cwd's
# own suite runs on the host and so can only stub tmux, which proves the argv
# and not what tmux stores. Here the whole seam runs -- hook writes, @popup_dir
# reads -- over values that are traps for one side or the other: a trailing
# `;` (a command separator on tmux argv), a literal `\;`, a space, a comma (the
# conditional's separator) and `#{...}` (which must not be expanded again).
tmux -L "$socket" new-session -d -s dir_probe -c "$work"
dir_pane=$(tmux -L "$socket" display-message -p -t dir_probe: '#{pane_id}')
dir_sock=$(tmux -L "$socket" display-message -p '#{socket_path}')
cwd_hook="$(cd "$(dirname "$0")/../root/.claude/hooks" && pwd)/session-cwd.sh"
pane_path=$(tmux -L "$socket" display-message -p -t "$dir_pane" '#{pane_current_path}')
plain_dir=$(tmux -L "$socket" display-message -p -t "$dir_pane" '#{E:@popup_dir}')
# Against $work, not just against pane_path: both are read from tmux, and two
# empty strings would agree with a format that had lost its fallback.
if [ "$pane_path" = "$work" ] && [ "$plain_dir" = "$work" ]; then
  pass "@popup_dir falls back to the pane's path when no session cwd is published"
else
  fail "@popup_dir falls back to the pane's path when no session cwd is published" \
    "want [$work], pane: [$pane_path], @popup_dir: [$plain_dir]"
fi
for want in '/moved/here,with-comma' '/odd;' ';' '/a\;' '/with space' '/x#{pane_id}'; do
  jq -cn --arg d "$want" '{session_id:"probe", new_cwd:$d}' |
    TMUX="$dir_sock,0,0" TMUX_PANE="$dir_pane" CLAUDE_SESSION_CWD_DIR="$work/cwd-records" "$cwd_hook" cd
  got=$(tmux -L "$socket" display-message -p -t "$dir_pane" '#{E:@popup_dir}')
  if [ "$got" = "$want" ]; then
    pass "the hook's cwd reaches @popup_dir intact: $want"
  else
    fail "the hook's cwd reaches @popup_dir intact: $want" "got: [$got]"
  fi
done
printf '{"session_id":"probe"}' |
  TMUX="$dir_sock,0,0" TMUX_PANE="$dir_pane" CLAUDE_SESSION_CWD_DIR="$work/cwd-records" "$cwd_hook" end
got=$(tmux -L "$socket" display-message -p -t "$dir_pane" '#{E:@popup_dir}')
if [ "$got" = "$work" ]; then
  pass "after SessionEnd @popup_dir is the pane's path again"
else
  fail "after SessionEnd @popup_dir is the pane's path again" "got: [$got]"
fi
tmux -L "$socket" kill-session -t dir_probe

# "Is this the remote's view?" is @ssh_view: an ssh pane here (@ssh_host), or a
# session a myssh tab created on this machine (local-*). It colours the whole
# status bar and the active border purple, and every failure is silent -- a
# lost E: or a broken glob just leaves the chrome green. Evaluated as formats,
# like @in_popup, in all three situations.
tmux -L "$socket" new-session -d -s view_plain
tmux -L "$socket" new-session -d -s local-7
tmux -L "$socket" new-session -d -s view_ssh
tmux -L "$socket" set-option -p -t view_ssh: @ssh_host box
view_of() { tmux -L "$socket" display-message -p -t "$1:" "#{E:@ssh_view}#{E:status-style}|#{E:pane-active-border-style}"; }
local_chrome='0bg=#1e2326 fg=#d3c6aa|fg=#a7c080'
remote_chrome='1bg=#463f48 fg=#d3c6aa|fg=#d699b6'
got_plain=$(view_of view_plain)
got_local=$(view_of local-7)
got_ssh=$(view_of view_ssh)
if [ "$got_plain" = "$local_chrome" ] && [ "$got_local" = "$remote_chrome" ] && [ "$got_ssh" = "$remote_chrome" ]; then
  pass "@ssh_view paints the bar and active border purple over ssh and in local-*, green otherwise"
else
  fail "@ssh_view paints the bar and active border purple over ssh and in local-*, green otherwise" \
    "plain: [$got_plain]" "local-7: [$got_local]" "ssh pane: [$got_ssh]"
fi

# prefix + w marks what is ssh: a remote pane's title reads like a local one,
# so without the mark a tab that is an ssh connection cannot be told apart in
# the chooser. Each row kind is its own option, expanded here in a row's
# context. The ssh pane is NOT the active one, and its window is not the
# session's active window: in that layout only the #{P:} and #{W:} loops find
# it, where the active pane alone would answer a plain #{?@ssh_host,...}.
row() { tmux -L "$socket" display-message -p -t "$1" "#{E:$2}"; }
tmux -L "$socket" new-session -d -s tree_ssh
ssh_win=$(tmux -L "$socket" display-message -p -t tree_ssh: '#{window_id}')
ssh_pane=$(tmux -L "$socket" display-message -p -t tree_ssh: '#{pane_id}')
tmux -L "$socket" set-option -p -t "$ssh_pane" @ssh_host box
# What the remote tmux sets as the ssh pane's title; the window row shows it in
# place of the local window name.
tmux -L "$socket" select-pane -t "$ssh_pane" -T "remote-title"
local_pane=$(tmux -L "$socket" split-window -d -P -F '#{pane_id}' -t "$ssh_pane")
tmux -L "$socket" select-pane -t "$local_pane"
local_win=$(tmux -L "$socket" new-window -P -F '#{window_id}' -t tree_ssh:)
# local window: in the ssh session but holding no ssh pane, so a window mark
# that looked at the whole session would show here.
tree_got="pane=[$(row "$ssh_pane" @tree_pane)]
local pane=[$(row "$local_pane" @tree_pane)]
window=[$(row "$ssh_win" @tree_window)]
local window=[$(row "$local_win" @tree_window)]
session=[$(row tree_ssh: @tree_session)]
plain session=[$(row view_plain: @tree_session)]"
# The host leads each such row, in the ssh purple, with no "≫": first thing on
# a window or session row, and on a pane row right after the glyph column and
# before the title.
host_mark='#[fg=#d699b6]box'
if [ "$(grep -cF "$host_mark" <<<"$tree_got")" = 3 ] &&
  grep -q '^pane=\[ *#\[fg=#d699b6\]box#\[default\] .' <<<"$tree_got" &&
  grep -qF "window=[$host_mark #[default]remote-title " <<<"$tree_got" &&
  grep -qF "session=[$host_mark " <<<"$tree_got" &&
  ! grep -q '≫' <<<"$tree_got"; then
  pass "prefix + w leads an ssh pane, the window and the session holding it with the host, names the window by its remote title, and marks nothing else"
else
  fail "prefix + w leads an ssh pane, the window and the session holding it with the host, names the window by its remote title, and marks nothing else" \
    "$tree_got"
fi
# The other side of those conditions: a window with no ssh pane is its name and
# nothing else, and a session with none carries no ssh styling at all. A
# condition that came out always true would leave an empty purple prefix, which
# the host count above cannot see.
local_win_name=$(tmux -L "$socket" display-message -p -t "$local_win" '#{window_name}')
if [ "$(row "$local_win" @tree_window)" = "$local_win_name" ] &&
  ! grep -qF '#[fg=#d699b6]' <<<"$(row view_plain: @tree_session)"; then
  pass "prefix + w writes a window with no ssh pane as its name, and a session with none without ssh styling"
else
  fail "prefix + w writes a window with no ssh pane as its name, and a session with none without ssh styling" \
    "local window: [$(row "$local_win" @tree_window)] (name: $local_win_name)" \
    "plain session: [$(row view_plain: @tree_session)]"
fi
# Only what the tree does not show is written: no counts, an attached session
# a green dot alone, a detached one spelled out. Session rows are expanded by
# list-sessions, in each session's own context: display-message -t would
# expand session_attached against a client and read empty, not 0, for a
# session nobody is on (bin/tmux-session-swap.md).
# The guard cases' client has detached by now, so one is attached to tree_ssh
# from the outer server, for an attached row to read.
$outer new-session -d -s tree_client -x 100 -y 30 "env -u TMUX tmux -L $socket attach -t tree_ssh"
for _ in $(seq 100); do
  [ -n "$(tmux -L "$socket" list-sessions -f '#{&&:#{==:#{session_name},tree_ssh},#{session_attached}}' -F x)" ] && break
  sleep 0.05
done
session_rows=$(tmux -L "$socket" list-sessions -F '#{session_attached}|#{E:@tree_session}')
attached_rows=$(grep -v '^0|' <<<"$session_rows")
detached_rows=$(grep '^0|' <<<"$session_rows")
if [ -n "$attached_rows" ] && [ -n "$detached_rows" ] &&
  ! grep -qv '●' <<<"$attached_rows" && ! grep -q 'attached\|no tab' <<<"$attached_rows" &&
  ! grep -qv '○ no tab' <<<"$detached_rows" &&
  ! grep -q 'window' <<<"$session_rows" &&
  ! grep -q 'pane' <<<"$(row "$ssh_win" @tree_window)"; then
  pass "prefix + w writes no counts, a dot alone for attached, '○ no tab' for detached"
else
  fail "prefix + w writes no counts, a dot alone for attached, '○ no tab' for detached" \
    "sessions (attached|row):" "$session_rows" "window row: $(row "$ssh_win" @tree_window)"
fi
$outer kill-session -t tree_client
tmux -L "$socket" kill-session -t tree_ssh
# choose-tree renders @tree_format, which only picks one of the three by row
# kind; a swapped branch would draw every row with the wrong one. The tree
# cannot be captured, so what tmux parsed is read back.
tree_format=$(tmux -L "$socket" show-options -gv @tree_format)
if [ "$tree_format" = '#{?pane_format,#{E:@tree_pane},#{?window_format,#{E:@tree_window},#{E:@tree_session}}}' ]; then
  pass "@tree_format draws a pane row with @tree_pane, a window row with @tree_window, else @tree_session"
else
  fail "@tree_format draws a pane row with @tree_pane, a window row with @tree_window, else @tree_session" \
    "got: $tree_format"
fi

# The tab title WezTerm reads. Two features count on what it contains: the
# `🛑 N  C-q A` count in the tab bar counts BLOCKED_GLYPH in it, and the purple
# ssh tab looks for SSH_TAB_MARK. Both ends are pinned elsewhere
# (agent-state.test.sh, tmux-pane-titles.test.sh); this is the link between
# them, and the marks are read from wezterm.lua so the two files cannot drift.
ssh_mark=$(sed -n "s/^local SSH_TAB_MARK = '\(.*\)'\$/\1/p" wezterm.lua)
glyph=$(sed -n "s/^local BLOCKED_GLYPH = '\(.*\)'\$/\1/p" wezterm.lua)
tmux -L "$socket" rename-window -t view_plain: work
tmux -L "$socket" set-option -p -t view_plain: @claude_glyph "$glyph "
tmux -L "$socket" select-pane -t view_ssh: -T 'remote title'
tmux -L "$socket" set-option -p -t view_ssh: @claude_glyph "$glyph "
title_plain=$(tmux -L "$socket" display-message -p -t view_plain: '#{E:set-titles-string}')
title_ssh=$(tmux -L "$socket" display-message -p -t view_ssh: '#{E:set-titles-string}')
if [ -n "$ssh_mark" ] && [ -n "$glyph" ] &&
  [ "$title_plain" = "$glyph work" ] && [ "$title_ssh" = "$glyph $ssh_mark remote title" ]; then
  pass "the title carries the blocked glyph, and over ssh wezterm.lua's mark before the remote's title"
else
  fail "the title carries the blocked glyph, and over ssh wezterm.lua's mark before the remote's title" \
    "marks from wezterm.lua: [$glyph] [$ssh_mark]" "plain: [$title_plain]" "ssh pane: [$title_ssh]"
fi
tmux -L "$socket" kill-session -t view_plain
tmux -L "$socket" kill-session -t local-7
tmux -L "$socket" kill-session -t view_ssh
prefix_keys=$(tmux -L "$socket" list-keys -T prefix 2>/dev/null)
for k in p t o A g '?'; do
  # `?` is an ERE operator; every other key here is a literal already.
  key_re=$k
  [ "$k" = '?' ] && key_re='\?'
  row=$(printf '%s\n' "$prefix_keys" |
    grep -E "^bind-key +(-N \"[^\"]*\" +)?-T prefix +$key_re " | head -1)
  case "$row" in
    *'if-shell -F "#{E:@in_popup}" "display-message \"already in a popup\""'*)
      pass "prefix + $k refuses inside a popup, asking @in_popup"
      ;;
    *) fail "prefix + $k refuses inside a popup, asking @in_popup" "got: ${row:-<unbound>}" ;;
  esac
  # g and ? were wrapped in that guard after the fact, their command moved into
  # its else block. That a config loads says nothing about whether the move kept
  # the command intact, so the else block is checked to still open the same thing.
  case $k in
    # g is no popup any more; what it does is pressed for real in section 2b.
    '?') want='tmux-cheatsheet' ;;
    # p/t/o route through bin/tmux-popup, whose session name is what the guard
    # above recognises -- so a binding that stopped calling it would stack
    # popups with every script-side test still green.
    p) want='tmux-popup popup' ;;
    t) want='tmux-popup tig tmux-tig' ;;
    o) want='tmux-popup fzf_nvim fzf-nvim' ;;
    *) continue ;;
  esac
  case "$row" in
    *'already in a popup\"" {'*"display-popup "*"$want"*'}'*)
      pass "prefix + $k still opens its popup outside one"
      ;;
    *) fail "prefix + $k still opens its popup outside one" "want [$want] in the else block" "got: $row" ;;
  esac
  # In a myssh pane the same chord belongs to the REMOTE tmux, so it is sent on.
  # Matched in place, as the TRUE branch straight after the condition: with the
  # branches swapped every word is still in the row, and the chord would then
  # send C-q to every local pane while opening a popup over the remote's.
  # p and t open where the session is (@popup_dir, evaluated above), so the
  # binding has to ask it; o still uses the pane's path.
  case $k in
    p | t)
      case "$row" in
        *'display-popup -E -d \"#{E:@popup_dir}\"'*) pass "prefix + $k opens in @popup_dir" ;;
        *) fail "prefix + $k opens in @popup_dir" "got: $row" ;;
      esac
      ;;
  esac
  case $k in
    p | t | o)
      case "$row" in
        *"if-shell -F \"#{@ssh_my_machine}\" \"send-keys C-q $k\" \"display-popup "*)
          pass "prefix + $k is passed to the remote in a myssh pane"
          ;;
        *) fail "prefix + $k is passed to the remote in a myssh pane" "got: $row" ;;
      esac
      ;;
  esac
done

# prefix + A runs a script rather than a popup, so the loop above skips its else
# block. Three things in it are load-bearing and each fails silently: run-shell
# (display-popup does not expand #{client_name}), the absolute ~/.local/bin path
# (run-shell uses the server's PATH), and the client name it hands over.
# tmux-agents.test.sh calls the script directly, so only this sees the wiring.
# tmux expands the ~ while parsing, into the fixture $HOME exported above.
A_row=$(grep -E '^bind-key +(-N "[^"]*" +)?-T prefix +A ' <<<"$prefix_keys" | head -1)
case "$A_row" in
  *'already in a popup\"" {'*"run-shell -b \"$HOME/.local/bin/tmux-agents --answer-first '#{client_name}'\""*'}'*)
    pass "prefix + A runs tmux-agents --answer-first for the client that pressed it"
    ;;
  *) fail "prefix + A runs tmux-agents --answer-first for the client that pressed it" "got: ${A_row:-<unbound>}" ;;
esac

# prefix + u is not a popup, but it is the other chord a myssh pane hands on.
u_row=$(grep -E '^bind-key +(-N "[^"]*" +)?-T prefix +u ' <<<"$prefix_keys" | head -1)
case "$u_row" in
  *"@ssh_my_machine"*"send-keys C-q u"*"copy-mode"*) pass "prefix + u is passed to the remote in a myssh pane, copy mode otherwise" ;;
  *) fail "prefix + u is passed to the remote in a myssh pane, copy mode otherwise" "got: ${u_row:-<unbound>}" ;;
esac

# C-] is the way out of the answer view, and the footer that advertises it is
# written by bin/tmux-agent-view -- so the binding has to exist here, be guarded
# to the view's own sessions, and live in the ROOT table. A prefix chord would
# be ambiguous inside a view whose pane holds a nested tmux over ssh, which is
# the whole reason it is not one; demoting it back to the prefix table would
# leave the popup advertising a key that does nothing.
#
# Each branch is matched in its place, not as a word anywhere in the row: with
# the branches swapped both words are still there, and C-] would then detach
# the client from every ordinary pane on the server while doing nothing in the
# one view it exists to leave.
leave_binding=$(tmux -L "$socket" list-keys -T root 2>/dev/null |
  grep -E "^bind-key +(-N \"[^\"]*\" +)?-T root +C-\] " | head -1)
case "$leave_binding" in
  *'_agent_*,#{session_name}}" detach-client '*) pass "C-] leaves an agent view, with no prefix" ;;
  *) fail "C-] leaves an agent view, with no prefix" "got: ${leave_binding:-<unbound>}" ;;
esac
# Outside a view the key belongs to whatever is running in the pane: a root
# binding is taken from every pane on the server, so it has to hand it back.
case "$leave_binding" in
  *'" detach-client "send-keys C-]"'*) pass "C-] is passed through outside a view" ;;
  *) fail "C-] is passed through outside a view" "got: $leave_binding" ;;
esac

# And the other direction: the notes must actually reach the server. A note that
# tmux parsed as part of the command instead would pass the grep above.
#
# Compared note by note, as two sets. This used to compare COUNTS, and the
# file-side regex required whitespace both before `.*` and before ` -N`, so it
# matched only the four lines where -N is not the first flag: the check passed
# whenever the server held four notes. Sets also survive a key bound in both
# branches of an %if, which a count would read as a missing note.
#
# The server side is `list-keys -N`, the listing the cheatsheet reads: plain
# `list-keys` prints no notes at all. Each row there ends in the note, padded,
# so a note is looked for as a whole line suffix.
file_notes=$(grep -E '^[[:space:]]*(bind|bind-key)[[:space:]]' .tmux.conf |
  grep -vE -- ' -n | -T (copy-mode|copy-mode-vi|root) ' |
  grep -oE -- ' -N "[^"]*"' | sed -E 's/^ -N "//; s/"$//' | sort -u)
server_listing=$(tmux -L "$socket" list-keys -N -T prefix 2>/dev/null)
missing_notes=""
while IFS= read -r note; do
  [ -n "$note" ] || continue
  # An exact suffix, compared as a string so no character in a note is read
  # as a pattern.
  printf '%s\n' "$server_listing" |
    awk -v n="  $note" 'substr($0, length($0) - length(n) + 1) == n { found = 1 } END { exit !found }' ||
    missing_notes="$missing_notes
$note"
done <<<"$file_notes"
n_file_notes=$(printf '%s\n' "$file_notes" | grep -c .)
if [ "$n_file_notes" -lt 15 ]; then
  # A floor, so a listing broken the way the old regex was cannot pass vacuously.
  fail "tagged notes reach the running server" "found only $n_file_notes noted prefix binds in .tmux.conf"
elif [ -n "$missing_notes" ]; then
  fail "tagged notes reach the running server" "in the file but not on the server:$missing_notes"
else
  pass "tagged notes reach the running server (all $n_file_notes)"
fi

# --- 3. the swap binding survives tmux's own parser -------------------------

# prefix + w hands the chooser to bin/tmux-session-swap `open`, which needs the
# picking client's tty (choose-tree's template cannot name it) and the pane to
# draw on. bin/tmux-session-swap.test.sh covers the script, including the %%
# template it now builds; nothing but this covers the wiring. Lose the tty and
# `open` does nothing, so w does nothing, with every script case still green.
#
# Asserted against the server rather than the file: the file only says what was
# written, and the question is what tmux parsed.
w_binding=$(tmux -L "$socket" list-keys -T prefix 2>/dev/null | grep -E '^bind-key .* w[[:space:]]+run-shell')
case "$w_binding" in
  *"tmux-session-swap open '#{client_tty}' '#{pane_id}'"*)
    pass "prefix + w opens the swap's chooser with the picking client's tty and pane"
    ;;
  *)
    fail "prefix + w opens the swap's chooser with the picking client's tty and pane" \
      "what tmux parsed:" "${w_binding:-<no w binding found>}"
    ;;
esac

# tmux's own pane keys are unbound: v/s/h/j/k/l/H/J/K/L/q do the same, and
# only those carry the popup guard, so a default left bound splits, moves or
# kills inside tig as if the guard were not there. Read as the key column of
# every prefix row, so a key bound with -r or -N is still found.
prefix_key_column=$(tmux -L "$socket" list-keys -T prefix 2>/dev/null |
  awk '{ for (i = 1; i < NF; i++) if ($i == "prefix") { print $(i + 1); break } }')
still_bound=""
for k in '\%' '\"' '\;' x Up Down Left Right C-Up C-Down C-Left C-Right M-Up M-Down M-Left M-Right; do
  if grep -qxF -- "$k" <<<"$prefix_key_column"; then still_bound="$still_bound $k"; fi
done
if [ -z "$still_bound" ] && grep -qxF v <<<"$prefix_key_column"; then
  pass "tmux's own split, focus, resize and kill-pane keys are unbound"
else
  fail "tmux's own split, focus, resize and kill-pane keys are unbound" "still bound:$still_bound"
fi

# The URL picker's key must be one nothing else here wants. tmux-fzf-url binds
# it when tpm runs at the end of the config, so a clash is decided silently in
# the plugin's favour: `prefix + b` once opened "no urls found" instead of the
# agent sidebar. This server's tpm is a no-op, so every key in the column above
# is the config's own (or tmux's); the keys the other plugins bind are added
# here, read from the options each plugin reads, with its documented default.
opt_or() { # <option> <default>
  local v
  v=$(tmux -L "$socket" show-options -gv "$1" 2>/dev/null)
  printf '%s\n' "${v:-$2}"
}
plugin_keys=$(
  opt_or @tpm-install I
  opt_or @tpm-update U
  opt_or @tpm-clean M-u
  opt_or @resurrect-save C-s
  opt_or @resurrect-restore C-r
)
url_key=$(tmux -L "$socket" show-options -gv @fzf-url-bind 2>/dev/null)
if [ -z "$url_key" ]; then
  fail "the URL picker's key collides with no other binding" "@fzf-url-bind is not set"
elif grep -qxF -- "$url_key" <<<"$prefix_key_column"$'\n'"$plugin_keys"; then
  fail "the URL picker's key collides with no other binding" "prefix + $url_key is already bound"
else
  pass "the URL picker's key collides with no other binding (prefix + $url_key)"
fi

# The root x that keeps tmux 3.8's choose-tree x from killing the server
# (bin/tmux-session-swap.md). Both halves fail quietly: without the tree half
# x is choose-tree's own again, and the crash is back; without the else half
# no pane receives an x at all.
x_binding=$(tmux -L "$socket" list-keys -T root 2>/dev/null | grep -E '^bind-key +-T root +x ')
case "$x_binding" in
  *"tree-mode"*"tmux-session-swap pick-kill '#{pane_id}' '#{client_tty}'"*)
    pass "x in the chooser goes through pick-kill"
    ;;
  *)
    fail "x in the chooser goes through pick-kill" \
      "what tmux parsed:" "${x_binding:-<no root x binding found>}"
    ;;
esac
case "$x_binding" in
  *"send-keys x"*)
    pass "x anywhere else is sent on to the pane"
    ;;
  *)
    fail "x anywhere else is sent on to the pane" \
      "what tmux parsed:" "${x_binding:-<no root x binding found>}"
    ;;
esac

# --- 3b. popups keep the terminal's background ------------------------------

# tmux 3.8 paints popups bg=themedarkgrey (gray15 on a dark client), a neutral
# grey darker than WezTerm's Everforest background, so tig in prefix + t turned
# near-black. The pin is 3.7c, where `default` is already the built-in value, so
# reading the loaded server would pass with the two lines deleted. Instead each
# option is first set to something else, on a server of its own, and the config
# must bring it back.
pop="$socket-popup"
tmux -L "$pop" -f /dev/null new-session -d
tmux -L "$pop" set -g popup-style bg=red \; set -g popup-border-style bg=red
tmux -L "$pop" source-file ./.tmux.conf >/dev/null 2>&1
for opt in popup-style popup-border-style; do
  got=$(tmux -L "$pop" show -gwv "$opt" 2>&1)
  if [ "$got" = default ]; then
    pass "$opt is default after loading .tmux.conf"
  else
    fail "$opt is default after loading .tmux.conf" "got: $got"
  fi
done
tmux -L "$pop" kill-server 2>/dev/null

# --- 4. the cheatsheet renders them -----------------------------------------

# --width avoids needing a pty; the real geometry comes from stty.
tmux -L "$socket" run-shell "cd $PWD && PATH=$PWD/bin:\$PATH tmux-cheatsheet --width 120 >$work/wide 2>$work/wide.err"
tmux -L "$socket" run-shell "cd $PWD && PATH=$PWD/bin:\$PATH tmux-cheatsheet --width 40 >$work/narrow 2>$work/narrow.err"
# run-shell without -b returns once the job has exited, so both files are
# there already; the loop is a guard that does not sleep on a green run.
for _ in 1 2 3 4 5 6 7 8 9 10; do
  [ -s "$work/wide" ] && [ -s "$work/narrow" ] && break
  sleep 0.2
done

if [ -s "$work/wide" ]; then
  pass "cheatsheet renders at width 120 ($(wc -l <"$work/wide" | tr -d ' ') lines)"
else
  fail "cheatsheet renders at width 120" "empty output; stderr: $(cat "$work/wide.err" 2>/dev/null)"
fi

# Every category in the config must appear as a heading. A group silently
# vanishing is the failure the tag-shape heuristic in tmux-cheatsheet can cause.
# The heading must stand alone in its column -- bounded by the line's edge or
# the gutter's run of spaces -- because a substring match finds COPY inside
# COPY-MODE and reports a vanished "copy" group as present.
# copy-mode-vi notes carry no tag -- everything in that table is ours -- and the
# cheatsheet heads them COPY-MODE. They are listed only while the table holds
# two or more noted keys (see bin/tmux-cheatsheet.md), so the group can vanish
# with every tag intact; it is expected whenever the config notes one.
# A command substitution, not `< <(...)`, and checked before copy-mode is
# added: a failed listing must not become zero tags and a pass.
tags=$(grep -oE ' -N "[a-z][a-z ]*:' .tmux.conf | sed -E 's/ -N "//; s/:$//' | sort -u)
groups=$tags
if grep -qE -- '-N "[^"]*" +-T copy-mode-vi|-T copy-mode-vi +-N ' .tmux.conf; then
  groups="$groups
copy-mode"
fi
missing_groups=""
while IFS= read -r tag; do
  [ -n "$tag" ] || continue
  heading=$(printf '%s' "$tag" | tr '[:lower:]' '[:upper:]')
  grep -qE "(^|[[:space:]]{2})${heading}([[:space:]]{2}|\$)" "$work/wide" ||
    missing_groups="$missing_groups $tag"
done <<<"$groups"
if [ -z "$tags" ]; then
  fail "every category appears as a heading" "no tagged categories found in .tmux.conf"
elif [ -n "$missing_groups" ]; then
  fail "every category appears as a heading" "missing:$missing_groups"
else
  pass "every category appears as a heading ($(printf '%s\n' "$groups" | wc -l | tr -d ' '))"
fi

# A copy-mode-vi key is reached by being in copy mode, never by the prefix, so
# the "C-q " list-keys prints in front of it must be dropped -- or the sheet
# teaches a chord that does nothing.
sel_row=$(grep 'start selection' "$work/wide" | head -n 1)
case "$sel_row" in
  '') fail "copy-mode keys are listed without the prefix" "no 'start selection' row" ;;
  *'C-q v'*) fail "copy-mode keys are listed without the prefix" "row: $sel_row" ;;
  *' v '*) pass "copy-mode keys are listed without the prefix" ;;
  *) fail "copy-mode keys are listed without the prefix" "row: $sel_row" ;;
esac

# How many columns the page was packed into. Counted from the heading rows --
# lines made only of capitals and spaces -- because a row carrying two headings
# is two columns by definition. Line length is NOT the measure: an entry whose
# description is longer than the terminal simply does not fit, and the footer is
# a fixed string, so both exceed a narrow width in correct output.
columns() {
  awk '
    /^[[:space:]]*$/ { next }
    { probe = $0; gsub(/[A-Z ]/, "", probe); if (probe != "") next }   # heading rows only
    { n = split($0, f, /   +/); c = 0
      for (i = 1; i <= n; i++) if (f[i] != "") c++
      if (c > max) max = c }
    END { print max + 0 }
  ' "$1"
}

# Narrow must collapse to exactly one column: that is the case the stty width
# measurement exists for. `$(tput cols)` reports a terminfo default of 80 from
# inside a command substitution, which would pack extra columns here.
narrow_cols=$(columns "$work/narrow")
if [ -s "$work/narrow" ] && [ "$narrow_cols" -eq 1 ]; then
  pass "cheatsheet collapses to one column when narrow"
else
  fail "cheatsheet collapses to one column when narrow" "got $narrow_cols column(s)"
fi

# Wide must use more than one, and never more than the three the layout caps at
# on purpose -- width alone would give five or six and split families that
# belong together.
wide_cols=$(columns "$work/wide")
if [ "$wide_cols" -gt 1 ] && [ "$wide_cols" -le 3 ]; then
  pass "cheatsheet packs into 2-3 columns when wide (got $wide_cols)"
else
  fail "cheatsheet packs into 2-3 columns when wide" "got $wide_cols"
fi

if [ "$failures" -ne 0 ]; then
  printf '\n%d test(s) failed\n' "$failures"
  exit 1
fi
printf '\nall tests passed\n'
