Coset 0.4.0 highlights matching LaTeX commands. Hover over `\begin{proof}` or place the caret on it to see both ends of the proof. Matching works with Vim mode on or off.

### Try it in Vim mode

Choose **Edit → Vim Mode**. Open **Example Paper** and try the first proof in `main.tex`.

- Press `%` to jump between matching commands. Use `vie` to select the body of an environment or `vae` to include both commands.
- Scroll smoothly with **Control-D** and **Control-U**. Coset respects Reduce Motion. Use `:set nosmoothscroll` for instant scrolling.
- Press `ma` to mark a position and `'a` to return to its line. Uppercase marks such as `mA` work across files in a project. Type `:marks` to see your marks. They stay on your Mac and follow edits by coauthors.
- Type `ysiw)` to wrap a word in parentheses, `cs)]` to change them to brackets and `ds]` to remove them. To turn selected lines into a proof, press `S` then `l`, type `proof` and press Return.

Surround edits preserve the text between the delimiters. Undo checks both ends before changing them, so a coauthor’s edits inside a passage survive. See the [Vim guide](https://github.com/petitnau/coset/blob/v0.4.0/docs/Vim.md) for block selections, Insert mode and personal templates.

### Updating

Choose **Coset → Check for Updates** and reopen the same project folder. Each Mac can update independently.

For a fresh install, download **Coset-macOS.zip**, unzip it and drag Coset into Applications. Requires macOS 14 or later on Apple silicon or Intel. Install MacTeX for typesetting. The Sparkle feed and archive are signed. The app has an ad hoc signature and lacks Apple notarization, so macOS may block a fresh download. Keep independent backups of important work.
