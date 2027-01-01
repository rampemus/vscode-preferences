local util = require("modules.util")
local nmap = util.nmap
local vmap = util.vmap
local gh = util.gh

-- [[ Installing and Configuring Plugins ]]

-- vim-fanfingtastic: extend f/t motions across lines
vim.pack.add({ gh("dahu/vim-fanfingtastic") })

-- vim-yankstack: yank history with cycle paste
vim.g.yankstack_map_keys = 0
vim.pack.add({ gh("maxbrunsfeld/vim-yankstack") })
vim.fn["yankstack#setup"]()
-- which-key cannot trigger on a mapped key, so replace yankstack's `c` mapping
-- with an autocmd that saves the yank when the change operator starts
local yankstack_sid = vim.fn.maparg("c", "n", false, true).sid
vim.keymap.del("n", "c")
vim.api.nvim_create_autocmd("ModeChanged", {
  group = vim.api.nvim_create_augroup("yankstack-change", { clear = true }),
  pattern = "n:no*",
  callback = function()
    if vim.v.operator == "c" then
      vim.fn["<SNR>" .. yankstack_sid .. "_yank_with_key"]("c")
    end
  end,
})
nmap("<C-p>", "<Plug>yankstack_substitute_older_paste", "Substitute older paste")
nmap("<C-n>", "<Plug>yankstack_substitute_newer_paste", "Substitute newer paste")
vim.keymap.set("n", "Y", "y$", { silent = true, remap = true, desc = "Yank to end of line" })

-- [[ Colorscheme ]]
vim.pack.add({ gh("navarasu/onedark.nvim") })
local function onedark_highlights(dark)
  local c = dark and { guide = "#383a42", line = "#2e323c", indent = "#34373e", search = "#404255" }
    or { guide = "#dcdcdc", line = "#eaeaea", indent = "#e0e0e0", search = "#d0d4e8" }
  return {
    -- Guides
    ["FylerIndentMarker"] = { fg = c.guide },
    ["CursorLine"] = { bg = c.line },
    ["IblIndent"] = { fg = c.indent },
    -- Red comments
    ["@comment"] = { fg = "#a14646", fmt = "italic" },
    ["@comment.documentation"] = { fg = "#a14646", fmt = "italic" },
    ["@lsp.type.comment"] = { fg = "#a14646", fmt = "italic" },
    ["confComment"] = { fg = "#a14646", fmt = "italic" },
    ["cssComment"] = { fg = "#a14646", fmt = "italic" },
    ["dockerfileComment"] = { fg = "#a14646", fmt = "italic" },
    ["htmlComment"] = { fg = "#a14646", fmt = "italic" },
    ["jsonComment"] = { fg = "#a14646", fmt = "italic" },
    ["sqlComment"] = { fg = "#a14646", fmt = "italic" },
    ["shComment"] = { fg = "#a14646", fmt = "italic" },
    ["xmlComment"] = { fg = "#a14646", fmt = "italic" },
    ["xmlCommentPart"] = { fg = "#a14646", fmt = "italic" },
    ["yamlComment"] = { fg = "#a14646", fmt = "italic" },
    ["zshComment"] = { fg = "#a14646", fmt = "italic" },
    -- Highlight search hls
    ["Search"] = { bg = c.search, fg = "none" },
    ["IncSearch"] = { bg = c.search, fg = "none" },
    ["CurSearch"] = { bg = c.search, fg = "none" },
    ["Substitute"] = { bg = c.search, fg = "none" },
  }
end

-- Follow system theme: nvim sets 'background' from the terminal (OSC 11)
local function apply_theme()
  local dark = vim.o.background ~= "light"
  require("onedark").setup({
    style = dark and "dark" or "light",
    highlights = onedark_highlights(dark),
  })
  vim.cmd.colorscheme("onedark")
end
apply_theme()
vim.api.nvim_create_autocmd("OptionSet", {
  pattern = "background",
  callback = function()
    vim.schedule(apply_theme)
  end,
})

-- Highlight todo, notes, etc in comments
vim.pack.add({ gh("folke/todo-comments.nvim") })
require("todo-comments").setup({ signs = false })

-- Add/delete/replace surroundings (brackets, quotes, etc.)
vim.pack.add({ gh("tpope/vim-surround") })

if vim.g.started_by_firenvim then return end

