local wezterm = require 'wezterm'
local act = wezterm.action

local is_windows = wezterm.target_triple:find('windows') ~= nil

-- Default shell: macOS uses Homebrew zsh; on Windows launch zsh inside
-- WSL's default distro from $HOME.
-- Why the full Linuxbrew path: wsl.exe -e bypasses login shells and
-- only inherits /etc/environment's PATH, which does not include
-- /home/linuxbrew/.linuxbrew/bin. A bare `zsh` therefore would not
-- resolve. Once zsh -l starts, zsh/path.zsh adds Linuxbrew to PATH.
-- This path matches install_or_upgrade_login_shell in bin/init/wsl.sh.
local default_prog
if is_windows then
  default_prog = { 'wsl.exe', '--cd', '~', '--', '/home/linuxbrew/.linuxbrew/bin/zsh', '-l' }
else
  default_prog = { '/opt/homebrew/bin/zsh', '--login' }
end

-- Open links and immediately refocus WezTerm so consecutive
-- Cmd+Clicks work without needing a plain click in between.
-- NOTE: open-uri only fires for CompleteSelectionOrOpenLinkAtMouseCursor,
-- NOT for OpenLinkAtMouseCursor (see mouse_bindings below).
-- macOS only: uses /usr/bin/open and osascript. On Windows we leave
-- open-uri unhandled so WezTerm's default ShellExecute path runs.
if not is_windows then
  wezterm.on('open-uri', function(_window, _pane, uri)
    wezterm.run_child_process({ '/usr/bin/open', uri })
    -- Refocus WezTerm after the browser steals focus.
    -- Runs in a background subshell so it doesn't block the UI.
    wezterm.run_child_process({
      '/bin/sh', '-c',
      "(sleep 0.4; osascript -e 'tell application \"WezTerm\" to activate') &",
    })
    return false
  end)
end

-- Raise the OS window that owns a pane, on demand from outside WezTerm.
-- `wezterm cli activate-tab` only switches the tab *within* its window; it never
-- brings that window forward, so a cross-window jump from bin/agent-sidebar
-- (--go) lands on a tab the user cannot see. As of 20240203 the CLI has no
-- window-focus verb and window:focus() is Lua-only, so user-var-changed is the
-- only door in. The sidebar writes the OSC 1337 SetUserVar sequence straight to
-- the target pane's tty, which makes `window` below the window that owns that
-- pane.
-- Receive a document forwarded by `read-doc` running inside an ssh session and
-- render it HERE. Inside ssh, read-doc cannot call open(1) — that would launch
-- a browser on the far end, where nobody is looking — so it writes the source
-- to the terminal as OSC 1337 SetUserVar and this side does the rendering.
--
-- The SOURCE crosses the wire, not the HTML: the remote then needs no pandoc,
-- and read-doc/style.css on THIS machine stays the single source of truth for
-- the typography rather than whichever checkout the far end happens to have.
--
-- Note the trust boundary this opens. Any process that can write to a pane —
-- including `cat` on a file from somewhere else — can now cause a file write
-- and a browser launch here. That is the same class of exposure as the OSC 52
-- clipboard writes tmux is already configured to forward, but the action is
-- larger, so the name is stripped to a bare filename and the body is capped.
local READ_DOC_MAX = 1024 * 1024

