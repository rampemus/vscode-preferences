set laststatus=0
set spell
" Filenames are reused per form, so skip swap prompts
set noswapfile

tnoremap <D-v> <C-w>"+
nnoremap <D-v> "+p
vnoremap <D-v> "+p
inoremap <D-v> <C-R><C-O>+
cnoremap <D-v> <C-R><C-O>+
inoremap <D-z> <Esc>ua
inoremap <silent> <D-s> <Esc>:w<CR>a
nnoremap <silent> <D-s> :w<CR>

" Cmd + Backspace/arrow
inoremap <D-BS> <C-R>=CmdBackspace()<CR>
inoremap <D-Left> <Esc>I
inoremap <D-Right> <Esc>A

function CmdBackspace()
	let l:col = col('.')
	if l:col == col('$')
		return "\<Esc>Vc"
	else
		return "\<Right>\<Esc>d^i"
	endif
endfunction

" Alt + Backspace/arrow
inoremap <M-BS> <C-w>
inoremap <M-Left> <C-Left>
inoremap <M-Right> <C-Right>
inoremap <M-Up> <C-Up>
inoremap <M-Down> <C-Down>

autocmd TextChanged * ++nested silent write

" Instead of nvim tree, escape editor
nmap - :wqa!<CR>

set guifont=Menlo:h24
set report=10
autocmd BufEnter *.txt set filetype=markdown

lua << EOF
-- Firenvim writes files relative to cwd, so use an absolute dir
local firenvim_dir = vim.fn.expand('~/Documents/firenvim')
vim.fn.mkdir(firenvim_dir, 'p')

-- Firenvim overwrites the file with the textarea on attach, so keep a copy only our writes update
local saved_dir = firenvim_dir .. '/.saved'
vim.fn.mkdir(saved_dir, 'p')
local group = vim.api.nvim_create_augroup('firenvim_restore', { clear = true })

-- React ids (e.g. :r6d: -> -id-r-6d) change per page load, so drop them from the saved key
local function saved_path(file)
	local name = vim.fn.fnamemodify(file, ':t'):gsub('%-id%-r%-%w+%-?', '')
	return saved_dir .. '/' .. name
end

vim.api.nvim_create_autocmd('BufWritePost', {
	group = group,
	pattern = firenvim_dir .. '/*',
	callback = function(args)
		local lines = vim.api.nvim_buf_get_lines(args.buf, 0, -1, false)
		local saved = saved_path(args.file)
		-- Clearing the text drops the saved copy, so it is not restored later
		if not table.concat(lines, '\n'):match('%S') then
			vim.fn.delete(saved)
			return
		end
		vim.fn.writefile(lines, saved)
	end,
})

-- Older copies are likely already posted, so do not restore them
local max_age = 24 * 60 * 60

-- Restore a recent saved copy when the textarea starts empty
vim.api.nvim_create_autocmd('BufReadPost', {
	group = group,
	pattern = firenvim_dir .. '/*',
	callback = function(args)
		local saved = saved_path(args.file)
		local current = table.concat(vim.api.nvim_buf_get_lines(args.buf, 0, -1, false), '\n')
		if vim.fn.filereadable(saved) == 0 or current:match('%S') then
			return
		end
		if os.time() - vim.fn.getftime(saved) > max_age then
			return
		end
		local lines = vim.fn.readfile(saved)
		if not table.concat(lines, '\n'):match('%S') then
			return
		end
		vim.schedule(function()
			vim.api.nvim_buf_set_lines(args.buf, 0, -1, false, lines)
			-- Writing pushes the restored text back to the textarea
			vim.api.nvim_buf_call(args.buf, function() vim.cmd('silent write') end)
		end)
	end,
})

vim.g.firenvim_config = {
	localSettings = {
		['.*'] = {
			filename = firenvim_dir .. '/{hostname%32}_{pathname%64}_{selector%120}.{extension}'
		},
	},
	globalSettings = {
		ignoreKeys = {
			all = {
				'<D-h>',
				'<D-j>',
				'<D-k>',
				'<D-l>',
				'<D-1>',
				'<D-2>',
				'<D-3>',
				'<D-4>',
				'<D-5>',
				'<D-6>',
				'<D-7>',
				'<D-8>',
				'<D-9>',
				'<D-0>',
				'<D-+>',
				'<D-->',
			},
		}
	}
}
EOF

