local util = require("modules.util")
local nmap = util.nmap
local center = util.center
local map_terminal_edit = util.map_terminal_edit
local map_write = util.map_write
local SPINNER_FRAMES = util.SPINNER_FRAMES
local center_windows_with_buffer = util.center_windows_with_buffer

-- Inline suggestions via the official Copilot language server, exposed
-- through Neovim's native LSP client (nvim-lspconfig ships its config as
-- lsp/copilot.lua).  See :h lsp-copilot and :h lsp-inline_completion.
-- Requires `copilot-language-server` on $PATH:
--   npm install --global @github/copilot-language-server
local copilot_disabled_filetypes = { env = true, DressingInput = true }

-- nvim-lspconfig is deferred too, so enable after it loads
util.defer_for_directory(function()
  vim.lsp.enable("copilot")
end)

vim.api.nvim_create_autocmd("LspAttach", {
  group = vim.api.nvim_create_augroup("copilot-inline-completion", { clear = true }),
  callback = function(event)
    local client = vim.lsp.get_client_by_id(event.data.client_id)
    if not client or client.name ~= "copilot" then
      return
    end
    if copilot_disabled_filetypes[vim.bo[event.buf].filetype] then
      return
    end
    vim.lsp.inline_completion.enable(true, { bufnr = event.buf })
  end,
})

-- Accept the suggestion with Tab, falling back to a literal Tab otherwise.
vim.keymap.set("i", "<Tab>", function()
  if not vim.lsp.inline_completion.get() then
    return "<Tab>"
  end
end, { expr = true, desc = "Accept Copilot inline completion" })

if vim.g.started_by_firenvim then
  return
end

local claude_bufnr = nil
local claude_winid = nil
-- Main claude buffer per mode ("container" or "host"); claude_bufnr is the last opened one
local main_bufs = {}

