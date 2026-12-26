local util = require("modules.util")
local gh = util.gh

vim.pack.add({ gh("lukas-reineke/indent-blankline.nvim") })
require("ibl").setup({
  indent = {
    tab_char = { "▌" },
  },
  scope = {
    -- Scope builds a treesitter parser, slow for TypeScript; enabled below
    enabled = false,
    show_start = false,
    highlight = { "Comment" },
    show_end = false,
  },
  whitespace = {
    remove_blankline_trail = false,
  },
})

util.after_ui(function()
  require("ibl").update({ scope = { enabled = true } })

  vim.pack.add({ gh("NvChad/nvim-colorizer.lua") })
  require("colorizer").setup({
    filetypes = { "*" },
    options = {
      parsers = {
        css = true,
        hex = { aarrggbb = true },
      },
      display = {
        mode = "background",
        virtualtext = { char = "?" },
        priority = { default = 210, lsp = 220 },
      },
    },
  })
  -- Buffers opened before the late load have missed their FileType event
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype ~= "" then
      vim.api.nvim_buf_call(buf, function()
        vim.api.nvim_exec_autocmds("FileType", { group = "ColorizerSetup", buffer = buf })
      end)
    end
  end

  vim.pack.add({ gh("mcauley-penney/visual-whitespace.nvim") })
  require("visual-whitespace").setup({
    highlight = { fg = "#181a1f", bg = "#404255" },
    space_char = " ",
    excluded = {
      buftypes = { "terminal" },
    },
  })

  if vim.g.started_by_firenvim then return end

  vim.pack.add({ gh("lukas-reineke/virt-column.nvim") })
  require("virt-column").setup({
    -- use thick ibl char
    char = "▎",
    highlight = "IblIndent",
    buftype = { "terminal" },
    exclude = {
      filetypes = {
        "claude-code",
        "help",
        "terminal",
        "nofile",
        "prompt",
        "TelescopePrompt",
        "fyler_finder",
      },
    },
  })

  vim.pack.add({ gh("kevinhwang91/nvim-hlslens") })
  vim.pack.add({ gh("petertriho/nvim-scrollbar") })

  -- scrollbar v2 draws search marks itself; hlslens only for n/N lens
  require("hlslens").setup({
    override_lens = function() end,
  })

  local options = { noremap = true, silent = true }
  local normal = function(arg, count)
    if count then
      return function()
        vim.cmd("normal! " .. vim.v.count1 .. arg)
        require("hlslens").start()
      end
    end
    return function()
      vim.cmd("normal! " .. arg)
      require("hlslens").start()
    end
  end
  vim.keymap.set("n", "*", normal("*"), options)
  vim.keymap.set("n", "#", normal("#"), options)
  vim.keymap.set("n", "g*", normal("g*"), options)
  vim.keymap.set("n", "g#", normal("g#"), options)
  vim.keymap.set("n", "n", normal("n", true), options)
  vim.keymap.set("n", "N", normal("N", true), options)

  require("scrollbar").setup({
    exclude = {
      buftypes = { "terminal", "nofile" },
    },
    providers = {
      cursor = false,
      marks = false,
      gitsigns = true,
    },
    marks = {
      GitDelete = {
        text = "┆",
      },
      Search = {
        highlight = { fg = "#5c6370" },
      },
    },
    scrollbar = {
      thumb = {
        highlight = "Cursor",
        blend = 90,
      },
      -- nvim 0.12 has no 'wrapcolumn', so pad wrapped lines to keep text off the bar
      overlap = {
        reserve = "virtual_text",
      },
    },
  })

  vim.pack.add({ gh("3rd/image.nvim") })
  require("image").setup()
end)