-- Merge-base of HEAD and the trunk branch (staging if exists, else default branch)
local function trunk_base()
  local function exists(r)
    vim.fn.system("git rev-parse --verify --quiet " .. r)
    return vim.v.shell_error == 0
  end
  local ref = exists("origin/staging") and "origin/staging"
    or vim.fn.systemlist("git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null")[1]
  if not ref or ref == "" then
    ref = exists("main") and "main" or "master"
  end
  local base = vim.fn.systemlist("git merge-base HEAD " .. ref)[1]
  return vim.v.shell_error == 0 and base or ref
end

local function head_ref()
  local changed = vim.fn.systemlist("git diff --name-only")
  local staged = vim.fn.systemlist("git diff --cached --name-only")
  local offset = #changed == 0 and #staged == 0 and 1 or 0
  return "HEAD~" .. vim.v.count + offset
end

-- Run ~/.settings' commit.sh (claude writes the message) in the buffer's repo
local function flow_commit()
  local dir = vim.fn.expand("%:p:h")
  -- vim.notify("commit: asking claude for a message…")
  -- Shows the "Git commit" spinner next to LSP progress in lualine
  vim.g.git_commit_hunk = true
  local script = vim.fn.expand("~/.settings/.claude/flow/commit.sh")
  vim.system({ script }, { cwd = dir, text = true }, function()
    vim.schedule(function()
      vim.g.git_commit_hunk = false
      -- local out = vim.trim((res.stdout or "") .. "\n" .. (res.stderr or ""))
      -- vim.notify(out, res.code == 0 and vim.log.levels.INFO or vim.log.levels.ERROR)
      require("gitsigns").refresh()
    end)
  end)
end

-- Stage a hunk (or range) and commit it alone; refuse if other changes are staged
local function commit_hunk(range)
  local dir = vim.fn.expand("%:p:h")
  if vim.system({ "git", "diff", "--cached", "--quiet" }, { cwd = dir }):wait().code ~= 0 then
    vim.notify("commit: index already has staged changes, use ghC to commit them", vim.log.levels.WARN)
    return
  end
  require("gitsigns").stage_hunk(range, {}, function(err)
    if err then
      return vim.schedule(function()
        vim.notify(err, vim.log.levels.ERROR)
      end)
    end
    vim.schedule(flow_commit)
  end)
end

-- A more advanced configuration example that passes options to gitsigns
vim.pack.add({ gh("lewis6991/gitsigns.nvim") })
require("gitsigns").setup({
  signs = {
    add = { text = "▎" }, ---@diagnostic disable-line: missing-fields
    change = { text = "▎" }, ---@diagnostic disable-line: missing-fields
    delete = { text = "▁" }, ---@diagnostic disable-line: missing-fields
    ---@diagnostic disable-next-line: missing-fields
    topdelete = { text = "▔" },
    ---@diagnostic disable-next-line: missing-fields
    changedelete = { text = "▎" },
  },
  on_attach = function(bufnr)
    local gs = package.loaded.gitsigns

    -- visual mode
    vmap("ghs", function()
      gs.stage_hunk({ vim.fn.line("."), vim.fn.line("v") })
    end, "Stage git hunk")
    vmap("ghu", function()
      gs.reset_hunk({ vim.fn.line("."), vim.fn.line("v") })
    end, "Reset git hunk")
    vmap("ghc", function()
      commit_hunk({ vim.fn.line("."), vim.fn.line("v") })
    end, "Commit selected lines")
    -- normal mode
    nmap("ghc", function()
      commit_hunk(nil)
    end, "git commit hunk")
    nmap("ghC", flow_commit, "git commit staged")
    -- Unstage everything in the repo, working tree untouched
    nmap("ghR", function()
      local res = vim.system({ "git", "reset", "--quiet" }, { cwd = vim.fn.expand("%:p:h") }):wait()
      if res.code ~= 0 then
        return vim.notify(res.stderr, vim.log.levels.ERROR)
      end
      vim.notify("git reset: index cleared")
      gs.refresh()
    end, "git unstage all")
    nmap("ghs", gs.stage_hunk, "git stage hunk")
    nmap("ghS", gs.stage_buffer, "git stage buffer")
    nmap("ghu", gs.reset_hunk, "git reset hunk")
    nmap("ghU", gs.reset_buffer_index, "git reset buffer index")
    nmap("ghn", gs.next_hunk, "next git hunk")
    nmap("ghp", gs.prev_hunk, "prev git hunk")
    nmap("ghb", function()
      gs.blame_line({ full = false })
    end, "git blame line")
    nmap("<leader>gd", function()
      gs.diffthis(head_ref())
    end, "git diff current file against first/nth commit")
    nmap("<leader>gb", function()
      gs.diffthis(trunk_base())
    end, "git diff current file against default branch")
    nmap("<leader>gB", gs.toggle_current_line_blame, "Toggle git blame line")

    vim.keymap.set({ "o", "x" }, "ih", ":<C-U>Gitsigns select_hunk<CR>", { desc = "Select git hunk", buffer = bufnr })
  end,
})