vim.g.claude_running = false
vim.g.claude_generating = false
vim.g.claude_yes = false
local function ghostty_tab_title()
  local dir = vim.fn.getcwd()
  local check = dir
  while check ~= "/" do
    if vim.fn.isdirectory(check .. "/.git") == 1 then
      return vim.fn.fnamemodify(check, ":t")
    end
    check = vim.fn.fnamemodify(check, ":h")
  end
  local parts = vim.split(vim.fn.fnamemodify(dir, ":~"), "/", { trimempty = true })
  if #parts > 4 then
    parts = vim.list_slice(parts, #parts - 3)
  end
  return table.concat(parts, "/")
end

local spinner_frame = 1
local dot_timer = nil

local function set_ghostty_tab_marker(active)
  local title = ghostty_tab_title()
  if active then
    title = title .. " " .. SPINNER_FRAMES[spinner_frame]
  end
  io.stdout:write("\27]0;" .. title .. "\7")
  io.stdout:flush()
end

-- Deployed copy in ~/.config/nvim defines the same global.
---@diagnostic disable-next-line: duplicate-set-field
_G.ClaudeSetGenerating = function(active)
  active = active and true or false
  vim.g.claude_generating = active
  set_ghostty_tab_marker(active)
  vim.cmd("redrawstatus")

  if dot_timer then
    dot_timer:stop()
    dot_timer:close()
    dot_timer = nil
  end
  if active then
    dot_timer = vim.uv.new_timer()
    if dot_timer then
      dot_timer:start(
        200,
        200,
        vim.schedule_wrap(function()
          spinner_frame = (spinner_frame % #SPINNER_FRAMES) + 1
          set_ghostty_tab_marker(true)
        end)
      )
    end
  end
end

local function new_uuid()
  local template = "xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx"
  return (
    template:gsub("[xy]", function(c)
      local v = (c == "x") and math.random(0, 15) or math.random(8, 11)
      return string.format("%x", v)
    end)
  )
end

-- Auto-send <CR> to Claude Code terminal - a.k.a. no questions asked
local claude_yes_timer = nil
local function set_claude_yes(enabled)
  vim.g.claude_yes = enabled
  if claude_yes_timer then
    claude_yes_timer:stop()
    claude_yes_timer:close()
    claude_yes_timer = nil
  end
  if enabled then
    claude_yes_timer = vim.uv.new_timer()
    if claude_yes_timer then
      claude_yes_timer:start(
        1000,
        1000,
        vim.schedule_wrap(function()
          if claude_bufnr and vim.api.nvim_buf_is_valid(claude_bufnr) then
            vim.api.nvim_chan_send(vim.bo[claude_bufnr].channel, "\r")
          end
        end)
      )
    end
  end
end
vim.api.nvim_create_autocmd({ "InsertEnter", "TermEnter" }, {
  callback = function()
    if vim.bo.filetype == "claude-code" then
      set_claude_yes(false)
    end
  end,
  desc = "Disable claude auto-yes on insert mode",
})

-- Split-below claude buffer per source claude buffer
local below_bufs = {}

-- Claude buffer exists and its job still runs (jobwait -1)
local function claude_alive(buf)
  return buf and vim.api.nvim_buf_is_valid(buf) and vim.fn.jobwait({ vim.bo[buf].channel }, 0)[1] == -1
end

-- Nearest dir from cwd up that has .devcontainer/devcontainer.json
local function devcontainer_root()
  -- vim.fs.root returns the marker's dirname, so this is <root>/.devcontainer
  local dir = vim.fs.root(vim.fn.getcwd(), ".devcontainer/devcontainer.json")
  return dir and vim.fs.dirname(dir)
end

-- True when Claude's 5h or 7d usage is at 100% (same data as /usage); false if it can't be checked
local function claude_out_of_usage()
  local creds = vim.fn.system({ "security", "find-generic-password", "-s", "Claude Code-credentials", "-w" })
  if vim.v.shell_error ~= 0 then
    return false
  end
  local ok, decoded = pcall(vim.json.decode, creds)
  local token = ok and decoded.claudeAiOauth and decoded.claudeAiOauth.accessToken
  if not token then
    return false
  end
  local out = vim.system({
    "curl", "-s", "-m", "3", "https://api.anthropic.com/api/oauth/usage",
    "-H", "Authorization: Bearer " .. token,
    "-H", "anthropic-beta: oauth-2025-04-20",
  }, { text = true }):wait()
  local ok2, usage = pcall(vim.json.decode, out.stdout or "")
  if not ok2 or type(usage) ~= "table" then
    return false
  end
  for _, key in ipairs({ "five_hour", "seven_day" }) do
    local u = type(usage[key]) == "table" and usage[key].utilization
    if type(u) == "number" and u >= 100 then
      return true
    end
  end
  return false
end

local function claude_cmd(mode)
  local session = "--session-id=" .. new_uuid()
  if mode == "container" then
    local cli = "npx -y @devcontainers/cli %s --workspace-folder "
      .. vim.fn.shellescape(devcontainer_root())
      .. " --docker-path podman"
    -- up is a no-op when the container already runs
    vim.g.claude_cli = "claude"
    return cli:format("up") .. " && " .. cli:format("exec") .. " claude " .. session
  end
  local use_claude = vim.fn.executable("claude") == 1
  if use_claude and vim.fn.executable("copilot") == 1 and claude_out_of_usage() then
    vim.notify("Claude usage exhausted, using copilot-cli", vim.log.levels.WARN)
    use_claude = false
  end
  vim.g.claude_cli = use_claude and "claude" or "copilot"
  local flags = vim.g.claude_cli == "copilot" and " --allow-all" or ""
  return vim.g.claude_cli .. flags .. " " .. session
end

-- Start claude in current window; is_main for the toggled session, false for extra splits
local function start_claude_term(mode, is_main)
  vim.cmd("enew")
  vim.fn.jobstart(claude_cmd(mode), {
    term = true,
    on_exit = function()
      if is_main then
        vim.g.claude_running = false
        _G.ClaudeSetGenerating(false)
      end
    end,
  })
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_set_option_value("filetype", "claude-code", { buf = buf })

  vim.keymap.set("t", "<Esc>", [[<C-\><C-n>]], { buffer = buf })
  vim.keymap.set("t", "<C-q>", function()
    vim.api.nvim_chan_send(vim.bo[buf].channel, "\27")
  end, { buffer = buf, desc = "Send Esc to claude terminal" })
  map_terminal_edit(buf)
  -- Reuse this terminal's split-below buffer; create it only once
  map_write(buf, function()
    local below_buf = below_bufs[buf]
    if claude_alive(below_buf) then
      local win = vim.fn.bufwinid(below_buf)
      if win ~= -1 then
        vim.api.nvim_set_current_win(win)
      else
        vim.cmd("belowright split")
        vim.api.nvim_win_set_buf(0, below_buf)
      end
    else
      vim.cmd("belowright split")
      -- Split is always a host session, also under a container main
      below_bufs[buf] = start_claude_term("host", false)
    end
    vim.cmd("startinsert")
  end, "Claude terminal below on :write")

  -- claude-code binds ctrl+home/ctrl+end to scroll:top/scroll:bottom.
  local function send_key(keys)
    return function()
      vim.api.nvim_chan_send(vim.bo.channel, keys)
    end
  end
  nmap("gg", send_key("\27[1;5H"), "Scroll claude terminal to top", buf)
  nmap("G", send_key("\27[1;5F"), "Scroll claude terminal to bottom", buf)

  -- claude-code's TUI scrolls via mouse wheel (SGR mouse reporting),
  -- not Ctrl-d/Ctrl-u, so emulate wheel events from Normal mode.
  local function send_wheel(direction, lines)
    local button = direction == "up" and 64 or 65
    return function()
      local win_width = vim.api.nvim_win_get_width(0)
      local win_height = vim.api.nvim_win_get_height(0)
      local col, row = math.floor(win_width / 2), math.floor(win_height / 2)
      local event = string.format("\27[<%d;%d;%dM", button, col, row)
      vim.api.nvim_chan_send(vim.bo.channel, event:rep(lines))
    end
  end

  vim.keymap.set("n", "<C-u>", send_wheel("up", 4), { buffer = buf, desc = "Scroll claude terminal up" })
  vim.keymap.set("n", "<C-d>", send_wheel("down", 4), { buffer = buf, desc = "Scroll claude terminal down" })

  -- Auto-yes timer only drives main session
  if is_main then
    vim.g.claude_running = true
    main_bufs[mode] = buf
    claude_bufnr = buf
    vim.keymap.set({ "n" }, "<C-y>", function()
      set_claude_yes(not vim.g.claude_yes)
    end, {
      buffer = buf,
      desc = "Toggle auto <CR> for Claude terminal",
    })
  end
  return buf
end

-- Open main claude of mode; returns its window, nil when container mode has no devcontainer
local function open_claude_term(mode)
  if mode == "container" and not devcontainer_root() then
    local msg = "No .devcontainer/devcontainer.json above " .. vim.fn.fnamemodify(vim.fn.getcwd(), ":~")
    -- Defer past the mapping's redraw, else cmdheight=0 hides the message
    vim.schedule(function()
      vim.notify(msg, vim.log.levels.ERROR)
    end)
    return nil
  end
  local other_wins = 0
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    local ft = vim.bo[vim.api.nvim_win_get_buf(win)].filetype
    if ft ~= "claude-code" and ft ~= "toggleterm" then
      other_wins = other_wins + 1
    end
  end
  local width = other_wins == 1 and math.floor(vim.o.columns / 2) or center(vim.o.columns)
  vim.cmd("vertical botright " .. width .. "split")

  local main = main_bufs[mode]
  if main and vim.api.nvim_buf_is_valid(main) then
    vim.api.nvim_win_set_buf(0, main)
    claude_bufnr = main
  else
    start_claude_term(mode, true)
  end
  claude_winid = vim.api.nvim_get_current_win()
  vim.cmd("startinsert")
  return claude_winid
end

local feedtermcode = function(keys, mode)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), mode, true)
end