wezterm.on('user-var-changed', function(window, pane, name, value)
  if name == 'focus_window' then
    window:focus()
    return
  end

  -- bin/tmux-open-github on a remote sends the URL of its PR or repository
  -- here, since a browser opened over there is one nobody sees. Any process
  -- that can write to a pane can set this, so only a github.com https URL is
  -- opened, and only one with no whitespace or control characters in it.
  if name == 'open_url' then
    if value:match('^https://github%.com/[^%s%c]*$') then
      wezterm.open_with(value)
    else
      wezterm.log_error('open_url: rejected ' .. value:sub(1, 200))
    end
    return
  end

  if name ~= 'read_doc' then
    return
  end

  -- Payload is "<basename>\n<content>"; the name travels so the extension
  -- survives, which is what drives read-doc's language detection and title.
  local doc_name, body = value:match('^([^\n]*)\n(.*)$')
  if not doc_name or #body == 0 or #body > READ_DOC_MAX then
    wezterm.log_error('read_doc: rejected payload')
    return
  end

  -- Strip path separators and control characters rather than allow-listing
  -- word characters: an allow-list would mangle every Japanese filename,
  -- while removing "/" and C0 is what actually prevents escaping the dir.
  doc_name = doc_name:gsub('[/%z\1-\31]', '_'):sub(1, 120)
  if doc_name == '' or doc_name:match('^%.+$') then
    doc_name = 'document.md'
  end

  local dir = (os.getenv('TMPDIR') or '/tmp') .. '/read-doc-inbox'
  -- Synchronous: the write below must not race the directory's creation.
  wezterm.run_child_process({ '/bin/mkdir', '-p', dir })

  local path = dir .. '/' .. doc_name
  local f = io.open(path, 'wb')
  if not f then
    wezterm.log_error('read_doc: cannot write ' .. path)
    return
  end
  f:write(body)
  f:close()

  -- Backgrounded: read-doc shells out to pandoc and then to open(1), which is
  -- far too slow to run on the UI thread.
  --
  -- Spawned through sh purely to repair PATH. A GUI app on macOS inherits the
  -- launchd environment -- /usr/bin:/bin:/usr/sbin:/sbin -- with no Homebrew
  -- prefix, so read-doc launched straight from here cannot find pandoc and
  -- dies with "pandoc not found in PATH" where nothing shows the message.
  -- background_child_process takes no env argument, hence the wrapper.
  wezterm.background_child_process({
    '/bin/sh', '-c',
    'PATH="/opt/homebrew/bin:/usr/local/bin:$PATH" exec "$1" "$2"',
    'read-doc',
    wezterm.home_dir .. '/.local/bin/read-doc',
    path,
  })
end)

