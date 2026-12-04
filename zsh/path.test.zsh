#!/usr/bin/env zsh
# Unit test for which curl an interactive macOS shell runs.
#
# /usr/bin/curl is built on SecureTransport and LibreSSL 3.3.6, which offer no
# post-quantum key exchange: measured against Cloudflare's trace endpoint it
# negotiates plain X25519, while Homebrew's keg-only curl (OpenSSL 3.5+) gets
# X25519MLKEM768. Homebrew never links that curl into /opt/homebrew/bin, so
# path.zsh has to put its keg directory ahead of /usr/bin. Losing that line
# fails nothing -- every request still succeeds, just without ML-KEM.
#
# path.zsh is sourced with a fake HOME (it reads nvm's default alias from it)
# and $OSTYPE forced, so the assertion is the same on macOS and in Linux CI.
#
# Run: zsh zsh/path.test.zsh   (exit 0 = pass)

set -u

repo="${0:A:h:h}"
keg=/opt/homebrew/opt/curl/bin
typeset -i failures=0

check() {
  local desc="$1" want="$2" got="$3"
  if [[ "$got" == "$want" ]]; then
    printf 'ok   %s\n' "$desc"
  else
    printf 'FAIL %s\n  want: %s\n  got : %s\n' "$desc" "$want" "$got"
    (( failures++ ))
  fi
}

home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT
mkdir -p "$home/.nvm/alias"
print -r -- 22 >"$home/.nvm/alias/default"

# The PATH path.zsh leaves behind, starting from the system's own.
path_after() {
  local ostype="$1"
  zsh -f -c "OSTYPE=$ostype; HOME=${(q)home}; DOTFILES=${(q)repo}; PATH=/usr/bin:/bin:/usr/sbin:/sbin
    source ${(q)repo}/zsh/path.zsh; print -r -- \$PATH" 2>&1
}

# Index of an entry in a colon-separated PATH, 0 when absent.
index_of() {
  local -a entries=("${(@s/:/)1}")
  print -- ${entries[(ie)$2]:#$(( ${#entries} + 1 ))}
}

mac=$(path_after darwin25.0)
keg_at=$(index_of "$mac" "$keg")
usr_at=$(index_of "$mac" /usr/bin)

check "macOS PATH carries Homebrew's curl keg ($keg)" \
  yes "$([[ -n "$keg_at" && "$keg_at" -gt 0 ]] && print yes || print no)"

check 'it comes before /usr/bin, so `curl` is the ML-KEM capable one' \
  yes "$([[ -n "$keg_at" && -n "$usr_at" && "$keg_at" -lt "$usr_at" ]] && print yes || print no)"

if (( failures )); then
  print -r -- "  PATH: $mac"
  printf '\nFAIL=%d\n' "$failures"
  exit 1
fi
printf '\nall passed\n'
