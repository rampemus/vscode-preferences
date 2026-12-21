-- Folds everything except describe/it/test lines (jest, vitest) so only the spec descriptions stay visible
local SUITES = { describe = true, suite = true }
local TESTS = { it = true, test = true, bench = true }
-- Properties that keep the base kind: it.only, describe.skip, test.describe.serial
local MODIFIERS = {
  only = true, skip = true, each = true, todo = true, concurrent = true, fixme = true,
  fail = true, failing = true, slow = true, serial = true, parallel = true,
}

-- Resolves it.only / test.each(...) / test.describe.skip etc. to describe or test.
-- Other members (test.beforeEach, test.describe.configure) resolve to nil
local function callee_name(node)
  local t = node:type()
  if t == "identifier" then
    return vim.treesitter.get_node_text(node, 0)
  elseif t == "member_expression" then
    local prop = vim.treesitter.get_node_text(node:field("property")[1], 0)
    if SUITES[prop] then
      return prop
    elseif MODIFIERS[prop] then
      return callee_name(node:field("object")[1])
    end
  elseif t == "call_expression" then
    return callee_name(node:field("function")[1])
  end
end

local function call_of(stmt)
  if stmt:type() == "expression_statement" then
    local call = stmt:named_child(0)
    if call and call:type() == "call_expression" then
      return call
    end
  end
end

local function suite_body(call)
  local args = call:field("arguments")[1]
  local fn = args and args:named_child(args:named_child_count() - 1)
  return fn and fn:field("body")[1]
end

local function fold_range(srow, erow, allow_single)
  if erow > srow or (allow_single and erow == srow) then
    vim.cmd(("%d,%dfold"):format(srow + 1, erow + 1))
  end
end

local function fold_container(container)
  local run_start, run_end
  local function flush()
    if run_start then
      fold_range(run_start, run_end)
      run_start, run_end = nil, nil
    end
  end

  for child in container:iter_children() do
    if child:named() then
      local call = call_of(child)
      local name = call and callee_name(call:field("function")[1])
      local srow, _, erow = child:range()
      if name and (SUITES[name] or TESTS[name]) then
        flush()
        if TESTS[name] then
          -- Fold only the callback body so the opening and closing lines keep their highlighting
          local body = suite_body(call)
          if body and body:type() == "statement_block" then
            local bs, _, be = body:range()
            fold_range(bs + 1, be - 1, true)
          end
        else
          local body = suite_body(call)
          if body then
            fold_container(body)
          end
        end
      else
        run_start = run_start or srow
        run_end = erow
      end
    end
  end
  flush()
end

-- Shows an indented placeholder on closed folds
local function test_fold_text()
  local indent = vim.fn.getline(vim.v.foldstart):match("^%s*"):gsub("\t", string.rep(" ", vim.bo.tabstop))
  local count = vim.v.foldend - vim.v.foldstart + 1
  return ("%s··· %d line%s"):format(indent, count, count == 1 and "" or "s")
end
-- foldtext needs a global; rawset avoids LuaLS duplicate-field diagnostic
rawset(_G, "TestFoldText", test_fold_text)

local function fold_tests()
  local buf = vim.api.nvim_get_current_buf()
  local lang = vim.treesitter.language.get_lang(vim.bo[buf].filetype)
  local ok, parser = false, nil
  if lang then
    ok, parser = pcall(vim.treesitter.get_parser, buf, lang)
  end
  if not lang or not ok or not parser then
    return vim.notify("No treesitter parser for this buffer", vim.log.levels.WARN)
  end

  vim.wo.foldmethod = "manual"
  vim.wo.foldtext = "v:lua.TestFoldText()"
  vim.wo.foldminlines = 0 -- allow closing one-line test bodies
  vim.opt_local.fillchars:append({ fold = " " }) -- no trailing dots after the fold text
  vim.cmd("normal! zE")
  fold_container(parser:parse()[1]:root())
  vim.cmd("normal! zM")
end

-- BufWinEnter also covers diffview buffers, which diffview sets up after load
vim.api.nvim_create_autocmd("BufWinEnter", {
  pattern = { "*.spec.*", "*.test.*" },
  callback = function(args)
    local win = vim.api.nvim_get_current_win()
    if vim.w[win].test_folded_buf == args.buf then
      return
    end
    vim.defer_fn(function()
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == args.buf then
        vim.w[win].test_folded_buf = args.buf
        vim.api.nvim_win_call(win, fold_tests)
      end
    end, 50)
  end,
})