-- Tab colour as the ssh indicator.
--
-- tmux's set-titles-string prefixes a remote pane's title with "≫" (see
-- .tmux.conf). That is correct but nearly invisible: one narrow glyph in a row
-- of text, marking the one fact worth noticing at a glance -- that everything
-- typed in this tab lands on another machine. Colour carries it on its own, on
-- the same purple the tmux status bar and pane border use -- so the marker is
-- dropped from the label and nothing is put in its place. A word ("SSH") would
-- say the same thing the colour already says while costing width in the one
-- place there is least of it: tab titles are what gets truncated first.
--
-- Non-ssh tabs return a plain string, which is what the default renderer
-- produces, so their appearance is unchanged. Returning the string rather than
-- nil keeps that a decision made here instead of a fallback being relied on.
local SSH_TAB_MARK = '≫'
-- Everforest dark hard: purple (#d699b6) on bg_purple (#463f48) for the tab in
-- front; a dimmed pair for the ones behind, so "which tab am I in" still reads
-- after "which of these are remote". bin/agent-sidebar tags ssh tabs in
-- SSH_TAB_ACTIVE too (ssh_tag), as an escape sequence: change both together.
local SSH_TAB_ACTIVE = { bg = '#463f48', fg = '#d699b6' }
local SSH_TAB_INACTIVE = { bg = '#332c36', fg = '#a88fa3' }

-- Agent sidebar (bin/agent-sidebar, bin/agent-sidebar.md): a narrow pane on the
-- left of every tab listing every tab of every window with its Claude agents.
--
-- WezTerm has no window-level sidebar, only panes inside a tab, so "a sidebar"
-- is one pane per tab: SUPER+b adds or removes it in every tab at once, and
-- update-status adds it to a tab opened while it is on. The script sets this
-- title and the agent_sidebar user var; either marks a sidebar pane.
local SIDEBAR_TITLE = 'agent-sidebar'
-- The width, and its maximum. Cells, not a fraction: the list has a natural
-- width, the window does not, so a wide window does not widen it.
local SIDEBAR_COLS = 40
-- A window too narrow for both gives way on the sidebar's side: it shrinks so
-- the tab's own pane keeps this many cells...
local SIDEBAR_MAIN_MIN_COLS = 40
-- ...but never under this share of the tab, or a small window would squeeze it
-- to nothing (it takes effect below about 48 columns).
local SIDEBAR_MIN_PCT = 15

-- One column of the tab goes to the divider.
local function sidebar_width(tab_cols)
  local fit = tab_cols - 1 - SIDEBAR_MAIN_MIN_COLS
  local floor = math.ceil(tab_cols * SIDEBAR_MIN_PCT / 100)
  return math.max(1, math.min(SIDEBAR_COLS, math.max(fit, floor)))
end
-- Through sh to repair PATH, as read-doc below: a GUI app on macOS inherits
-- launchd's PATH, with no Homebrew prefix for the tmux, fzf and jq it runs.
local SIDEBAR_ARGS = {
  '/bin/sh', '-c',
  'PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH" exec agent-sidebar',
}

local function sidebar_on()
  return wezterm.GLOBAL.agent_sidebar_on == true
end

-- The sidebar pane of a mux tab, or nil. The id recorded at split time covers
-- the moment before the script has set its title: without it, the next
-- update-status would find no sidebar there and split a second one.
local function sidebar_of(tab)
  local spawned = wezterm.GLOBAL['agent_sidebar_' .. tab:tab_id()]
  for _, p in ipairs(tab:panes()) do
    if p:pane_id() == spawned
      or p:get_title() == SIDEBAR_TITLE
      or p:get_user_vars().agent_sidebar == '1' then
      return p
    end
  end
  return nil
end

local function main_of(tab)
  local side = sidebar_of(tab)
  local active
  for _, info in ipairs(tab:panes_with_info()) do
    if not side or info.pane:pane_id() ~= side:pane_id() then
      if info.is_active then
        return info.pane
      end
      active = active or info.pane
    end
  end
  return active
end

local function add_sidebar(tab)
  if sidebar_of(tab) then
    return
  end
  local main = main_of(tab)
  if not main then
    return
  end
  local side = main:split {
    direction = 'Left',
    top_level = true,
    size = sidebar_width(tab:get_size().cols),
    args = SIDEBAR_ARGS,
  }
  wezterm.GLOBAL['agent_sidebar_' .. tab:tab_id()] = side:pane_id()
  -- Adding the sidebar must not take the keyboard from whatever you were in.
  main:activate()
end

-- `wezterm cli` against this GUI, in the background. --no-auto-start: should
-- the GUI socket not be found, fail rather than start a mux server of its own
-- (wezterm_cli_once resends a call every CLI_RESEND_SECS until the mux catches
-- up, so a missing socket would otherwise start a server again and again).
local function wezterm_cli(args)
  local argv = { wezterm.executable_dir .. '/wezterm', 'cli', '--no-auto-start' }
  for _, a in ipairs(args) do
    table.insert(argv, a)
  end
  wezterm.background_child_process(argv)
end

-- Seconds a CLI call on a pane is left to land before the same call is sent
-- again. The calls are fire-and-forget, and the mux still shows the old state
-- until one lands, so every update-status meanwhile sent it again; and
-- update-status fires far more often than once a second while tabs are
-- closing. Quitting with 13 tabs left holding only their sidebars once sent
-- ~370 `kill-pane`s in one second, each a process connecting to this GUI,
-- and WezTerm stopped responding (bin/agent-sidebar.md).
local CLI_RESEND_SECS = 3

-- wezterm_cli for one verb on one pane, sent at most once per CLI_RESEND_SECS.
-- In wezterm.GLOBAL, as agent_sidebar_<tab> is: a local is lost whenever the
-- config reloads, and WezTerm reloads it on every save of this file.
local function wezterm_cli_once(verb, pane_id, args)
  local key = 'sidebar_cli_' .. verb .. '_' .. pane_id
  local now = os.time()
  local sent = wezterm.GLOBAL[key]
  if sent and now - sent < CLI_RESEND_SECS then
    return
  end
  wezterm.GLOBAL[key] = now
  local argv = { verb, '--pane-id', tostring(pane_id) }
  for _, a in ipairs(args or {}) do
    table.insert(argv, a)
  end
  wezterm_cli(argv)
end

-- Closes exactly this pane, by id. Not CloseCurrentPane through
-- perform_action: that closes the window's *focused* pane whatever pane it is
-- handed, so turning the sidebar off (one call per tab) closed the tmux pane
-- of the focused tab again and again, tab after tab, detaching their sessions.
local function close_pane(pane)
  wezterm_cli_once('kill-pane', pane:pane_id())
end

-- Puts a tab's sidebar back to sidebar_width, every tick: WezTerm rescales
-- every split when the window's size or DPI changes (moving it between
-- displays), so sidebars split at different moments drifted to different
-- widths, down to 10 cells, which read as closed. Through the CLI because the Lua
-- API can resize a pane only through AdjustPaneSize, which acts on the active
-- tab's active pane; `adjust-pane-size --pane-id` reaches a sidebar in any tab
-- and leaves the focus where it is. The sidebar is the first child of the
-- tab's root split (top_level), so Right widens it and Left narrows it. A
-- zoomed tab is left alone: its panes' sizes are the zoom's, not the split's.
local function hold_sidebar_width(tab, side)
  local width
  for _, info in ipairs(tab:panes_with_info()) do
    if info.is_zoomed then
      return
    end
    if info.pane:pane_id() == side:pane_id() then
      width = info.width
    end
  end
  if not width then
    return
  end
  local delta = sidebar_width(tab:get_size().cols) - width
  if delta == 0 then
    return
  end
  wezterm_cli_once('adjust-pane-size', side:pane_id(), {
    '--amount', tostring(math.abs(delta)), delta > 0 and 'Right' or 'Left',
  })
