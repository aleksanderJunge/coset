# Vim mode

Turn on **Edit → Vim Mode** in a project. Press **i** to type and **Escape** to return to Normal mode. The status bar shows your mode, a pending command and any search text. Turn Vim mode off at any time to resume standard Mac editing. Other writers keep their own settings.

When a change command such as `Vc` or `ciw` removes some text, the live PDF keeps the last page visible until you insert replacement text or leave Insert mode. A coauthor using Coset 0.5 or later gets the same preview behavior for up to four seconds. Source edits still sync immediately. Use **Typeset** for an explicit build at any time.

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

## Suggesting with Vim

Press **⇧⌘K** to switch between Editing and Suggesting. Try `ciw`, type your replacement and press Escape. The deletion and the new word form one suggestion. Use `u` to undo that command or **⌃R** to redo it. Your coauthors can keep writing while you suggest. Commands such as surround that touch two separate places keep the intervening text available to other writers.

Both Suggestions and Proposed give Vim the clean proposed source. A crossed-out word cannot be yanked or matched by a motion. **Original** is read only until you switch back to Editing or choose another view. Edits to a file in a separate terminal Vim session still count as external saves.

## Keyboard macros

In Normal mode, type `qa` to start recording into register `a`. Look for **recording @a** in the status bar. Perform your edits, return to Normal mode and press `q` to stop. Use `@a` to play it, `@@` to repeat the last macro, or `5@a` to play it five times. Start with `qA` to append to the same recording.

For example, to turn a list of lines into LaTeX list items, start at the first line. Type `qaI\item `, press Escape, then type `j0q`. This adds the first item and moves down. Type `3@a` to process the next three lines. One `u` undoes that counted playback.

Recordings live in the current editor session. They use letters and digits, stay separate from ordinary yanks, and never enter a paper or sync to a coauthor. Only the resulting edits or tracked suggestions sync. Recorded mappings play as their expanded commands. Command-key shortcuts, mouse actions and input method composition are outside the recorder. Changing tabs or leaving the editor cancels an unfinished recording.

Playback stops on a failed line movement or missing search target. Nested calls are supported up to 12 levels. Recursion, closing a paper and undo or redo during playback are blocked. A recording or playback is limited to 4,096 keys.

## References and completion

In Insert mode, type `\ref{` or `\cite{` and search by key or a few words. Use the arrow keys and Return, keypad Enter or Tab to choose a result. Insert mappings take priority. **Shift–Return** starts a plain line. Escape closes the list and returns to Normal mode. In Normal mode, **Control-]** follows a reference or citation to its definition. **Control-T** returns to the previous position.

Place the cursor on `proof` inside `\begin{proof}`. Type `ciwequation` and press Escape. Coset changes the matching ending in the same file to `\end{equation}`. One `u` restores both names. To edit them separately, turn off linked environment names in Settings.

When a command takes several arguments, Tab advances through them. The completion list takes priority while it is visible. A recorded completion replays the chosen text, even if the order of the list changes.

In an `itemize`, `enumerate` or `description` block, Return in Insert mode continues the list at the current indentation. Shift–Return keeps writing the same item on another line. In a description, Return or Tab moves from the term to its text. On an empty final item after another item, Return steps outside the matching end. Disable this in **Settings → Editor**.

Use **⌃⌘R** on a key to find its definitions and uses, including from the bibliography. You can also choose **View → Check References**.

## Matching commands and scrolling

Hover over `\begin{proof}` or put the caret anywhere in the command. Coset highlights both ends of that proof, even when it contains another proof. Hovering leaves your selection alone. Highlighting works with Vim mode off.

Press `%` on a delimiter to jump to its partner. On plain text, Coset first looks for a pair on the rest of the line, then for an enclosing environment. A count such as `50%` goes to that percentage of the file.

| Keys | Result |
| --- | --- |
| `vie`, `vae` | Select the body of the innermost environment, or include both commands |
| `v2ae` | Select the next enclosing environment |
| `cie`, `dae` | Replace the body, or delete the entire environment |
| `v%`, `d%` | From a matching command, select or delete through its partner |
| `vi$`, `va$` | Select dollar math without or with the enclosing dollars |

Matching recognizes literal environment names, including starred names, paired brackets, `\left` and `\right`, `\(...\)`, `\[...\]` and dollar math. The matcher skips comments, escaped characters, `\verb` and common verbatim environments. It works within one file and does not expand TeX macros.

**Control-D** and **Control-U** move half a window down and up. **Control-F** and **Control-B** move a full window with two lines of overlap. Hold a key or reverse direction to adjust the destination while scrolling. A count like `5` followed by **Control-D** sets the subsequent half-page distance to five displayed rows. Scrolling respects **System Settings → Accessibility → Display → Reduce motion**. Use `:set nosmoothscroll` for instant movement or `:set smoothscroll` to bring the animation back.

