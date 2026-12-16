<img src="brand/Icon-128.png" width="82" height="82" alt="The letters a and H sharing a stroke">

# Coset

Write a paper with coauthors in a native Mac editor. The project lives in an ordinary folder on each Mac. Edit offline, see a live PDF and follow a collaborator’s cursor. A single Coset service manages accounts, projects, invitations and sync.

[Download Coset for Mac](https://github.com/petitnau/coset/releases/latest/download/Coset-macOS.zip) · [Release notes and checksums](https://github.com/petitnau/coset/releases/latest) · [How sync works](docs/Architecture.md)

**Early preview for macOS 14 or newer** on Apple silicon and Intel. This build has an ad hoc code signature. It lacks Apple Developer ID signing and notarization, so macOS may block the downloaded app. You can also build from source. Use a copy of your work, keep independent backups and invite only trusted collaborators.

Unzip the download and use Finder to drag **Coset** into **Applications** before you open it. If you already opened it from Downloads, quit Coset first. Launch the copy in Applications so the updater can replace it.

![Coset project selector with three sample papers](docs/Projects.png)

## Start a paper

Open Coset to see **Projects**. Local editing works without an account. For a test paper with multiple files, a figure, equations and references, choose **Example Paper**. Install [MacTeX](https://www.tug.org/mactex/) for pdfLaTeX, BibTeX and SyncTeX.

1. Get a single-use activation key from the server operator. Enter it and choose a username. The server deletes the key when signup succeeds. If the username is taken, choose another with the same key.
2. Select **New Project**. Coset creates a project with an encrypted `main.tex` before asking for a local folder. Cancel the folder picker to open the project later.
3. Choose **Open** to create a working folder on your Mac. To choose an existing empty folder, use the project’s contextual menu. Coset remembers your choice. Edit in that folder even when you are offline.
4. To collaborate on an existing paper, copy the files you want to share into the new working folder. Opening an ordinary local folder leaves it local.

## Write with a coauthor

The project owner chooses **People** in the editor or beside the project name and enters a registered username. The recipient chooses **Invitations → Accept**, opens the project and picks their own folder. Each accepted member can read the shared history and edit the supported files. Owners can cancel an invitation or remove a member. Removal ends server access and leaves prior downloads on the former member’s Mac.

Click a coauthor’s initial to follow their cursor. In **People**, pause sync or keep it running when Coset closes. The menu bar controls active background folders.

![An invitation addressed to a sample account](docs/Invitations.png)

### Upgrading a shared project from 0.2.0

Choose **Coset → Check for Updates**. If a paper with **Needs attention** blocks the restart, close its window and run the update from Projects. Reopen the same working folder after updating. Coset replays queued edits and catches up with the other writers. Allow it to reach **Up to date**. Reload stale buffers in other editors before saving again.

### Upgrading from 0.1.0

Only the central service can connect collaborators. The previous invitation links and nearby sessions no longer work. Your working files remain on disk. Accounts are specific to this Mac login and kept in the login Keychain. There is no account transfer or recovery yet. See [the server operator guide](docs/Architecture.md#server-operations) for issuing registration keys.

## Editor and preview

Hover over a `\begin{proof}` or `\end{proof}` command to highlight its partner. Moving the caret onto the command works too.

Choose **Edit → Vim Mode** for modal editing. Press **i** to insert and **Escape** to return to Normal mode. Use `%` to jump between matching commands, `ma` to mark a position and `ysiw)` to surround a word. Add personal configuration files in **Settings → Configure Vim**. See [Vim mode](docs/Vim.md) for smooth scrolling, marks, surround commands and an example vimrc.

**Example Paper** opens a short chapter on cosets and index. In the live preview, Coset keeps the current page visible while rendering its replacement and batches rapid changes from coauthors.

## Working with files

- Use a separate folder per writer. Before opening it, put local exclusions in `.cosetignore` using Git-style patterns. The [file policy](engine/src/paths.rs) includes several source formats in addition to TeX, plus images, PDFs and fonts. Dotfiles, `.git` and common build directories are excluded. Excluding a file later cannot remove past versions from the history.
- The import limits are 4 MiB per UTF-8 source and 24 MiB per asset. Avoid another file sync service on the same folder. See **Settings → Show Recovered Files** for local recovery copies.
- Command-click source or PDF to jump between them. The preview reuses temporary output, checks compatible preamble caches against ordinary builds, and keeps the last successful PDF during errors. Export builds a clean copy. This version supports pdfLaTeX and classic BibTeX. Shell escape is disabled.
- Use the branch button to review changes, select files to commit, push or fast-forward a clean working tree. Git needs the system Git tools. Configure remotes and credentials separately. Keep the same branch checked out during collaboration. Git history and credentials stay outside the live session.

## Build and test

On a Mac with Apple command line tools, Rust 1.89 or newer and Python 3, run

```sh
scripts/build.sh
open .build/Local/Coset.app
```

For a separate universal trial build, run `scripts/build.sh --nightly` and open `.build/Nightly/Coset.app`. Nightly has a distinct bundle identifier and no production update feed. It shares the Mac account and real project folders with the release app. Use the example or a test project for experiments.

The local build uses the host architecture and disables the production update feed. The build downloads the pinned Sparkle framework and checks its SHA-256 digest. Cargo dependencies are locked. The Swift build was tested with Swift 6.3 in Swift 5 language mode.

Run the full checks with `scripts/check.sh`. They cover the Rust engine, closed account service, native UI, offline replay, Git and automatic updates.

The integration tests use temporary projects and loopback networking. Native PDF checks need MacTeX. The updater test uses a disposable app and test signing key. See the [release procedure](docs/Architecture.md#mac-releases) for universal distribution.

## Updates

The Mac release checks for updates on launch and periodically through [the signed Sparkle feed](https://github.com/petitnau/coset/releases/latest/download/appcast.xml). It announces new versions, downloads automatically and installs on quit by default. Change these options in Settings or use **Coset → Check for Updates**.

If Coset says it can’t update from its current location, macOS may be running a temporary read-only copy. Quit with **⌘Q**, move Coset to Applications in Finder if needed, and reopen it there. If a release was just published and Coset still says you’re up to date, wait a minute and check again. The feed can briefly return the previous release.

The [aH mark](brand/Design.md) comes from a left coset in group theory. The curve of the italic *a* forms the crossbar of *H*. See the [third-party notices](docs/ThirdParty.txt) for Rust dependencies. The Mac app includes Sparkle’s license in its resources.
