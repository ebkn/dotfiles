#!/usr/bin/env zsh
# Unit tests for the op() wrapper (zsh/op.zsh).
#
# op() hands the 1Password CLI a service account token for one call, taken from
# the macOS keychain or from a file. What it must get right cannot be seen by
# using the shell, because every miss ends the same way: op runs without the
# token, falls back to the desktop app, and waits for an approval on a screen
# nobody is looking at.
#
# `op` and `security` are stubs on PATH. The op stub prints the token and the
# argv it was started with; the security stub is a one-item keychain that only
# answers for the service and account the docs tell the user to store the token
# under, so a lookup under any other name fails the same cases a missing token
# does.
#
# Run: zsh zsh/op.test.zsh   (exit 0 = pass)

set -u

typeset -a before=(${(k)functions})
source "${0:A:h}/op.zsh"
# ${name:|array} takes a name on its left, not a nested expansion.
typeset -a after=(${(k)functions})
typeset -a defined=(${after:|before})

typeset -i failures=0

work=$(mktemp -d)
stub_bin="$work/bin"
mkdir -p "$stub_bin"

cat >"$stub_bin/op" <<'STUB'
#!/bin/sh
printf 'token=%s\n' "${OP_SERVICE_ACCOUNT_TOKEN-<unset>}"
for a in "$@"; do printf 'arg=%s\n' "$a"; done
exit "${OP_STUB_STATUS:-0}"
STUB

# KEYCHAIN_TOKEN is the stored item; unset means the keychain has none, which
# the real tool reports as exit 44. KEYCHAIN_STATUS stands for any other
# failure, such as a locked keychain in an ssh session.
cat >"$stub_bin/security" <<'STUB'
#!/bin/sh
: >>"$SECURITY_LOG"
printf 'called\n' >>"$SECURITY_LOG"
service="" account="" prev=""
for a in "$@"; do
  case "$prev" in
    -s) service=$a ;;
    -a) account=$a ;;
  esac
  prev=$a
done
if [ -n "${KEYCHAIN_STATUS:-}" ]; then
  printf 'security: keychain failure\n' >&2
  exit "$KEYCHAIN_STATUS"
fi
if [ "$1" = find-generic-password ] && [ "$service" = op-service-account-token ] &&
  [ "$account" = tester ] && [ -n "${KEYCHAIN_TOKEN:-}" ]; then
  printf '%s\n' "$KEYCHAIN_TOKEN"
  exit 0
fi
printf 'security: The specified item could not be found in the keychain.\n' >&2
exit 44
STUB
chmod +x "$stub_bin/op" "$stub_bin/security"

export HOME="$work/home"
export USER=tester
export SECURITY_LOG="$work/security.log"
# The developer's own shell may carry any of these.
unset OP_SERVICE_ACCOUNT_TOKEN OP_STUB_STATUS KEYCHAIN_TOKEN KEYCHAIN_STATUS
PATH="$stub_bin:$PATH"
rehash

token_file="$HOME/.config/op/service-account-token"

# fresh [file-token] — an empty keychain log and a home with or without the
# token file. Every case calls it first, inside its own $(...) subshell, so the
# exports a case makes afterwards never reach the next one.
fresh() {
  : >"$SECURITY_LOG"
  command rm -rf "$HOME"
  mkdir -p "${token_file:h}"
  (( $# )) && print -r -- "$1" >"$token_file"
  return 0
}

check() {
  local desc="$1" want="$2" got="$3"
  if [[ "$got" == "$want" ]]; then
    printf 'ok   %s\n' "$desc"
  else
    printf 'FAIL %s\n  want: %s\n  got : %s\n' "$desc" "${want//$'\n'/ | }" "${got//$'\n'/ | }"
    (( failures++ ))
  fi
}

# --- where the token comes from ----------------------------------------------

check 'macOS: the keychain token reaches op, argv intact' \
  $'token=kc-token\narg=read\narg=op://My Vault/item/field' \
  "$(fresh; OSTYPE=darwin24.0; export KEYCHAIN_TOKEN=kc-token
     op read 'op://My Vault/item/field' 2>&1)"

check 'macOS: no keychain item falls back to the file, quietly' \
  $'token=file-token\narg=vault\narg=list' \
  "$(fresh file-token; OSTYPE=darwin24.0
     op vault list 2>&1)"