end

local function toggle_sidebar()
  local on = not sidebar_on()
  wezterm.GLOBAL.agent_sidebar_on = on
  for _, mux_window in ipairs(wezterm.mux.all_windows()) do
    for _, tab in ipairs(mux_window:tabs()) do
      if on then
        add_sidebar(tab)
      else
        local side = sidebar_of(tab)
        if side then
          close_pane(side)
        end
      end
    end
  end
end

-- Called from update-status for the focused window, about once a second but
-- many times a second while tabs close (so no unthrottled process here): put
-- a sidebar into a tab opened since it was turned on, hold every sidebar's
-- width, and close a tab whose own pane has gone (tmux exited) and left only
-- its sidebar behind -- that tab would otherwise stay open showing a list and
-- nothing else. Only this window's tabs: another window's sidebars are put
-- right once it has the focus.
local function maintain_sidebars(window)
  -- A window being closed still gets update-status after the mux has dropped
  -- it, and tabs() then raises "window id N not found in mux".
  local ok, tabs = pcall(function()
    return window:mux_window():tabs()
  end)
  if not ok then
    return
  end
  for _, tab in ipairs(tabs) do
    local side = sidebar_of(tab)
    if side and #tab:panes() == 1 then
      close_pane(side)
    elseif side then
      hold_sidebar_width(tab, side)
    elseif sidebar_on() then
      add_sidebar(tab)
    end
  end
end

