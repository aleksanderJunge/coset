Coset 0.6.0 updates the page you’re writing while the rest of the paper finishes typesetting in the background.

### Try the faster preview

Leave **Live** on, let the first build finish and edit a paragraph you can see in the PDF. Coset remembers the TeX state near your cursor so it can redraw the visible pages first. The **Page** timer in the status bar reports how long that update took.

In tests on one Apple silicon Mac, the median time to see an edit fell from 167 ms to 52 ms across 72 warm edits in six example papers. The measurement compares the new preview with waiting for the full PDF. Opening a paper still needs a complete build.

### Keep the full PDF

Search and SyncTeX use the complete document. Coset checks the result with MacTeX after a pause and runs a fresh build for export. If the fast preview is unavailable, the regular build takes over. The new compiler runs locally and leaves shared files and Git history alone.

### Updating

Choose **Coset → Check for Updates**. Coauthors can update independently and keep working in the same project folders.

For a fresh install, download **Coset-macOS.zip**, unzip it and drag Coset into Applications. Requires macOS 14 or later on Apple silicon or Intel and MacTeX for typesetting. The Sparkle update feed and archive are signed. The app has an ad hoc signature and lacks Apple notarization, so macOS may block a fresh download.

**CosetTypeset-source.zip** contains the standalone compiler, the modified pdfTeX worker’s complete source and instructions to rebuild it. You only need the app ZIP to install Coset.
