# zsh/op.zsh — `op` as a service account

Over ssh, the 1Password CLI's desktop-app integration asks for approval on the
remote machine's own screen, so every new terminal session meant opening a
remote desktop. A [service account](https://developer.1password.com/docs/service-accounts/)
needs no approval. `op()` gives the CLI a service account token for one call
when the machine holds one, and otherwise leaves `op` exactly as it was — so
the machine in front of you keeps the app and Touch ID, with no per-host
configuration.

## Where the token is looked up

In this order, on every call:

1. `OP_SERVICE_ACCOUNT_TOKEN` already in the environment: used as is, nothing
   is looked up.
2. macOS: the login keychain, service `op-service-account-token`, account
   `$USER`.
3. `~/.config/op/service-account-token` (mode 600), for Linux and WSL, and for a
   Mac whose keychain cannot be read from ssh.
4. Nothing found: plain `op`.

`command op …` skips the wrapper, for the rare call that should go through the
desktop app on a machine that has a token.

## Setting a machine up

On the machine in front of you:

```sh
op vault create <vault>
op service-account create <name> --expires-in 90d --vault <vault>:read_items
```

The token is printed once. Save it in a vault the service account **cannot**
read (the built-in Private vault cannot be granted to one): anyone who can read
the vault it sits in can read the token, and with it every other vault that
service account was given.

On the remote Mac, in zsh:

```sh
read -rs "tok?token: "
security add-generic-password -U -a "$USER" -s op-service-account-token -w "$tok"
unset tok
```

**Do not let `security` prompt for the value** (`-w` as the last argument). The
prompt cut an ~850-character token short without a word, and `op` then failed
with `failed to DecodeSACredentials: unexpected end of JSON input`. Check what
was stored:

```sh
security find-generic-password -a "$USER" -s op-service-account-token -w | wc -c
```

On Linux, write the token to `~/.config/op/service-account-token` and
`chmod 600` it (`chmod 700` the directory).

## What a service account can and cannot do

- Access is per **vault**, fixed at creation. A new item put in a granted vault
  is readable at once; granting another vault, or changing a permission, means
  creating the service account again.
- An item lives in one vault. To use a key from two machines, grant its vault
  to two service accounts rather than copying the item.
- Secret references (`op://<vault>/<item>/<field>`) and `op run --env-file` work
  unchanged, so an existing `.env` of references needs no edit.
- The Private vault is out of reach, by design.

## When the token expires

Rotate it on 1Password.com (Developer → Service accounts → the account →
Rotate Token), save the new token, and store it on the remote again with the
`security add-generic-password -U` lines above. Vault grants and references
carry over. Rotate **before** the expiry: whether an already expired token can
still be rotated was not verified.

## What this does not protect against

The token sits where any process running as you can read it — `security` reads
an item it created without asking, and the file is yours. The keychain keeps it
out of backups, `grep` and file sync; it does not keep it from a malicious
dependency or an agent acting on injected instructions. Claude Code's shell
snapshot includes `op()`, so an agent on such a machine reads the vault as
well. What limits the damage is the vault: keep in it only keys that machine
uses, scope each key narrowly, and leave production and billing credentials
behind the desktop app's approval.

## Failure modes

Each ends with `op` running without the token and waiting on the desktop app,
which over ssh looks like a hang.

| Cause | What you see |
| --- | --- |
| Keychain locked or not readable from the session | A two-line warning on stderr naming `security unlock-keychain`. Only when the file has no token either |
| Token stored truncated | `failed to DecodeSACredentials` from `op` |
| Token expired or revoked | An authentication error from `op` |

## op.test.zsh

`op` and `security` are stubs on `PATH`. The `security` stub is a one-item
keychain that answers only for the service and account named above, so a lookup
under another name fails the same cases a missing token does. `$OSTYPE` is a
plain parameter, so the macOS and Linux branches both run on either platform.

The cases that earn their keep:

- **Linux never asks the keychain.** `security` does not exist there, and the
  lookup's `2>/dev/null` would hide the `command not found` on every call.
- **An unreadable keychain is reported.** Exit 44 is "no such item", the normal
  answer on a machine without a token, and stays silent; anything else warns.
- **The token is not left in the shell**, which is the reason for a function
  instead of an export.
- **No helper starts with a single `_`** (see [README.md](README.md#no-helper-function-starts-with-a-single-_)),
  with a second check that the list of defined functions is not empty — the
  first passes on an empty list.

Confirmed red against a copy without the `$OSTYPE` guard, one that never
warns, and one that exports the token: one case fails for each.
