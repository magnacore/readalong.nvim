" The progress bar for status lines written in Vimscript, such as vim-airline:
" "━━━━━━────── 2:13/7:04" while the file in the window is being read, else "".
function! readalong#progress() abort
  return v:lua.require'readalong'.progress()
endfunction