-- Toggle main claude terminal of mode together with its split-below terminal
local function toggle_claude_term(mode)
  -- Close the open main (any mode) and its below window
  local below_buf = claude_bufnr and below_bufs[claude_bufnr]
  local below_win = below_buf and vim.fn.bufwinid(below_buf) or -1
  if below_win ~= -1 then
    vim.api.nvim_win_close(below_win, false)
  end
  if claude_winid and vim.api.nvim_win_is_valid(claude_winid) then
    vim.api.nvim_win_close(claude_winid, false)
    claude_winid = nil
    return
  end

  local win = open_claude_term(mode)
  if not win then
    return
  end
  below_buf = below_bufs[claude_bufnr]
  if below_buf and claude_alive(below_buf) then
    vim.cmd("belowright split")
    vim.api.nvim_win_set_buf(0, below_buf)
    vim.api.nvim_set_current_win(win)
  end
  feedtermcode("<C-\\><C-n>", "n")
end

vim.keymap.set({ "n" }, "cc", function()
  toggle_claude_term("container")
end, { desc = "Toggle Claude terminal in devcontainer" })

vim.keymap.set({ "n" }, "ch", function()
  toggle_claude_term("host")
end, { desc = "Toggle Claude terminal on host" })

vim.api.nvim_create_autocmd("VimResized", {
  callback = function()
    center_windows_with_buffer("claude-code")
  end,
})
