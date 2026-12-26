#!/usr/bin/env bash
# Tests for .sshconfig_base's key exchange preference, and for the ed25519-only
# host key pin on github.com (its reason is beside it in .sshconfig_base).
#
# macOS ships /etc/ssh/crypto.conf with `KexAlgorithms ^ecdh-sha2-nistp256`,
# which moves a classical, non-post-quantum KEX ahead of OpenSSH's own
# mlkem768x25519 default. GitHub and Tailscale SSH both offer mlkem768x25519,
# yet every connection silently negotiated P-256 -- nothing fails, so only
# `ssh -v` shows it. config_base is read before /etc/ssh, and ssh keeps the
# first value it reads, so a line there decides.
#
# The same file is linked on WSL, whose Ubuntu OpenSSH may predate
# mlkem768x25519 (9.9). An algorithm name a client does not know is a fatal
# config error, which would break every ssh and git push on that machine. So
# the second check is that the file parses at all, on whatever OpenSSH runs
# the suite: CI's Linux one and a developer's macOS one.
#
# Run: bash bin/sshconfig.test.sh   (exit 0 = pass)
set -uo pipefail
. "$(dirname "$0")/test-lib.sh" || exit 2

repo="$(cd "$(dirname "$0")/.." && pwd)"
test_tmpdir

# The system override, read after config_base exactly as macOS reads it.
cat >"$TEST_TMPDIR/apple-crypto.conf" <<'EOF'
KexAlgorithms ^ecdh-sha2-nistp256
EOF
cat >"$TEST_TMPDIR/config" <<EOF
Host *
Include $repo/.sshconfig_base
Host *
Include $TEST_TMPDIR/apple-crypto.conf
EOF

resolved="$(ssh -G -F "$TEST_TMPDIR/config" example.com 2>&1)"
assert_status "config_base parses on this OpenSSH ($(ssh -V 2>&1))" 0 \
  ssh -G -F "$TEST_TMPDIR/config" example.com

kex="$(awk '$1 == "kexalgorithms" { print $2 }' <<<"$resolved")"
first="${kex%%,*}"
case "$first" in
  mlkem* | sntrup*) ok=0 ;;
  *) ok=1 ;;
esac
assert_status "a post-quantum hybrid KEX comes first despite the system override (got: $first)" 0 \
  test "$ok" -eq 0

# mlkem768x25519 is the only PQ hybrid Tailscale SSH accepts (it refuses
# sntrup761), so where the client has it, it must stay offered. Offered, not
# first: the server picks the client's first algorithm it also supports, and
# OpenSSH 9.9 lists it after sntrup761 by default.
if grep -qx 'mlkem768x25519-sha256' <<<"$(ssh -Q kex)"; then
  assert_contains "mlkem768x25519-sha256 stays offered where the client supports it" \
    "$kex" "mlkem768x25519-sha256"
fi

# The preference must not turn into a requirement: a server without a PQ KEX
# still has to be reachable.
assert_contains "curve25519-sha256 stays available as a fallback" "$kex" "curve25519-sha256"

# github.com negotiates only its ed25519 host key, whatever known_hosts holds
# (the reason is in .sshconfig_base).
github="$(ssh -G -F "$TEST_TMPDIR/config" github.com 2>&1)"
assert_eq "github.com trusts only its ed25519 host key" "ssh-ed25519" \
  "$(awk '$1 == "hostkeyalgorithms" { print $2 }' <<<"$github")"

# The pin must stay on github.com: under `Host *` it would still pass the check
# above, and break every server without an ed25519 host key.
assert_contains "other hosts keep the default host key algorithms" \
  "$(awk '$1 == "hostkeyalgorithms" { print $2 }' <<<"$resolved")" "ecdsa-sha2-nistp256"

test_summary