-- What WezTerm itself would show: an explicitly set tab title, else the active
-- pane's title (which under tmux is set-titles-string). When the sidebar has
-- the focus, the tab's own pane's title instead, or every tab you click into
-- the sidebar of would be renamed "agent-sidebar".
local function tab_label(tab)
  local explicit = tab.tab_title
  if explicit and #explicit > 0 then
    return explicit
  end
  local title = tab.active_pane.title or ''
  if title == SIDEBAR_TITLE then
    local mux_tab = wezterm.mux.get_tab(tab.tab_id)
    local main = mux_tab and main_of(mux_tab)
    if main then
      return main:get_title() or ''
    end
  end
  return title
end

-- A tab is named `<project>:<session>` per pane, commas between panes
-- (bin/tmux-pane-titles, bin/agent-label.md). The session part says which of a
-- project's tabs this is, so it is worth its width only when there is more than
-- one: a project that every WezTerm tab, in every window and over ssh, shows
-- with one session is named by the project alone. Decided here, not in tmux,
-- because only this side sees every tab; a remote host knows its own only.
--
-- The same rule is written in bin/agent-sidebar (collapse), which names the
-- same tabs: change both together.
--
-- The glyphs set-titles-string puts in front of the name, and the ssh marker
-- before a remote title (whose own glyphs follow it), are kept as they are.
-- The glyphs are agent-state.sh glyph_of's spelling, separators included;
-- every copy of it is listed in the comment there.
local TITLE_LEAD = { '🛑', '🟢', '▶ ', SSH_TAB_MARK, ' ' }

