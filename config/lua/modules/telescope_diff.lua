-- Restyle Telescope's git diff previews (git_commits, git_bcommits, git_status, git_stash):
-- file headers as bars, git metadata hidden, +/- lines with full-width background,
-- modified lines (similar removed/added pairs) shown once in blue with the changed columns marked,
-- code syntax highlighted with each file's treesitter parser

local M = {}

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

---Wrap the highlighter Telescope's diff previewers call
function M.setup()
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
end

return M
