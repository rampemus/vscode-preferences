" Utility functions sourced in init.lua

" Create v split
nnoremap <C-w><C-l> <C-w>k<C-w><C-v><C-w>h<C-^><C-w>l
nnoremap <C-w><C-h> <C-w>k<C-w><C-v><C-^><C-w>h

" Create h split
nnoremap <C-w><C-k> <C-w><C-s><C-^><C-w>k
nnoremap <C-w><C-j> <C-w><C-s><C-w>k<C-^><C-w>j

" Vertical splits split right Splits split below
set splitright
set splitbelow

" Like bufdo but restore the current buffer.
function! BufDo(command)
	let currentBuffer = bufnr('%')
	execute 'bufdo ' . a:command
	execute 'buffer ' . currentBuffer
endfunction
com! -nargs=+ -complete=command Bufdo call BufDo(<q-args>)

" Bufferline navigation
nnoremap gt :BufferLinePick<CR>
command! BNext call SmartBufferNext()
command! BPrev call SmartBufferPrev()

if !exists('g:vscode')
	" Cmd insert mode movement
	inoremap <a-BS> <Esc>dbxa
	" cmd-bs cmd-left cmd-right
	inoremap <char-0x15> <Esc>d^I
	inoremap <C-A> <Esc>I
	inoremap <C-E> <Esc>A
	" alt-bs
	inoremap <M-BS> <C-w>
	inoremap <char-0x1b><char-0x08> <C-w>
	" bind escape b to <C-Left>
	inoremap <A-Left> asdf
	" bind escape b, f to move cursor word right/left
	inoremap <char-0x1b>b <C-Left>
	inoremap <char-0x1b>f <Esc>ea
	nnoremap <char-0x1b>f e

	" Select command line autocomplete with arrows
	" Done without nore to override blink cmp
	cmap <Down> <C-N>
	cmap <Up> <C-P>
	cmap <C-a> <Home>

	" Alt backspace also when renaming in lsp
	cnoremap <M-BS> <C-w>
	cnoremap <char-0x1b><char-0x08> <C-w>
	" Alt right and left when renaming in lsp
	cnoremap <char-0x1b>f <C-Right>
	cnoremap <char-0x1b>b <C-Left>
endif

" Delete both sides of the cursor for matching pairs
function! SmartBackspace()
	let col = col('.') - 1
	let char = getline('.')[col - 1]
	let nextchar = getline('.')[col]

	if char ==# '(' && nextchar ==# ')'
		return "\<Right>\<BS>\<BS>"
	elseif char ==# '[' && nextchar ==# ']'
		return "\<Right>\<BS>\<BS>"
	elseif char ==# '{' && nextchar ==# '}'
		return "\<Right>\<BS>\<BS>"
	elseif char ==# "'" && nextchar ==# "'"
		return "\<Right>\<BS>\<BS>"
	elseif char ==# '"' && nextchar ==# '"' && &filetype != 'vim'
		return "\<Right>\<BS>\<BS>"
	endif

	return "\<BS>"
endfunction
inoremap <expr> <BS> SmartBackspace()

function! s:GitGutterNextHunkCycle()
	let line = line('.')
	silent! GitGutterNextHunk
	if line('.') == line
		1
		GitGutterNextHunk
	endif
endfunction

" bufnr defaults to current buffer and is not required
function UtilFiletype(...)
	let filetype = a:0 > 0 ? getbufvar(a:1, '&filetype') : &filetype
	return filetype == 'toggleterm'
	\ || filetype == 'fyler_finder'
	\ || filetype == 'claude-code'
	\ || filetype == 'blame'
	\ || filetype == 'quickfix'
	\ || filetype == 'copilot-chat'
endfunction