local function split_lead(title)
  local i = 1
  while true do
    local moved = false
    for _, lead in ipairs(TITLE_LEAD) do
      if title:sub(i, i + #lead - 1) == lead then
        i = i + #lead
        moved = true
        break
      end
    end
    if not moved then
      return title:sub(1, i - 1), title:sub(i)
    end
  end
end

local function each_entry(body, fn)
  for entry in body:gmatch('[^,]+') do
    fn(entry)
  end
end

-- The tab's name as WezTerm shows it, from the mux side: what tab_label does
-- for the tab being drawn.
local function mux_tab_title(tab)
  local explicit = tab:get_title()
  if explicit and #explicit > 0 then
    return explicit
  end
  local main = main_of(tab)
  return main and main:get_title() or ''
end

-- project -> set of the sessions shown for it, over every tab. An entry with
-- no ":" (a project on its trunk with no agent, or a directory) counts as a
-- session of its own, so `dotfiles` beside `dotfiles:x` keeps the `:x`.
-- Rebuilt at most once a second: format-tab-title runs per tab per redraw.
local sessions_cache = { at = -1, by_project = {} }
local function project_sessions()
  local now = os.time()
  if sessions_cache.at == now then
    return sessions_cache.by_project
  end
  local by_project = {}
  for _, mux_window in ipairs(wezterm.mux.all_windows()) do
    for _, tab in ipairs(mux_window:tabs()) do
      local _, body = split_lead(mux_tab_title(tab))
      each_entry(body, function(entry)
        if entry == SSH_TAB_MARK then
          return
        end
        local p, s = entry:match('^([^:%s]+):(%S+)$')
        p = p or entry
        by_project[p] = by_project[p] or {}
        by_project[p][s or ''] = true
      end)
    end
  end
  sessions_cache = { at = now, by_project = by_project }
  return by_project
end

local function collapse(title)
  local lead, body = split_lead(title)
  local by_project = project_sessions()
  local out = {}
  each_entry(body, function(entry)
    local p = entry:match('^([^:%s]+):%S+$')
    if p and by_project[p] and next(by_project[p], next(by_project[p])) == nil then
      entry = p
    end
    table.insert(out, entry)
  end)
  return lead .. table.concat(out, ',')
end

wezterm.on('format-tab-title', function(tab, _tabs, _panes, _config, _hover, max_width)
  local title = collapse(tab_label(tab))
  if not title:find(SSH_TAB_MARK, 1, true) then
    return wezterm.truncate_right(title, max_width)
  end
  -- Replace with a space, then collapse: the marker can sit behind an agent
  -- state glyph ("❓≫ main"), and deleting it outright would glue the two
  -- together.
  title = title:gsub(SSH_TAB_MARK, ' '):gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
  local colors = tab.is_active and SSH_TAB_ACTIVE or SSH_TAB_INACTIVE
  return {
    { Background = { Color = colors.bg } },
    { Foreground = { Color = colors.fg } },
    { Attribute = { Intensity = tab.is_active and 'Bold' or 'Normal' } },
    { Text = wezterm.truncate_right(' ' .. title .. ' ', max_width) },
  }
end)


-- How many Claude Code agents are blocked on you, in the tab bar's right edge.
--
-- The glyph is already on every tab that has one (tmux's set-titles-string
-- concatenates @claude_glyph per pane -- see root/.claude/hooks/agent-state.md),
-- so this adds three things the tab bar cannot: one FIXED place to look instead
-- of a row of titles that move and shrink as tabs come and go, a COUNT, and the
-- key. It also spans every WezTerm window, where the tab bar only ever shows
-- its own -- a red tab in a window behind this one is otherwise invisible.
--
-- It is derived from the tab titles rather than from tmux, and that is the
-- whole reason it can exist: the alternative is status-interval polling a #()
-- subprocess, which is exactly what agent-state.sh's pane-option design was
-- built to avoid (tmux formats have no loop over panes outside the current
-- window, so a global count cannot be a format at all). Reading titles WezTerm
-- already holds costs no process and no tmux round-trip, so it is affordable on
-- update-status (about once a second, many times a second while tabs close). The cost of deriving it from the rendering is that
-- this agrees with the tab bar by construction, including when the tab bar is
-- wrong -- which is the direction worth being wrong in for an indicator whose
-- only job is to explain what the tabs are showing.
--
-- Counted per occurrence, not per tab: a tmux window with two blocked panes
-- reads "🛑🛑 name", and "2" is the honest answer to how many agents want you.
--
-- Nothing is shown at zero. An indicator that is always there is one the eye
-- stops seeing, which is the opposite of the point.
--
-- Must be the glyph root/.claude/hooks/agent-state.sh publishes for a blocked
-- state: a mismatch reads as zero, and zero draws nothing. agent-state.test.sh
-- reads this line and checks it.
local BLOCKED_GLYPH = '🛑'
-- Everforest red, matching what the glyph itself renders as.
local BLOCKED_FG = '#e67e80'
-- tmux's prefix (.tmux.conf) plus the key bound there. Spelled out rather than
-- shortened to "A": this line is read by someone who does not yet know the key.
local BLOCKED_HINT = 'C-q A'

local function blocked_agents()
  local n = 0
  for _, mux_window in ipairs(wezterm.mux.all_windows()) do
    for _, tab in ipairs(mux_window:tabs()) do
      for _, pane in ipairs(tab:panes()) do
        -- Byte-wise gmatch is safe here: every byte of this glyph is >= 0x80,
        -- so none of them is a Lua pattern metacharacter.
        for _ in (pane:get_title() or ''):gmatch(BLOCKED_GLYPH) do
          n = n + 1
        end
      end
    end
  end
  return n
end

wezterm.on('update-status', function(window, _pane)
  maintain_sidebars(window)
  local n = blocked_agents()
  if n == 0 then
    window:set_right_status('')
    return
  end
  window:set_right_status(wezterm.format({
    { Foreground = { Color = BLOCKED_FG } },
    { Attribute = { Intensity = 'Bold' } },
    { Text = string.format(' %s %d  %s ', BLOCKED_GLYPH, n, BLOCKED_HINT) },
  }))
end)


local keys = {
  { mods = "CTRL", key = "q", action=wezterm.action{ SendString="\x11" } },
  -- Ctrl+T で現在のディレクトリを保持して新しいタブを開く
  -- OSC 7 (zsh/directory.zsh) + allow-passthrough (.tmux.conf) で CWD を取得
  { mods = "CTRL", key = "t", action = wezterm.action_callback(function(window, pane)
    local cwd_url = pane:get_current_working_dir()
    if cwd_url then
      window:perform_action(act.SpawnCommandInNewTab {
        cwd = cwd_url.file_path,
      }, pane)
    else
      window:perform_action(act.SpawnTab 'CurrentPaneDomain', pane)
    end
  end)},
  -- Agent sidebar (bin/agent-sidebar.md): SUPER+b shows or hides it in every
  -- tab. It is mouse only, so no key moves the keyboard into it. Not a C-q
  -- chord: tmux owns that prefix, which is why WezTerm's leader is commented
  -- out below.
  { mods = "SUPER", key = "b", action = wezterm.action_callback(function(_window, _pane)
    toggle_sidebar()
  end)},
  -- Cmd+W で現在のtmux windowを閉じる
  { mods = "CMD", key = "w", action = wezterm.action.PromptInputLine {
    description = 'Close tmux window? (y/n)',
    action = wezterm.action_callback(function(window, pane, line)
      if line == 'y' or line == 'Y' then
        -- tmux root table に割り当てた F12 を送る。
        -- 文字列送信しないため、vim や実行中プロセスでも漏れない。
        window:perform_action(act.SendKey { key = 'F12' }, pane)
      end
    end),
  }},
  -- tmux を利用するので今は利用していない
  -- 分割
  -- { mods = "LEADER", key = "v", action = wezterm.action { SplitHorizontal = { domain = "CurrentPaneDomain" } }, },
  -- { mods = "LEADER", key = "s", action = wezterm.action { SplitVertical = { domain = "CurrentPaneDomain" } }, },
  -- { mods = "LEADER", key = "w", action = wezterm.action.CloseCurrentPane { confirm = true } },
  -- 移動
  -- { mods = "LEADER", key = 'h', action = wezterm.action.ActivatePaneDirection 'Left' },
  -- { mods = "LEADER", key = 'j', action = wezterm.action.ActivatePaneDirection 'Down' },
  -- { mods = "LEADER", key = 'k', action = wezterm.action.ActivatePaneDirection 'Up' },
  -- { mods = "LEADER", key = 'l', action = wezterm.action.ActivatePaneDirection 'Right' },
  -- リサイズ
  -- { mods = "LEADER|SHIFT", key = 'h', action = wezterm.action.AdjustPaneSize { 'Left', 15 } },
  -- { mods = "LEADER|SHIFT", key = 'j', action = wezterm.action.AdjustPaneSize { 'Down', 15 } },
  -- { mods = "LEADER|SHIFT", key = 'k', action = wezterm.action.AdjustPaneSize { 'Up', 15 } },
  -- { mods = "LEADER|SHIFT", key = 'l', action = wezterm.action.AdjustPaneSize { 'Right', 15 } },
  -- コピーモード
  -- { mods = "LEADER", key = 'u', action = wezterm.action.ActivateCopyMode },
}

-- Windows 流儀の Ctrl+C / Ctrl+V を有効化。WezTerm のデフォルトは Ctrl+Shift+C /
-- Ctrl+Shift+V だが、Windows ユーザーには馴染みが薄い。Ctrl+C は選択がある
-- ときだけコピーし、無ければ通常通り SIGINT を送るので vim や実行中プロセス
-- を壊さない。macOS では Cmd+C/V がデフォルトなので Windows ターゲット時のみ。
-- Windows: Ctrl+C/V for copy/paste (macOS uses Cmd+C/V natively).
-- Ctrl+C copies when there is a terminal selection; otherwise SIGINT is
-- sent so vim/shell Ctrl+C still works.  Ctrl+V always pastes — vim's
-- visual-block mode is accessible via Ctrl+Q instead.
if is_windows then
  table.insert(keys, { mods = 'CTRL', key = 'c', action = wezterm.action_callback(function(window, pane)
    local sel = window:get_selection_text_for_pane(pane)
    if sel ~= '' then
      window:perform_action(act.CopyTo 'Clipboard', pane)
      window:perform_action(act.ClearSelection, pane)
    else
      window:perform_action(act.SendKey { key = 'c', mods = 'CTRL' }, pane)
    end
  end) })
  table.insert(keys, { mods = 'CTRL', key = 'v', action = act.PasteFrom 'Clipboard' })
end

return {
  -- $TERM value advertised to the shell (and tmux).
  -- tmux's terminal-overrides in .tmux.conf match this value to enable
  -- RGB (true color) and OSC 52 clipboard forwarding.
  term = 'xterm-256color',

  default_prog = default_prog,

  window_padding = {
    left = 0,
    right = 0,
    top = 0,
    bottom = 0,
  },

  font = wezterm.font_with_fallback({
    {family = 'JetBrains Mono', weight = 'Medium', harfbuzz_features = {'calt=0', 'clig=0', 'liga=0'} },
    {family = 'JetBrains Mono', weight = 'Medium', italic = true, harfbuzz_features = {'calt=0', 'clig=0', 'liga=0'} },
    {family = 'Hiragino Kaku Gothic ProN', weight = 'Medium'},
    {family = 'Apple Color Emoji'},
  }),
  font_size = 13,
  line_height = 1.2,

  -- Terminal-level color palette. WezTerm uses this to render all output.
  -- Keep in sync with Neovim's colorscheme (vim/color.vim) so that
  -- ANSI colors and UI chrome share a consistent look.
  color_scheme = 'Everforest Dark (Gogh)',

  -- Ask before every tab/window close, not only when something "stateful" runs.
  -- The tab's × button, a middle-click on a tab, Ctrl+Shift+W and the window's
  -- close button all prompt only when a pane runs a process NOT in this list,
  -- and the default list holds zsh and tmux -- which is all a tab here ever
  -- runs, so every one of those closed silently. Empty means always ask.
  -- (Cmd+W is our own PromptInputLine and Cmd+Q is governed by
  -- window_close_confirmation; neither reads this list.)
  skip_close_confirmation_for_processes_named = {},

  show_tab_index_in_tab_bar = false,
  tab_max_width = 160,
  -- Disable two-finger swipe / mouse wheel over the tab bar from switching
  -- tabs. macOS trackpad swipes are easy to trigger accidentally.
  mouse_wheel_scrolls_tabs = false,
  window_frame = {
    font_size = 11.5,
    font = wezterm.font({ family = 'JetBrains Mono', weight = 'Medium', stretch = 'Expanded' }),
  },

  scrollback_lines = 100000,
  max_fps = 120,
  front_end = 'WebGpu',

  default_cursor_style = 'SteadyBlock',
  force_reverse_video_cursor = true,

  audible_bell = "SystemBeep",
  visual_bell = {
    fade_in_function = 'EaseIn',
    fade_in_duration_ms = 150,
    fade_out_function = 'EaseOut',
    fade_out_duration_ms = 150,
  },
  colors = {
    visual_bell = '#202020',
  },

  -- https://github.com/wez/wezterm/issues/2630
  -- tmux を利用するので今は利用していない
  -- leader = { key = 'q', mods = 'CTRL', timeout_milliseconds = 1000 },

  keys = keys,

  -- Let the click that focuses a window through to the pane. The default on
  -- macOS spends it on the focus, so the first click on a row of the agent
  -- sidebar in the other window went nowhere (bin/agent-sidebar.md). It holds
  -- for every pane: a right click that focuses the window also pastes.
  swallow_mouse_click_on_window_focus = false,

  -- Cmd bypasses tmux mouse reporting so Cmd+Click can open links
  bypass_mouse_reporting_modifiers = 'SUPER',

  mouse_bindings = {
    {
        event = { Down = { streak = 1, button = 'Right' } },
        mods = 'NONE',
        action = wezterm.action.PasteFrom 'Clipboard',
    },
  },
}