## Marks

Type `ma` to mark the current character. Type `'a` to jump to the first nonblank character on its line, or `` `a `` to return to the exact position. Lowercase marks belong to the current file. Uppercase marks such as `mA` work from any file in this project. A jump to `` `A `` opens that file if necessary.

Named marks stay on this Mac and follow edits using the same anchors as live cursors. Another writer can use the same letter independently. Coset keeps the mark and the file identifier in local preferences. It reads the text of the line when you open the list.

| Keys | Result |
| --- | --- |
| `:marks`, `:marks a-cA` | Show all named marks or the requested subset. Click a row to jump |
| `:delmarks a-c`, `:delmarks!` | Clear a range or all lowercase marks in this file |
| `''`, <code>&#96;&#96;</code> | Return to the previous jump, by line or exact position |
| `]'`, `['` | Jump to the next or previous marked line |
| <code>]&#96;</code>, <code>[&#96;</code> | Jump to the next or previous lowercase mark, including on this line |
| <code>&#96;.</code>, <code>&#96;^</code> | Return to the last change or the last Insert exit |
| <code>&#96;&lt;</code>, <code>&#96;&gt;</code> | Visit the ends of the last Visual selection |

## Surround

The native bindings follow [Kana’s surround mappings](https://github.com/kana/vim-surround/blob/master/doc/surround.txt). Try these in order, starting with the cursor on the word `orbit`.

| Keys | Text |
| --- | --- |
| `ysiw)` | `(orbit)` |
| `cs)[` | `[ orbit ]` |
| `ds[` | `orbit` |
| `ysiwc` then `emph` and Return | `\emph{orbit}` |
| `cscl` then `proof` and Return | `\begin{proof}orbit\end{proof}` |
| `dsl` | `orbit` |

- **Add** with `ys`, a motion or text object, then a replacement. Try `ysiw"`, `ys2w]` or `yss}` for the current line. `yS` puts the wrapper on separate lines and indents the body. For a proof around the current line, type `ySSl`, enter `proof` and press Return.
- **Change** with `cs`, the current surround and its replacement. **Delete** with `ds` and the current surround. `ds2)` removes the second enclosing pair of parentheses. Use `.` to repeat a Normal-mode surround. Escape cancels a prompt.
- **Visual** uses `s` for an inline wrap and `S` for an indented wrap. With `V` both place the wrapper on separate lines. For a column, press Control-V and extend the rectangle with movement keys. `s` wraps each row and `S` skips trailing spaces. Block selection currently supports surround operations.
- **Insert** uses Control-S or Control-G then `s`. Type a replacement and keep typing between the two ends. Use Control-G then `S` for a multiline pair. Control-S twice also works.

Use `)`, `]`, `}` or `>` for a tight pair. The aliases are `b`, `r`, `B` and `a`. As replacements, `(`, `[` and `{` add spaces inside. As targets, opening brackets trim the spaces inside. Quotes, backticks, `$` and other punctuation wrap both sides.

For a **LaTeX environment**, use `l` or `\` and enter its name. `proof[Sketch]` keeps the optional title on the opening command. For a **TeX command**, use `c` and enter a name such as `textbf`. Use `t` or `<` for a tag, including any attributes, and finish with `>` or Return. Use `f` for a function call.

The two ends travel as one edit. The original characters between them keep their identities. If a coauthor edits the middle while you enter a name, those edits stay inside. If a delimiter changes, Coset cancels the pending change. Undo checks the boundaries again.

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
call SurroundRegister('g', 'xx', "\\emph{\r}")
```

With this file enabled, type **jk** in Insert mode to return to Normal mode. Press **Space**, then **b** to rebuild the paper.

The last line creates a personal surround. `ysiwxx` turns `orbit` into `\emph{orbit}`. The single `\r` stands for the passage. Double the backslash in a double-quoted string to insert a literal TeX backslash. To remove the template in a later file, add `call SurroundUnregister('g', 'xx')`.

Registrations can ask for text. For example, `ysiwzz` with this template asks for an environment name once. The repeated `\1` reuses your answer.

```vim
call SurroundRegister('g', 'zz', "\\begin{\1Environment \1}\r\\end{\1\1}")
```

Numbered fields `\1` through `\7` insert literal answers. A `'b'` registration has priority over `'g'` for the same key. All open buffers read your enabled personal files. To put a marker after pairs you create in Insert mode, add `let g:surround_insert_tail = "<++>"`.

Coset implements a subset of Vim in its native text view. The configuration reader accepts common `set` options, a single-character leader, literal surround registrations and key mappings for Normal, Insert and Visual modes. Key mappings expand once. Unsupported directives are reported in Settings. Regular-expression substitutions inside templates are unsupported. Vimscript, plugins and shell commands do not run.
