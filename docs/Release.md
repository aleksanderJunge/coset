Coset 0.8.0 helps you find the right theorem, cite a paper and complete LaTeX commands as you write.

### Find a result or citation

- Type `\ref{` and part of a label, title or statement. Choose **+ Add label…** for a result that needs a label. Coset inserts the label and reference together, even across files.
- Type `\cite{` and search linked BibTeX files by author, title, year or key. In **Example Paper**, try `\cite{Judson`.
- Press **Tab** to insert a result. **Go to Definition** (⌃⌘J) opens the statement or bibliography entry. **Go Back** (⌘[) returns to your sentence. These searches work offline, even before the first PDF.

### Complete commands and environments

Coset suggests commands from your paper and installed MacTeX packages. Type `\beg` on a blank line, press **Tab** and choose an environment to insert both ends. In a fraction, Tab moves from the numerator to the denominator and then out.

Change `proof` in `\begin{proof}` and the matching `\end{proof}` follows in the same file. This also works with Vim’s `ciw`. In Suggesting, review both name changes together. You can turn off linked names and automatic command suggestions independently in **Settings**.

### Update Coset

Choose **Coset → Check for Updates** in the regular app. Quit normally to install, then reopen your usual folder. macOS may ask for Keychain access again.

For a fresh install, download **Coset-macOS.zip**, unzip it and drag Coset into Applications. Requires macOS 14 or later on Apple silicon or Intel and MacTeX for typesetting. The Sparkle feed and update archive are signed. The app has an ad hoc signature and lacks Apple notarization, so macOS may block a fresh download.

**CosetTypeset-source.zip** includes the standalone compiler, the modified pdfTeX worker’s complete source and rebuild instructions.
