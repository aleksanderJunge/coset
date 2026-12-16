# Vim mode

Turn on **Edit → Vim Mode** in a project. Press **i** to type and **Escape** to return to Normal mode. The status bar shows your mode, a pending command and any search text. Turn Vim mode off at any time to resume standard Mac editing. Other writers keep their own settings.

## Editing a paper

| Task | Keys |
| --- | --- |
| Move by character, word or line | `h j k l`, `w b e`, `0 ^ $` |
| Jump to the first line, last line or line 42 | `gg`, `G`, `42G` |
| Type before or after the cursor, open a line | `i a`, `I A`, `o O` |
| Select characters or lines | `v`, `V` |
| Change a word or the contents of braces | `ciw`, `ci{` |
| Delete three lines, copy a line or paste | `3dd`, `yy`, `p P` |
| Indent, unindent or toggle a TeX comment | `>>`, `<<`, `gcc` |
| Search for literal text and visit matches | `/text`, `?text`, `n N` |
| Undo, redo or repeat a change | `u`, Control-R, `.` |
| Save now, typeset from scratch or close | `:w`, `:build`, `:q` |

Coset saves automatically. Undo follows the edits you made in the current file while preserving concurrent changes from other writers.

## Personal configuration

Open **Settings → Configure Vim** to create `~/.config/coset/vimrc` or add an existing file. Store personal files outside shared project folders. Each file has an independent switch. Enabled files load in list order, with later bindings overriding earlier ones. Removing an entry leaves the file on disk. Click **Reload** or type `:vimreload` after changing a file outside Coset.

```vim
" Lines that start with a double quote are comments.
set number relativenumber
set expandtab shiftwidth=2 tabstop=4
set ignorecase smartcase
inoremap jk <Esc>
let mapleader = " "
nnoremap <Leader>w :w<CR>
nnoremap <Leader>b :build<CR>
```

With this file enabled, type **jk** in Insert mode to return to Normal mode. Press **Space**, then **b** to rebuild the paper.

Coset implements a subset of Vim in its native text view. The configuration reader accepts common `set` options, a single-character leader and key mappings for Normal, Insert and Visual modes. Key mappings expand once. Unsupported directives are reported in Settings. Vimscript, plugins and shell commands do not run.