-- diffview.nvim: split diff view for all changed files
-- Loaded on the first :Diffview* command
local function load_diffview()
  vim.pack.add({ gh("sindrets/diffview.nvim") })
  local actions = require("diffview.actions")
  -- Append total line stats to file panel section titles, e.g. "Changes (3) +12 -4"
  local render_panel = require("diffview.scene.views.diff.render")
  ---@diagnostic disable-next-line: duplicate-set-field
  package.loaded["diffview.scene.views.diff.render"] = function(panel)
    render_panel(panel)
    for _, kind in ipairs({ "conflicting", "working", "staged" }) do
      local comp = panel.components[kind].title.comp
      local line = comp.lines[1]
      local additions, deletions, has_stats = 0, 0, false
      for _, file in ipairs(panel.files[kind]) do
        if file.stats and file.stats.additions then
          has_stats = true
          additions = additions + file.stats.additions
          deletions = deletions + file.stats.deletions
        end
      end
      if line and has_stats then
        local ins, del = " +" .. additions, " -" .. deletions
        comp:add_hl("DiffviewFilePanelInsertions", 0, #line, #line + #ins)
        comp:add_hl("DiffviewFilePanelDeletions", 0, #line + #ins, #line + #ins + #del)
        comp.lines[1] = line .. ins .. del
      end
    end
  end

  -- barbecue clears winbar on the diffview:// side; keep a blank one so both
  -- diff windows stay aligned
  vim.api.nvim_create_autocmd(
    { "BufWinEnter", "WinEnter", "CursorMoved", "CursorHold", "WinScrolled", "OptionSet" },
    {
      callback = function()
        for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.wo[win].diff and vim.wo[win].winbar == "" then
            vim.wo[win].winbar = " "
          end
        end
      end,
    }
  )
  require("diffview").setup({
    hooks = {
      diff_buf_win_enter = function(_, winid)
        vim.wo[winid].winbar = " "
      end,
      view_enter = function()
        require("bufferline.config").options.auto_toggle_bufferline = false
        vim.o.showtabline = 0
      end,
      view_leave = function()
        require("bufferline.config").options.auto_toggle_bufferline = true
        vim.o.showtabline = 2
      end,
    },
    keymaps = {
      view = {
        {
          "n",
          "-",
          actions.focus_files,
          { desc = "Bring focus to the file panel" },
        },
        -- override tab to move indent to right as >>
        {
          "n",
          "<tab>",
          function()
            vim.cmd("normal! >>")
          end,
          { desc = "Indent right" },
        },
        {
          "n",
          "<s-tab>",
          function()
            vim.cmd("normal! <<")
          end,
          { desc = "Indent left" },
        },
      },
      file_panel = {
        {
          "n",
          "<tab>",
          actions.toggle_stage_entry,
          { desc = "Stage / unstage the selected entry" },
        },
        {
          "n",
          "<cr>",
          function()
            actions.select_entry()
            vim.api.nvim_set_current_win(vim.fn.win_getid(vim.fn.winnr("$")))
            if vim.fn.line(".") == 1 then
              require("gitsigns").nav_hunk("first")
            end
          end,
          { desc = "Open the diff for the selected entry" },
        },
        {
          "n",
          "<D-c>",
          function()
            local view = require("diffview.lib").get_current_view() --[[@as DiffView?]]
            local item = view and view:infer_cur_file(true)
            if not item then
              return
            end
            vim.fn.setreg("+", item.path)
            vim.g.clipboard_status = item.path
          end,
          { desc = "Copy relative path of the selected entry" },
        },
        -- Disable h and l actions
        {
          "n",
          "h",
          false,
        },
        {
          "n",
          "l",
          false,
        },
      },
    },
  })
end
vim.api.nvim_create_autocmd("CmdUndefined", {
  pattern = "Diffview*",
  once = true,
  callback = load_diffview,
})
nmap("<leader>gad", function()
  vim.cmd("DiffviewOpen " .. head_ref())
end, "git diff against first/nth commit")
nmap("<leader>gab", function()
  vim.cmd("DiffviewOpen " .. trunk_base())
end, "git diff against default base branch")

local test_globs = {
  "**/*.spec.*",
  "**/*.test.*",
  "**/*.snap",
  "**/test-setup.*",
  "**/*.fixtures.*",
  "**/*.fixture.*",
  "**/fixtures/**",
  "**/__tests__/**",
  "**/__mocks__/**",
  "**/testing/**",
  "**/e2e/**",
  "**/*-e2e*/**",
}
local function test_pathspecs(magic)
  return table.concat(vim.tbl_map(function(g)
    return ":(" .. magic .. ")" .. g
  end, test_globs), " ")
end
nmap("<leader>gaf", function()
  vim.cmd("DiffviewOpen " .. trunk_base() .. " -- " .. test_pathspecs("exclude,glob"))
end, "git diff feature changes against default base branch")
nmap("<leader>gat", function()
  vim.cmd("DiffviewOpen " .. trunk_base() .. " -- " .. test_pathspecs("glob"))
end, "git diff test changes against default base branch")

local winbar_exclude = { "fyler", "fyler_finder", "toggleterm", "directory", "" }
-- barbecue fills the winbar only after the first draw, which moves text down a
-- line. Reserve the line with a blank winbar. Register before barbecue's own
-- autocmd, so it can still clear the winbar when hidden
vim.api.nvim_create_autocmd("BufWinEnter", {
  callback = function(args)
    local win = vim.api.nvim_get_current_win()
    if
      vim.api.nvim_win_get_buf(win) == args.buf
      and vim.api.nvim_win_get_config(win).relative == ""
      and vim.bo[args.buf].buftype == ""
      and vim.api.nvim_buf_get_name(args.buf) ~= ""
      and not vim.tbl_contains(winbar_exclude, vim.bo[args.buf].filetype)
      and vim.wo[win].winbar == ""
    then
      vim.wo[win][0].winbar = " "
    end
  end,
})

-- Not needed for the first draw
util.after_ui(function()
  -- blame.nvim: git blame overlay (disabled in firenvim)
  vim.pack.add({ gh("FabijanZulj/blame.nvim") })
  ---@diagnostic disable-next-line: missing-fields
  require("blame").setup({
    date_format = "%d.%m.%Y %H:%M",
    ---@diagnostic disable-next-line: missing-fields
    mappings = {
      commit_info = "ghh",
      show_commit = "o",
      close = {},
      stack_push = {},
      stack_pop = {},
      basic = true,
      extra = true,
    },
  })
  vim.api.nvim_create_autocmd("User", {
    pattern = "BlameViewOpened",
    callback = function(event)
      if event.data == "window" then
        require("barbecue.ui").toggle(false)
      end
    end,
  })
  vim.api.nvim_create_autocmd("User", {
    pattern = "BlameViewClosed",
    callback = function(event)
      if event.data == "window" then
        require("barbecue.ui").toggle(true)
      end
    end,
  })

  -- Useful plugin to show you pending keybinds.
  vim.pack.add({ gh("folke/which-key.nvim") })
  require("which-key").setup({
    -- Delay between pressing a key and opening which-key (milliseconds)
    delay = 400,
    icons = { mappings = vim.g.have_nerd_font },
    triggers = {
      { "<auto>", mode = "nxso" },
      -- Auto triggers skip single letters other than g and z
      { "c", mode = "n" },
    },
    -- Document existing key chains
    spec = {
      { "<leader>s", group = "[S]earch", mode = { "n", "v" } },
      { "<leader>t", group = "[T]oggle" },
      -- Enable gitsigns recommended keymaps first
      { "<leader>h", group = "Git [H]unk", mode = { "n", "v" } },
    },
  })

  -- The `c` trigger opens before operator-pending mode, so list its motions and
  -- text objects too
  local presets = require("which-key.plugins.presets")
  local change_spec = {}
  for _, preset in ipairs({ presets.motions, presets.text_objects }) do
    for _, item in ipairs(preset) do
      -- `ch` toggles the Claude terminal
      if item[1] ~= "h" then
        table.insert(change_spec, { "c" .. item[1], desc = item.desc, group = item.group })
      end
    end
  end
  require("which-key").add(change_spec)

  -- barbecue.nvim: winbar breadcrumbs (disabled in firenvim)
  vim.pack.add({
    gh("utilyre/barbecue.nvim"),
    gh("SmiteshP/nvim-navic"),
  })
  require("barbecue").setup({
    exclude_filetypes = winbar_exclude,
    theme = {
      normal = { bg = vim.o.background == "light" and "#fafafa" or "#282c34" },
    },
  })
  -- Windows opened before the late load have missed the update events
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_get_config(win).relative == "" then
      require("barbecue.ui").update(win)
    end
  end
end)
