<img src="brand/Icon-128.png" width="82" height="82" alt="The letters a and H sharing a stroke">

# Coset

Write a LaTeX paper together in ordinary folders on your Macs. Each author has a local copy, a live PDF preview and a cursor in the shared draft. You can keep editing offline. The background service merges edits when you reconnect.

[Download Coset for Mac](https://github.com/petitnau/coset/releases/latest/download/Coset-macOS.zip) · [Release notes and checksums](https://github.com/petitnau/coset/releases/latest) · [How sync works](docs/Architecture.md)

**Early preview for macOS 14 or newer** on Apple silicon and Intel. This build has an ad hoc code signature. It lacks Apple Developer ID signing and notarization, so macOS may block the downloaded app. You can also build from source. Use a copy of your work, keep independent backups and invite only trusted collaborators.

## Try it on one Mac

1. Install [MacTeX](https://www.tug.org/mactex/) for pdfLaTeX, BibTeX and SyncTeX. You can edit and sync without TeX.
2. Open **Help → Open Example Paper**. The sample has multiple files, a vector figure, equations and a bibliography.
3. Choose **Share → This Mac → Create Invite → Open a Second Local Copy**. Edit a sentence. Follow the other writer by clicking their initials.
4. Pause sync in one window, edit both copies and resume. Compare the source and the PDFs.

## Write with a coauthor

Open a dedicated project folder with **File → Open Project**. Choose the root file beside **Typeset**. Coset saves changes as you type. For sharing, review the project files first.

- **Nearby** lets a coauthor connect directly while the host is awake.
- **Server** queues encrypted edits for offline writers. Creating a room on the default server requires an owner key. You can enter your own server URL. Enable nearby connections as well for both routes.
- **Join** by pasting the private invite in **File → Join Project** and choosing a fresh folder. The invite is sufficient to read history, edit files and invite others. Anyone who obtains it can do the same.
- **Background sync** keeps the project service running after the editor closes. The menu bar shows active folders. Disconnect keeps local files and leaves other replicas and server history intact.

This preview opens your last folder or the sample. Each project starts locally. There are no accounts, shared project directory, member roles or individual revocation yet.

## Working with files

- Use a separate folder per writer. Before opening it, put local exclusions in `.cosetignore` using Git-style patterns. The [file policy](engine/src/paths.rs) includes several source formats in addition to TeX, plus images, PDFs and fonts. Dotfiles, `.git` and common build directories are excluded. Excluding a file later cannot remove past versions from the history.
- The import limits are 4 MiB per UTF-8 source and 24 MiB per asset. Avoid another file sync service on the same folder. See **Settings → Show Recovered Files** for local recovery copies.
- Command-click source or PDF to jump between them. The preview reuses temporary output, checks compatible preamble caches against ordinary builds, and keeps the last successful PDF during errors. Export builds a clean copy. This version supports pdfLaTeX and classic BibTeX. Shell escape is disabled.
- Use the branch button to review changes, select a commit, push or fast-forward a clean working tree. Git needs the system Git tools. Configure remotes and credentials separately. Keep the same branch checked out during collaboration. Git history and credentials stay outside the live session.

## Build and test

On a Mac with Apple command line tools, Rust 1.89 or newer and Python 3, run

```sh
scripts/build.sh
open .build/Local/Coset.app
```

The local build uses the host architecture and disables the production update feed. The build downloads the pinned Sparkle framework and checks its SHA-256 digest. Cargo dependencies are locked. The Swift build was tested with Swift 6.3 in Swift 5 language mode.

```sh
cargo test --locked --release --workspace
scripts/build.sh --tests
python3 tests/replicas.py
scripts/qa.sh --integration
python3 tests/updater.py
```

The integration tests use temporary projects and loopback networking. Native PDF checks need MacTeX. The updater test uses a disposable app and test signing key. See the [release procedure](docs/Architecture.md#mac-releases) for universal distribution.

## Updates

The Mac release checks for updates on launch and periodically through [the signed Sparkle feed](https://github.com/petitnau/coset/releases/latest/download/appcast.xml). It announces new versions, downloads automatically and installs on quit by default. Change these options in Settings or use **Coset → Check for Updates**.

The [aH mark](brand/Design.md) comes from a left coset in group theory. The curve of the italic *a* forms the crossbar of *H*. See the [third-party notices](docs/ThirdParty.txt) for Rust dependencies. The Mac app includes Sparkle’s license in its resources.
