Coset 0.7.0 adds tracked changes, comments, account recovery and Vim macros.

### Review a paper together

Choose **Editing → Suggesting** above the source or press **⇧⌘K**. Type directly in the paper. Coauthors can discuss, accept or reject each change. Select a passage and press **⌥⌘K** to comment, or mention someone with **@username**.

Switch between **Original**, **Suggestions** and **Proposed** to compare the approved paper with the proposed wording. You can preview and export either edition. Suggestions stay out of your local TeX files and Git until accepted.

### Prepare for a new Mac

In **Projects → Account**, choose **Create Recovery File**. Save the encrypted `.corec` file outside your papers, keep its code separately and verify it. Anyone with both can access your account. Back up unsent work and local files separately. Restoring your account leaves other Macs signed in.

### Write and typeset

- In Vim Normal mode, type `qa` to record a macro, press `q` to stop and use `@a` to replay it. Macros work in Suggesting mode too.
- The live preview prepares common fonts in the background to reduce the pause when you first use bold, italic or monospaced text.

### Update Coset

Choose **Coset → Check for Updates** and reopen your usual folder. Each reviewer needs 0.7 or later to see suggestions and comments. Older versions show approved text. macOS may ask for Keychain access again.

For a fresh install, download **Coset-macOS.zip**, unzip it and drag Coset into Applications. Requires macOS 14 or later on Apple silicon or Intel and MacTeX for typesetting. The Sparkle feed and update archive are signed. The app has an ad hoc signature and lacks Apple notarization, so macOS may block a fresh download.

**CosetTypeset-source.zip** includes the standalone compiler, the modified pdfTeX worker’s complete source and rebuild instructions. You only need the app ZIP to install Coset.
