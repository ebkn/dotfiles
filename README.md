# ebkn's dotfiles

Personal dotfiles for macOS, Linux, and Windows.

## Install

```sh
# macOS
zsh <(curl -fsSL -H 'Accept: application/vnd.github.raw' https://api.github.com/repos/ebkn/dotfiles/contents/bin/init/bootstrap-macos.sh)
```

```sh
# Ubuntu
bash <(curl -fsSL -H 'Accept: application/vnd.github.raw' https://api.github.com/repos/ebkn/dotfiles/contents/bin/init/bootstrap-ubuntu.sh)
```

```sh
# WSL2 (CLI environment inside WSL)
bash <(curl -fsSL -H 'Accept: application/vnd.github.raw' https://api.github.com/repos/ebkn/dotfiles/contents/bin/init/bootstrap-wsl.sh)
```

The three scripts above ask for a GitHub login (`gh auth login`) before
Homebrew installs anything: they verify every bottle's build attestation, and
Homebrew cannot do that without GitHub credentials. Setting
`HOMEBREW_GITHUB_API_TOKEN` beforehand skips the prompt.

```powershell
# Windows (GUI apps via winget — run in PowerShell on the Windows host)
powershell.exe -ExecutionPolicy Bypass -File ~/dotfiles/bin/init/windows.ps1
```

## What's included

- **Zsh** — modular config in `zsh/`, plugins via [Zinit](https://github.com/zdharma-continuum/zinit)
- **Neovim** — plugins via [lazy.nvim](https://github.com/folke/lazy.nvim), config in `vim/`
- **Tmux / WezTerm** — terminal multiplexer and emulator configs
- **Homebrew** — dependency lists split by category in `brewfiles/`
- **Git / Cursor / Claude Code** — editor and tool settings

## SSH agent on WSL

WSL reuses the **Windows** OpenSSH agent instead of running its own. Windows
keeps added keys DPAPI-encrypted under `HKCU` and reloads them when the service
starts, so a key passphrase is entered once and survives reboots — the closest
equivalent to macOS's login keychain. A `socat` + `npiperelay` relay
(`ssh-agent-relay.service`) exposes the agent's named pipe at
`~/.ssh/agent.sock`, which `.zshenv` points `SSH_AUTH_SOCK` at.

`bin/init/wsl.sh` sets up the relay, but the key itself must be registered on
the Windows host once:

```powershell
Get-Service ssh-agent | Set-Service -StartupType Automatic
Start-Service ssh-agent
ssh-add $env:USERPROFILE\.ssh\<key>
```

Verify from WSL with `ssh-add -l`. Hosts without the relay fall back to
`keychain`, which only shares an agent until the WSL instance shuts down.

## Tmux Keybindings

Prefix: `C-q`

### Session

| Key | Action |
|-----|--------|
| `C-q N` | Create new session |

### Window

| Key | Action |
|-----|--------|
| `F12` | Kill current window (no prefix) |
| `C-q v` | Split vertically (side by side) |
| `C-q s` | Split horizontally (top/bottom) |

### Pane

| Key | Action |
|-----|--------|
| `C-q h/j/k/l` | Select pane (left/down/up/right) |
| `C-q H/J/K/L` | Resize pane (repeatable) |
| `C-q q` | Kill pane (with confirmation) |
| `C-q p` | Popup terminal (80%x80%) |
| `C-q t` | Popup tig (80%x80%) |
| `C-q g` | Open GitHub PR/repo in browser |

### URL (fzf-url)

| Key | Action |
|-----|--------|
| `C-q B` | Browse: pick a URL with fzf and open it (`C-q b` is the agent sidebar) |
| `C-y` (in fzf) | Copy URL to clipboard instead of opening |

### Copy Mode

| Key | Action |
|-----|--------|
| `C-q u` | Enter copy mode |
| `v` | Begin selection |
| `y` / `M-c` | Copy to clipboard (pbcopy) |
| `Escape` / `C-c` | Exit copy mode |

### Session Persistence (resurrect + continuum)

Sessions are auto-saved every 3 minutes and auto-restored on tmux server start.
Saves include session/window/pane layout, working directories, and running commands.
Files are stored in `~/.local/share/tmux/resurrect/`.

| Key | Action |
|-----|--------|
| `C-q C-s` | Manual save |
| `C-q C-r` | Manual restore |

### Nested Tmux (SSH)

| Key | Action |
|-----|--------|
| `C-q C-q` | Send prefix to inner tmux |

## WezTerm Keybindings

| Key | Action |
|-----|--------|
| `C-t` | New tab (inherits current directory) |
| `Cmd-w` | Close tmux window (with confirmation) |
| `Cmd-Click` | Open link under cursor |
| `Right-Click` | Paste from clipboard |

## Neovim Keybindings

### Movement

| Key | Action |
|-----|--------|
| `j` / `k` | Move by display lines (not physical lines) |

### Window

| Key | Action |
|-----|--------|
| `sh/sj/sk/sl` | Select window (left/down/up/right) |
| `ss` | Split horizontally |
| `sv` | Split vertically |
| `sq` | Close window |
| `s+` / `s-` | Resize height (±10) |
| `s>` / `s<` | Resize width (±10) |
| `s=` | Equalize window sizes |

### Insert Mode (Emacs-style)

| Key | Action |
|-----|--------|
| `C-p` / `C-n` | Up / Down |
| `C-b` / `C-f` | Left / Right |
| `C-a` / `C-e` | Home / End |
| `C-d` | Delete |

### File Navigation (fzf)

| Key | Action |
|-----|--------|
| `C-f` | Find files |
| `C-g` | Ripgrep search |
| `C-b` | Open buffers |
| `C-d` | Diagnostics list |
| `C-e` | Outline (symbols) |
| `<space>c` | CoC commands |

### File Explorer (fern)

| Key | Action |
|-----|--------|
| `C-s` | Toggle sidebar |
| `l` / `h` | Expand / Collapse |
| `N` | New file |
| `D` | Delete |
| `c` / `m` | Copy / Move |
| `R` | Reload |

### LSP (coc.nvim)

| Key | Action |
|-----|--------|
| `gd` | Go to definition |
| `gy` | Go to type definition |
| `gi` | Go to implementation |
| `gr` | Show references |
| `ca` | Code action |
| `ga` (visual) | Code action (selection) |
| `rn` | Rename symbol |

### Completion

| Key | Action |
|-----|--------|
| `CR` | Accept completion |

### Search (hlslens)

| Key | Action |
|-----|--------|
| `n` / `N` | Next / Previous result (with lens) |
| `*` / `#` | Search word forward / backward |
| `<leader>l` | Clear search highlight |

### Text Editing

| Key | Action |
|-----|--------|
| `sa` / `sd` / `sr` | Add / Delete / Replace surrounding |
| `C-a` | Wrap/unwrap arguments |
| `<leader>gh` | Open current line in GitHub |
