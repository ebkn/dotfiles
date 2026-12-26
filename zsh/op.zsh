# 1Password CLI — run `op` as a service account on machines that hold a token.
#
# Over ssh, op's desktop-app integration asks for approval on the remote
# machine's own screen. A service account needs no approval, so a machine that
# has its token stored uses it; one that has none (the machine in front of the
# user) keeps the app and Touch ID. Setup and rotation: zsh/op.md.
#
# A function rather than an export in .zshenv: the token then reaches op and
# nothing else the shell starts. `command op` bypasses it.
op() {
  emulate -L zsh
  local token=""
  # A token the caller set wins, and costs no lookup.
  [[ -n "${OP_SERVICE_ACCOUNT_TOKEN:-}" ]] || token="$(op::service_account_token)"
  if [[ -n "$token" ]]; then
    OP_SERVICE_ACCOUNT_TOKEN="$token" command op "$@"
  else
    command op "$@"
  fi
}

# Print the stored token, or nothing. The keychain first (macOS), then the file.
op::service_account_token() {
  emulate -L zsh
  local token="" file="$HOME/.config/op/service-account-token"
  local -i keychain_status=0
  # $OSTYPE, not a probe for `security`: it costs no process, and elsewhere the
  # command does not exist.
  if [[ "$OSTYPE" == darwin* ]]; then
    token="$(command security find-generic-password -a "$USER" -s op-service-account-token -w 2>/dev/null)"
    keychain_status=$?
    ((keychain_status)) && token=""
  fi
  if [[ -z "$token" && -r "$file" ]]; then
    token="$(<"$file")"
  fi
  # 44 is "no such item", the normal answer on a machine without a token. Any
  # other failure means a token may be there and could not be read; op would
  # then fall back to the desktop app and wait for an approval nobody sees.
  if [[ -z "$token" ]] && ((keychain_status != 0 && keychain_status != 44)); then
    print -ru2 -- "op: the keychain could not be read (security exit $keychain_status), so op runs without the service account token."
    print -ru2 -- "    In an ssh session: security unlock-keychain ~/Library/Keychains/login.keychain-db"
  fi
  print -rn -- "$token"
}
