Coset 0.8.1 fixes a long wait when opening a live branch with thousands of edits. In 0.8.0, reopening the project during a switch could leave an empty editor showing “Connecting…” for several minutes.

### Faster branch switching

- On the first visit to a branch, Coset reuses saved work from the original draft wherever the two histories match. It loads the remaining edits in groups.
- After each switch, Coset saves a local snapshot of the draft so it can reopen quickly. All individual revisions remain in File History.
- The editor now tells you when it’s opening the local copy. The PDF pane waits for the project to open before prompting you to choose a document.

Coauthors can update independently. Switching branches affects only your local folder.

### Update Coset

Choose **Coset → Check for Updates** in the regular app. Quit normally to install, then reopen your usual folder. macOS may ask for Keychain access again.

For a fresh install, download **Coset-macOS.zip**, unzip it and drag Coset into Applications. Requires macOS 14 or later on Apple silicon or Intel and MacTeX for typesetting. The Sparkle feed and update archive are signed. The app has an ad hoc signature and lacks Apple notarization, so macOS may block a fresh download.

**CosetTypeset-source.zip** includes the standalone compiler, the modified pdfTeX worker’s complete source and rebuild instructions.