function SplitMode()
	" Ignore floating windows, e.g. nvim-scrollbar
	let windows = filter(getwininfo(), {_, w -> win_gettype(w.winid) !=# 'popup'})

	let utilWindows = 0
	for window in windows
		if UtilFiletype(window['bufnr'])
			let utilWindows += 1
		endif
	endfor

	return len(windows) - utilWindows > 1
endfunction

function! SmartBufferNext() abort
	if SplitMode()
		wincmd w
		return
	endif
	if UtilFiletype()
		wincmd w
		if !UtilFiletype()
			lua require('bufferline').go_to(1, true)
		endif
	else
		let s:prev_buffer_index = bufnr('%')
		lua require('bufferline').go_to(-1, true)
		if bufnr('%') != s:prev_buffer_index 
			execute 'buffer ' . s:prev_buffer_index
			BufferLineCycleNext
		else
			wincmd w
		endif
	endif
endfunction

function! SmartBufferPrev() abort
	if SplitMode() 
		wincmd W
		return
	endif
	if UtilFiletype()
		wincmd W
		if !UtilFiletype()
			lua require('bufferline').go_to(-1, true)
		endif
	else
		let s:prev_buffer_index = bufnr('%')
		lua require('bufferline').go_to(1, true)
		if bufnr('%') != s:prev_buffer_index 
			execute 'buffer ' . s:prev_buffer_index
			BufferLineCyclePrev
		else
			wincmd W
		endif
	endif
endfunction

function! CloseOtherBuffers()
	" Leave the Diffview tab first
	if &filetype == 'DiffviewFiles' || IsDiffviewWindow()
		tabclose
	endif

	" From a util window -> find the first editor window (or create a new)
	if UtilFiletype()
		let l:editor_windows = filter(getwininfo(), '!UtilFiletype(v:val.bufnr)')
		if len(l:editor_windows)
			call win_gotoid(l:editor_windows[0].winid)
		else
			" No editor window left
			let l:buffers = filter(getbufinfo({'buflisted': 1}),
				\ '!UtilFiletype(v:val.bufnr)'
				\ . ' && getbufvar(v:val.bufnr, "&filetype") !=# "claude-code"')
			topleft new
			if len(l:buffers)
				let l:sorted = sort(l:buffers, {a, b -> b.lastused - a.lastused})
				execute 'buffer ' . l:sorted[0].bufnr
			endif
		endif
	endif

	let s:current_line = line('.')
	let s:current_column = col('.')

	" Skip claude and copilot
	let l:current = bufnr('%')
	for l:buf in getbufinfo({'buflisted': 1})
		let l:filetype = getbufvar(l:buf.bufnr, '&filetype')
		if l:buf.bufnr != l:current && l:filetype !=# 'claude-code'
			silent! execute 'bd! ' . l:buf.bufnr
		endif
	endfor

	" Reopen toggleterm to fix layout if any terminals used
	if luaeval('#require("toggleterm.terminal").get_all() > 0')
		let l:win = win_getid()
		if len(filter(range(1, winnr('$')),
			\ 'getwinvar(v:val, "&filetype") ==# "toggleterm"'))
			ToggleTerm
		endif
		ToggleTerm
		call win_gotoid(l:win)
	endif

	lua require('bufferline').move_to(1)
	call cursor(s:current_line, s:current_column)
	Fyler
	wincmd w
	silent! doautocmd VimResized
endfunction
" create command CloseAllOtherBuffers that silently calls CloseOtherBuffers
command! -nargs=0 CloseAllOtherBuffers :silent call CloseOtherBuffers()

function! IsDiffviewWindow()
	try
		return luaeval('require("diffview.lib").get_current_view() ~= nil')
	catch
		return v:false
	endtry
endfunction

function! SmartBufferDelete()
	if &filetype == 'DiffviewFiles' || IsDiffviewWindow()
		if &filetype == 'claude-code'
			quit
			return
		end
		tabclose
		return
	endif

	if &diff || !has('nvim')
		" Trigger quit only on the left window
		silent lua require('barbecue.ui').toggle(true)
		wincmd h
		if &diff
			quit
			return
		endif
		wincmd l
		quit
		return
	endif

	if UtilFiletype()
		if &filetype == 'blame'
			silent BlameToggle
		else
			quit
			return
		endif
	else
		let s:current_buffer = bufnr('%')
		silent BufferLineGoToBuffer -1
		let s:last_buffer = bufnr('%')
		silent! execute 'buffer ' . s:current_buffer

		if s:last_buffer == s:current_buffer
			silent BufferLineCyclePrev
		else
			silent BufferLineCycleNext
		endif

		silent! execute 'bdelete ' . s:current_buffer
	endif

	if SplitMode()
		quit
		return
	endif

	" Remove remaining empty buffer
	if &buftype == 'nofile'
		quit
	endif
endfunction
command! -nargs=0 SmartBD :call SmartBufferDelete()