check 'macOS: the keychain wins over the file' \
  'token=kc-token' \
  "$(fresh file-token; OSTYPE=darwin24.0; export KEYCHAIN_TOKEN=kc-token
     op 2>&1)"

# The machine in front of the user: no token anywhere, so op must run exactly
# as it did before the wrapper existed, and say nothing.
check 'no token anywhere: op runs without one, quietly' \
  $'token=<unset>\narg=whoami' \
  "$(fresh; OSTYPE=darwin24.0
     op whoami 2>&1)"

check 'Linux: the file token reaches op' \
  'token=file-token' \
  "$(fresh file-token; OSTYPE=linux-gnu
     op 2>&1)"

# `security` is macOS only. Reaching for it elsewhere is "command not found"
# on every op call, swallowed by the 2>/dev/null the lookup needs.
check 'Linux: the keychain is never asked' \
  '' \
  "$(fresh file-token; OSTYPE=linux-gnu; export KEYCHAIN_TOKEN=kc-token
     op >/dev/null 2>&1
     print -rn -- "$(<$SECURITY_LOG)")"

# --- a token the caller already chose ----------------------------------------

check 'a token already in the environment is left alone' \
  'token=mine' \
  "$(fresh file-token; OSTYPE=darwin24.0; export KEYCHAIN_TOKEN=kc-token
     export OP_SERVICE_ACCOUNT_TOKEN=mine
     op 2>&1)"

check 'and then nothing is looked up' \
  '' \
  "$(fresh file-token; OSTYPE=darwin24.0; export KEYCHAIN_TOKEN=kc-token
     export OP_SERVICE_ACCOUNT_TOKEN=mine
     op >/dev/null 2>&1
     print -rn -- "$(<$SECURITY_LOG)")"

# --- a keychain that cannot be read ------------------------------------------

# Without the warning this is the silent case from the header: op starts with
# no token and waits on the desktop app.
check 'an unreadable keychain still runs op' \
  'token=<unset>' \
  "$(fresh; OSTYPE=darwin24.0; export KEYCHAIN_TOKEN=kc-token KEYCHAIN_STATUS=36
     op 2>/dev/null)"

unreadable_err="$(fresh; OSTYPE=darwin24.0; export KEYCHAIN_TOKEN=kc-token KEYCHAIN_STATUS=36
                  op 2>&1 >/dev/null)"
check 'an unreadable keychain is reported, with the way out' \
  'yes' \
  "$([[ "$unreadable_err" == *keychain*'security unlock-keychain'* ]] && print yes || print -r -- "$unreadable_err")"

check 'an unreadable keychain is not reported when the file has the token' \
  'token=file-token' \
  "$(fresh file-token; OSTYPE=darwin24.0; export KEYCHAIN_STATUS=36
     op 2>&1)"

# --- what the wrapper leaves behind ------------------------------------------

check "op's exit status is the wrapper's" \
  '9' \
  "$(fresh file-token; OSTYPE=linux-gnu; export OP_STUB_STATUS=9
     op >/dev/null 2>&1
     print -r -- $?)"

# The reason for a wrapper instead of an export in .zshenv: the token goes to
# op and to nothing else the shell starts.
check 'the token is not left in the shell' \
  '<unset>' \
  "$(fresh file-token; OSTYPE=linux-gnu
     op >/dev/null 2>&1
     print -r -- "${OP_SERVICE_ACCOUNT_TOKEN-<unset>}")"

# Claude Code's shell snapshot drops functions named with one leading `_`
# (zsh/README.md), which would hand an agent an op() without its helper.
check 'no helper is named with a single leading underscore' \
  '' \
  "${(j: :)${(M)defined:#_[^_]*}}"

# Guards the check above: with an empty list it passes whatever the names are.
check 'the module defines op and its helper' \
  'op op::service_account_token' \
  "${(j: :)${(o)defined}}"

command rm -rf "$work"

if (( failures )); then
  printf '\n%d test(s) failed\n' "$failures"
  exit 1
fi
printf '\nall tests passed\n'
