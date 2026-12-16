Coset 0.5.0 lets you try a different proof without changing the draft your coauthor is editing. You can also see who wrote a passage and recover just the lines you need.

### Work on separate drafts

Click the branch beside the project title or choose **File → Live Branches**. **New Branch** starts from the current live files, including uncommitted changes. Everyone in the project can open the branch. Only your folder switches. Choose the same branch as a coauthor to write together again.

With Git, Coset switches the local branch first and then loads its latest synced files. You can also use live branches without Git. Coset leaves commits, pushes and merges to you. Switching in Terminal pauses folder sync until you return to the original Git branch.

### Find and recover changes

- Choose **View → Show Line Authors** to see who contributed to a line. Click a name to open the corresponding edit. Older changes may have no recorded author.
- Use **File → Project History** to name a milestone, compare drafts or save a private folder copy.
- Use **File → Show History** to compare a revision with the preceding one. Select individual changes and preview the result before restoring them.
- Coset holds suspected stale saves from other editors for private review. Reload external buffers after switching branches.

### Smoother previews

When you use a Vim change command, the PDF keeps the previous text visible while you prepare the replacement. The source still syncs immediately.

### Updating

Choose **Coset → Check for Updates** and reopen the same project folder. Coauthors can update independently. Writers on 0.4 can continue on `main`. Everyone joining another branch needs 0.5 or later.

For a fresh install, download **Coset-macOS.zip**, unzip it and drag Coset into Applications. Requires macOS 14 or later on Apple silicon or Intel. Install MacTeX for typesetting. The Sparkle feed and archive are signed. The app has an ad hoc signature and lacks Apple notarization, so macOS may block a fresh download. Keep independent backups of important work.
