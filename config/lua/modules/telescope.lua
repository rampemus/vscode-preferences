local util = require("modules.util")
local nmap = util.nmap
local gh = util.gh

---@type (string|vim.pack.Spec)[]
local telescope_plugins = {
  gh("nvim-lua/plenary.nvim"),
  gh("nvim-telescope/telescope.nvim"),
  gh("nvim-telescope/telescope-ui-select.nvim"),
}
if vim.fn.executable("make") == 1 then
  table.insert(telescope_plugins, gh("nvim-telescope/telescope-fzf-native.nvim"))
end
vim.pack.add(telescope_plugins)

local did_setup = false
local function setup()
  if did_setup then
    return
  end
  did_setup = true
  local function filenameFirst(_, path)
    local tail = vim.fs.basename(path)
    local parent = vim.fs.dirname(path)
    if parent == "." then
      return tail
    end
    local project_root = vim.fn.getcwd()
    local user_root = vim.fn.expand("~")
    parent = parent:gsub("^" .. vim.pesc(project_root), ".")
    parent = parent:gsub("^" .. vim.pesc(user_root), "~")
    if parent == "." then
      return tail
    end
    return string.format("%s\t\t%s", tail, parent)
  end

  local commit_displayer = require("telescope.pickers.entry_display").create({
    separator = " ",
    items = {
      -- Message fills what the sha and stat columns leave, so counts line up
      { width = 8 },
      { width = function(_, cols) return cols - 23 end },
      { width = 6, right_justify = true },
      { remaining = true },
    },
  })

  -- Last picked keyed by cwd
  local git_status_index = {}
  local git_commits_index = {}

  -- Telescope selects a row (and starts its preview) only after the finder exits,
  -- then resets it. Select while rows stream in, and keep that row on completion.
  local function select_while_loading(prompt_bufnr)
    local picker = require("telescope.actions.state").get_current_picker(prompt_bufnr)
    local target = picker.default_selection_index or 1
    local strategy = picker.selection_strategy
    local loading = true
    picker.selection_strategy = "row"

    picker:register_completion_callback(function()
      if not loading then
        return
      end
      loading = false
      picker.selection_strategy = strategy
      -- Completion scrolls the list to the top, scroll back to the selection
      if picker._selection_row then
        pcall(vim.api.nvim_win_set_cursor, picker.results_win, { picker._selection_row + 1, 0 })
      end
    end)

    local function try_select()
      if not loading or picker._selection_row or not vim.api.nvim_buf_is_valid(prompt_bufnr) then
        return
      end
      if picker.manager and picker.manager:num_results() >= target then
        picker:set_selection(picker:get_row(target))
      end
      vim.defer_fn(try_select, 10)
    end
    vim.schedule(try_select)
  end

  -- Restyle diff previews (git_commits, git_bcommits, git_status, git_stash):
  -- file headers as bars, git metadata hidden, +/- lines with full-width background,
  -- modified lines (similar removed/added pairs) shown once in blue with the changed columns marked,
  -- code syntax highlighted with each file's treesitter parser
  local diff_ns = vim.api.nvim_create_namespace("telescope_diff_style")
  local header_noise = {
    "^index ", "^%-%-%- ", "^%+%+%+ ", "^new file mode", "^deleted file mode", "^old mode", "^new mode",
    "^similarity index", "^dissimilarity index", "^rename from", "^rename to", "^copy from", "^copy to",
  }
  local status_hl = { A = "Added", D = "Removed", M = "Changed", R = "Changed" }

  -- Characters of a line without its +/- marker, with each one's byte column (marker included)
  local function split_chars(line)
    local chars, cols, col = {}, {}, 1
    for _, ch in ipairs(vim.fn.split(line:sub(2), [[\zs]])) do
      chars[#chars + 1], cols[#cols + 1] = ch, col
      col = col + #ch
    end
    cols[#cols + 1] = col
    return chars, cols
  end

  -- Changed byte ranges in the added line and text deleted from it (with its byte column),
  -- nil when the pair is too different to call it a modification
  ---@return { ranges: integer[][], deleted: [integer, string][] }?
  local function changed_cols(old, new)
    if #old > 500 or #new > 500 then
      return nil
    end
    local oc = split_chars(old)
    local nc, ncols = split_chars(new)
    if #oc == 0 or #nc == 0 then
      return nil
    end
    -- Diff one character per line
    local hunks = vim.text.diff(table.concat(oc, "\n") .. "\n", table.concat(nc, "\n") .. "\n", { result_type = "indices" })
    local new_ranges, deleted, changed = {}, {}, 0
    for _, h in ipairs(hunks --[[@as integer[][] ]]) do
      local sa, ca, sb, cb = h[1], h[2], h[3], h[4]
      changed = changed + ca + cb
      if cb > 0 then
        new_ranges[#new_ranges + 1] = { ncols[sb], ncols[sb + cb] }
      elseif ca > 0 then
        -- Pure deletion: sb is the char after which the text was removed
        deleted[#deleted + 1] = { ncols[sb + 1], table.concat(oc, "", sa, sa + ca - 1) }
      end
    end
    if changed / (#oc + #nc) > 0.6 then
      return nil
    end
    return { ranges = new_ranges, deleted = deleted }
  end

  -- Syntax highlight one version (old or new) of a file's diff lines with its treesitter parser.
  -- rows are 0-based buffer rows of that version, in order; their marker column is skipped
  local function highlight_code(bufnr, lines, file_path, rows)
    if #rows == 0 or #rows > 5000 then
      return
    end
    local ft = vim.filetype.match({ filename = file_path })
    local lang = ft and vim.treesitter.language.get_lang(ft)
    if not lang or not vim.treesitter.language.add(lang) then
      return
    end
    local query = vim.treesitter.query.get(lang, "highlights")
    if not query then
      return
    end
    local src_lines = {}
    for k, row in ipairs(rows) do
      src_lines[k] = lines[row + 1]:sub(2)
    end
    local src = table.concat(src_lines, "\n")
    local tree = vim.treesitter.get_string_parser(src, lang):parse()[1]
    for id, node, metadata in query:iter_captures(tree:root(), src, 0, -1) do
      local name = query.captures[id]
      if name ~= "spell" and name ~= "nospell" and not name:match("^_") then
        local priority = tonumber(metadata.priority or (metadata[id] and metadata[id].priority)) or 100
        local sr, sc, er, ec = node:range()
        -- Split multiline captures, version rows are not adjacent in the buffer
        for r = sr, er do
          local scol = r == sr and sc or 0
          local ecol = r == er and ec or #src_lines[r + 1]
          if ecol > scol then
            vim.api.nvim_buf_set_extmark(bufnr, diff_ns, rows[r + 1], scol + 1, {
              end_col = ecol + 1,
              hl_group = "@" .. name .. "." .. lang,
              priority = priority,
            })
          end
        end
      end
    end
  end

  local function style_diff(bufnr)
    if not vim.api.nvim_buf_is_valid(bufnr) then
      return
    end
    vim.api.nvim_buf_clear_namespace(bufnr, diff_ns, 0, -1)
    local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
    local function mark(row, opts)
      pcall(vim.api.nvim_buf_set_extmark, bufnr, diff_ns, row, 0, opts)
    end

    local file_row, in_header, status, added, removed, path, new_path
    -- Buffer rows of the old (context and -) and new (context and +) file versions
    local old_rows, new_rows
    local function flush_file()
      if not file_row then
        return
      end
      for _, rows in ipairs({ old_rows, new_rows }) do
        local ok, err = pcall(highlight_code, bufnr, lines, new_path, rows)
        if not ok then
          vim.notify_once("Diff preview syntax: " .. err, vim.log.levels.DEBUG)
        end
      end
      mark(file_row, {
        end_col = #lines[file_row + 1],
        conceal = "",
        virt_text = {
          { " " .. status .. " ", { "TelescopeDiffFileLine", status_hl[status] } },
          { path .. " ", { "TelescopeDiffFileLine", "Title" } },
          { "+" .. added, { "TelescopeDiffFileLine", "Added" } },
          { " -" .. removed .. " ", { "TelescopeDiffFileLine", "Removed" } },
        },
        virt_text_pos = "inline",
        hl_mode = "combine",
        line_hl_group = "TelescopeDiffFileLine",
        -- Blank gap between files
        virt_lines = file_row > 0 and { { { "", "Normal" } } } or nil,
        virt_lines_above = true,
      })
    end

    -- Rows of the current run of removed lines and the added lines after it
    local dels, adds = {}, {}
    local function flush_block()
      for k, del in ipairs(dels) do
        local add = adds[k]
        local change = add and changed_cols(lines[del + 1], lines[add + 1])
        if change then
          -- Modified line shown once, like diff mode: old line hidden, changes marked in the new one
          mark(del, { end_col = #lines[del + 1], conceal_lines = "" })
          mark(add, { line_hl_group = "TelescopeDiffChange" })
          for _, r in ipairs(change.ranges) do
            pcall(vim.api.nvim_buf_set_extmark, bufnr, diff_ns, add, r[1], {
              end_col = r[2],
              hl_group = "TelescopeDiffText",
            })
          end
          for _, d in ipairs(change.deleted) do
            pcall(vim.api.nvim_buf_set_extmark, bufnr, diff_ns, add, d[1], {
              virt_text = { { d[2], "TelescopeDiffDeleteText" } },
              virt_text_pos = "inline",
            })
          end
        else
          mark(del, { line_hl_group = "DiffDelete" })
          if add then
            mark(add, { line_hl_group = "DiffAdd" })
          end
        end
      end
      for k = #dels + 1, #adds do
        mark(adds[k], { line_hl_group = "DiffAdd" })
      end
      dels, adds = {}, {}
    end

    for i, line in ipairs(lines) do
      local row = i - 1
      local first = line:sub(1, 1)
      if (first ~= "+" and first ~= "-") or in_header or (first == "-" and #adds > 0) then
        flush_block()
      end
      local a, b = line:match("^diff %-%-git a/(.-) b/(.*)$")
      if a then
        flush_file()
        file_row, in_header, status, added, removed = row, true, "M", 0, 0
        path, new_path, old_rows, new_rows = a == b and a or (a .. " → " .. b), b, {}, {}
      elseif in_header and line:match("^@@") == nil then
        if line:match("^new file mode") then
          status = "A"
        elseif line:match("^deleted file mode") then
          status = "D"
        elseif line:match("^rename from") then
          status = "R"
        end
        for _, pattern in ipairs(header_noise) do
          if line:match(pattern) then
            mark(row, { end_col = #line, conceal_lines = "" })
            break
          end
        end
      elseif line:match("^@@") then
        in_header = false
        local head, start = line:match("^(@@ %-%S+ %+(%d+)[^@]* @@ ?)")
        if head then
          mark(row, {
            end_col = #head,
            conceal = "",
            virt_text = { { "L" .. start .. " ", "TelescopeDiffHunk" } },
            virt_text_pos = "inline",
          })
          mark(row, { end_col = #line, hl_group = "TelescopeDiffHunk" })
        end
      elseif first == "+" then
        added = added + 1
        adds[#adds + 1] = row
        new_rows[#new_rows + 1] = row
        mark(row, { end_col = 1, conceal = "" })
      elseif first == "-" then
        removed = removed + 1
        dels[#dels + 1] = row
        old_rows[#old_rows + 1] = row
        mark(row, { end_col = 1, conceal = "" })
      elseif first == " " and file_row and not in_header then
        -- Hide context lines' marker column too, so indentation lines up
        mark(row, { end_col = 1, conceal = "" })
        old_rows[#old_rows + 1] = row
        new_rows[#new_rows + 1] = row
      elseif line:match("^\\ ") then
        mark(row, { end_col = #line, hl_group = "Comment" })
      end
    end
    flush_block()
    flush_file()

    -- Code has its own syntax colours now, so +/- lines are marked by background only
    if file_row then
      pcall(vim.treesitter.stop, bufnr)
      vim.bo[bufnr].syntax = ""
    end

    -- Conceal needs window options; the window shows the buffer once the job ends
    vim.schedule(function()
      for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
        vim.wo[win].conceallevel = 2
        vim.wo[win].concealcursor = "nc"
      end
    end)
  end

  -- :colorscheme clears these, so set them again after it
  local function set_diff_hl()
    vim.api.nvim_set_hl(0, "TelescopeDiffFileLine", { link = "CursorLine", default = true })
    vim.api.nvim_set_hl(0, "TelescopeDiffHunk", { link = "Comment", default = true })
    vim.api.nvim_set_hl(0, "TelescopeDiffChange", { link = "DiffChange", default = true })
    vim.api.nvim_set_hl(0, "TelescopeDiffText", { link = "DiffText", default = true })
    local removed_fg = vim.api.nvim_get_hl(0, { name = "Removed", link = false }).fg
    vim.api.nvim_set_hl(0, "TelescopeDiffDeleteText", { fg = removed_fg, strikethrough = true, default = true })
  end
  set_diff_hl()
  vim.api.nvim_create_autocmd("ColorScheme", { callback = set_diff_hl })

  local putils = require("telescope.previewers.utils")
  local highlighter = putils.highlighter
  ---@diagnostic disable-next-line: duplicate-set-field
  putils.highlighter = function(bufnr, ft, ...)
    local result = highlighter(bufnr, ft, ...)
    if ft == "diff" then
      style_diff(bufnr)
    end
    return result
  end

  vim.api.nvim_create_autocmd("FileType", {
    pattern = "TelescopeResults",
    callback = function(ctx)
      vim.api.nvim_buf_call(ctx.buf, function()
        vim.fn.matchadd("TelescopeParent", "\t\t.*$")
        vim.api.nvim_set_hl(0, "TelescopeParent", { link = "Comment" })
      end)
    end,
  })

  require("telescope").setup({
    defaults = {
      file_ignore_patterns = { ".git/" },
      mappings = {
        i = {
          ["<esc>"] = require("telescope.actions").close,
          ["<C-p>"] = require("telescope.actions").cycle_history_prev,
          ["<C-n>"] = require("telescope.actions").cycle_history_next,
        },
      },
      sorting_strategy = "ascending",
      layout_config = { prompt_position = "top" },
      path_display = filenameFirst,
    },
    extensions = {
      ["ui-select"] = { require("telescope.themes").get_cursor() },
    },
    pickers = {
      git_status = {
        attach_mappings = function()
          require("telescope.actions").select_default:enhance({
            pre = function()
              -- Remember picked row per cwd, restored by :GitStatus
              local entry = require("telescope.actions.state").get_selected_entry()
              if entry then
                git_status_index[vim.fn.getcwd()] = entry.index
              end
            end,
            post = function()
              local current_file = vim.fn.expand("%")
              local diff = vim.fn.system("git diff -- " .. current_file)
              local firstLineChanged = string.match(diff, "@@ %-(%d+)")
              if firstLineChanged then
                vim.cmd("normal! " .. firstLineChanged .. "G3jzt")
              end
            end,
          })
          return true
        end,
      },
      git_commits = {
        -- One line per commit: "<added>\t<deleted>\t<sha> <subject>", stats joined in by awk
        -- fflush() streams rows to the picker instead of waiting for a full awk buffer
        git_command = {
          "sh",
          "-c",
          [[git log --format='%h %s' --shortstat -- . | awk '
            NF == 0 { next }
            /^ [0-9]+ files? changed/ {
              a = 0; d = 0
              if (match($0, /[0-9]+ insertion/)) a = substr($0, RSTART, RLENGTH) + 0
              if (match($0, /[0-9]+ deletion/)) d = substr($0, RSTART, RLENGTH) + 0
              print a "\t" d "\t" h; fflush(); h = ""; next
            }
            { if (h != "") print "0\t0\t" h; h = $0 }
            END { if (h != "") print "0\t0\t" h }']],
        },
        entry_maker = function(line)
          local added, deleted, sha, msg = line:match("^(%d+)\t(%d+)\t(%S+) ?(.*)$")
          if not sha then
            return nil
          end
          return require("telescope.make_entry").set_default_entry_mt({
            value = sha,
            ordinal = sha .. " " .. msg,
            msg = msg,
            display = function()
              return commit_displayer({
                { sha, "TelescopeResultsIdentifier" },
                msg,
                { "+" .. added, "Added" },
                { "-" .. deleted, "Removed" },
              })
            end,
          }, {})
        end,
        attach_mappings = function(prompt_bufnr)
          select_while_loading(prompt_bufnr)
          local actions = require("telescope.actions")
          actions.select_default:replace(function()
            local entry = require("telescope.actions.state").get_selected_entry()
            -- Remember picked row per cwd, restored by :GitStatus
            git_commits_index[vim.fn.getcwd()] = entry.index
            actions.close(prompt_bufnr)
            vim.cmd("DiffviewOpen " .. entry.value .. "^!")
          end)
          return true
        end,
      },
      find_files = {
        on_input_filter_cb = function(prompt)
          -- Order matters: ":L" before plain ":"
          local patterns = {
            "^(.-):L(%d*)",
            "^(.-)%((%d*)",
            "^(.-) on line (%d*)",
            "^(.-):(%d*)",
          }
          for _, pattern in ipairs(patterns) do
            local file, lnum = string.match(prompt, pattern)
            if file then
              vim.g.telescope_find_files_line = tonumber(lnum)
              return { prompt = file }
            end
          end
          vim.g.telescope_find_files_line = nil
        end,
        attach_mappings = function()
          require("telescope.actions").select_default:enhance({
            post = function()
              if vim.g.telescope_find_files_line then
                vim.api.nvim_win_set_cursor(0, { vim.g.telescope_find_files_line, 0 })
                vim.g.telescope_find_files_line = nil
              end
            end,
          })
          return true
        end,
      },
      oldfiles = {
        attach_mappings = function()
          require("telescope.actions").select_default:enhance({
            post = function()
              vim.cmd("silent! normal! `.")
              if vim.fn.line(".") == 1 then
                vim.cmd('silent! normal! `"')
              end
            end,
          })
          return true
        end,
      },
    },
  })

  pcall(require("telescope").load_extension, "fzf")
  pcall(require("telescope").load_extension, "ui-select")

  -- Telescope LSP keymaps on attach
  vim.api.nvim_create_autocmd("LspAttach", {
    group = vim.api.nvim_create_augroup("telescope-lsp-attach", { clear = true }),
    callback = function(event)
      local buf = event.buf
      local builtin = require("telescope.builtin")
      vim.keymap.set("n", "gd", builtin.lsp_definitions, { buffer = buf, desc = "[G]oto [D]efinition" })
      vim.keymap.set("n", "gad", builtin.lsp_references, { buffer = buf, desc = "[G]oto References" })
      vim.keymap.set("n", "gI", builtin.lsp_implementations, { buffer = buf, desc = "[G]oto [I]mplementation" })
      vim.keymap.set("n", "<leader>D", builtin.lsp_type_definitions, { buffer = buf, desc = "Type [D]efinition" })
      vim.keymap.set("n", "gs", builtin.lsp_document_symbols, { buffer = buf, desc = "[D]ocument [S]ymbols" })
      vim.keymap.set(
        "n",
        "gas",
        builtin.lsp_dynamic_workspace_symbols,
        { buffer = buf, desc = "[A]ll workspace [S]ymbols" }
      )
    end,
  })

  -- Telescope keymaps
  local builtin = require("telescope.builtin")
  nmap("<leader>o", builtin.oldfiles, "[o] Find recently opened files")
  nmap("<leader><space>", builtin.builtin, "[ ] Find existing buffers")
  nmap("<leader>ö", function()
    builtin.current_buffer_fuzzy_find(require("telescope.themes").get_dropdown({
      previewer = false,
    }))
  end, "[ö] Fuzzily search in current buffer")
  nmap("<leader>sr", builtin.resume, "[S]earch [R]esume")

  -- User commands
  local function gitStatus()
    if vim.bo.filetype == "fyler_finder" then
      vim.cmd("BufferLineCycleNext")
    end
    local changed = vim.fn.systemlist("git diff --name-only")
    local staged = vim.fn.systemlist("git diff --cached --name-only")
    if #changed == 0 and #staged == 0 then
      builtin.git_commits({ default_selection_index = git_commits_index[vim.fn.getcwd()] })
    else
      builtin.git_status({ default_selection_index = git_status_index[vim.fn.getcwd()] })
    end
  end
  vim.api.nvim_create_user_command("GitStatus", gitStatus, {})

  vim.api.nvim_create_user_command("TelescopeGrep", function()
    if vim.bo.filetype == "fyler_finder" then
      vim.cmd("BufferLineCycleNext")
    end
    builtin.live_grep({
      additional_args = { "--fixed-strings", "--hidden" },
    })
  end, {})

  vim.api.nvim_create_user_command("TelescopeFindFiles", function()
    if vim.bo.filetype == "fyler_finder" then
      vim.cmd("BufferLineCycleNext")
    end
    -- review.md gitignored, but listed
    builtin.find_files({
      sort_mtime = true,
      find_command = {
        "sh",
        "-c",
        "rg --files --color never --hidden; git check-ignore -q review.md 2>/dev/null && echo review.md; true",
      },
    })
  end, {})

  vim.api.nvim_create_user_command("CodeActionFixAll", function()
    vim.lsp.buf.code_action({
      filter = function(action)
        local title = action.title or (action.command and action.command.title)
        return title ~= nil and string.find(title, "Fix all auto") ~= nil
      end,
      apply = true,
    })
  end, {})

  nmap("<leader>l", ":CodeActionFixAll<CR>", "[L]int buffer")

  vim.api.nvim_create_user_command("CodeActionOpen", function()
    vim.lsp.buf.code_action({ layout = "cursor" })
  end, {})

  local function find_git_root()
    local current_file = vim.api.nvim_buf_get_name(0)
    local current_dir = current_file == "" and vim.fn.getcwd() or vim.fn.fnamemodify(current_file, ":h")
    local git_root = vim.fn.systemlist("git -C " .. vim.fn.escape(current_dir, " ") .. " rev-parse --show-toplevel")[1]
    if vim.v.shell_error ~= 0 then
      print("Not a git repository. Searching on current working directory")
      return vim.fn.getcwd()
    end
    return git_root
  end

  vim.api.nvim_create_user_command("LiveGrepGitRoot", function()
    if vim.bo.filetype == "fyler_finder" then
      vim.cmd("BufferLineCycleNext")
    end
    local git_root = find_git_root()
    if git_root then
      builtin.live_grep({ search_dirs = { git_root } })
    end
  end, {})
end

-- Not needed for the first draw. Pickers opened earlier call setup themselves
util.after_ui(setup)

return { setup = setup }
