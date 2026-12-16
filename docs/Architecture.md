# How Coset works

Coset opens to a project directory. A single server at `coset.petitnau.com` manages registration, invitations, membership and encrypted project records. The Mac app renders the editor and runs TeX. A separate service per open folder handles persistence, file changes and sync. The user can keep writing without a network connection. The app and its background service have a fixed endpoint. There is no direct peer connection or alternative server setting.

## Activation and project access

- The server operator generates a random 150-bit activation key locally. Only its hash is stored in the activation table. The Mac picks a private account seed before sending a registration request. In one SQLite transaction the server deletes the key and creates the account. Failure rolls back both operations. Duplicate usernames and invalid input leave the key usable.
- The [Mac account](../mac/Coset/Account.swift) derives separate account, key agreement and per-project credentials. The account seed stays in the login Keychain. An interrupted signup can confirm the account using its independent authentication credential. The server keeps no redeemed key record.
- [Project creation](../engine/src/records.rs) prepares a random project key and encrypts the first Automerge change locally. A transaction commits the name, owner, initial membership and ciphertext together. The first open on each Mac materializes that same draft.
- The [directory client](../mac/Coset/Directory.swift) looks up a registered recipient by exact username. It encrypts the project key for that person using authenticated [HPKE](https://www.rfc-editor.org/rfc/rfc9180.html) through [CryptoKit](https://developer.apple.com/documentation/cryptokit/hpke). The encryption context includes project, owner and recipient. The server is trusted to associate usernames with the correct public keys.
- Pending invitations show up in the recipient’s account. The server withholds the encrypted key and sync access until acceptance. The folder process receives only a project-specific credential and the project key. The server verifies membership when connecting and transferring records, and identifies the writer in forwarded cursor messages.

## From a keystroke to a coauthor

1. The native editor applies a UTF-16 edit to an in-process Automerge replica through the [Rust bridge](../engine/src/editor.rs). Stable file IDs let cursors follow a rename. A coauthor’s range is represented by document anchors.
2. The [agent](../sync/src/agent.rs) serializes writes for the folder and journals changes in a local SQLite database. It forwards changes to other editors and queues them for active network connections. Asset bytes travel separately, keyed by content.
3. The [disk adapter](../sync/src/disk.rs) tracks each file’s last projected version, digest and filesystem identity. It rechecks the previous contents before replacing a file and records pending writes for crash recovery. External edits are applied to the previous disk version and merged with work since that version. Notifications trigger scans. Periodic scans catch missed notifications.
4. The [transport](../sync/src/net.rs) records acknowledgments and resumes each connection separately. Duplicate content is recognized on receipt after a reconnect. Selections travel as temporary presence messages and do not enter the relay history.
5. The receiving editor applies the changes, resolves cursor anchors and sends an immutable snapshot to [CosetTypeset](../typeset/README.md). The editor controls typing delays, Vim replacement boundaries and presentation. The compiler owns its private files, TeX processes, dependency cache, diagnostics and SyncTeX. A cursor hint lets it process the unchanged prefix in advance. [Regular builds](../typeset/Sources/CosetTypeset/Compiler.swift) check the result, handle references and run BibTeX as needed. Export creates a clean build.

The optional [native page worker](../typeset/Native/README.md) runs only on the writer's Mac. [LivePages](../typeset/Sources/CosetTypeset/LivePages.swift) keeps a short-lived copy of the loaded document and one checkpoint at the edit. The editor can move that checkpoint as the cursor moves. Only the latest waiting edit needs to render. The host can start rendering proposed local text while it records the edit. [PageSurface](../mac/Coset/PageSurface.swift) displays only accepted revisions, with no pending replacement, at the same viewport and zoom. It draws from a PDF prefix on a background queue. PDFKit retains its whole document for navigation. A complete replacement is drawn behind the stationary page, and the same region is then drawn from the complete PDF to avoid a change of rasterization. Any interaction or layout change removes this temporary layer. No preview bytes, process images or compiler intermediates participate in sync or Git.

## Other editors

Run `cargo build --locked --release`. Use `target/release/coset connect /path/to/folder` to open a JSON Lines session on standard input and output. The same binary is in `Coset.app/Contents/Helpers/coset`. Connecting starts the service if necessary. Its local socket is in a user-only directory.

A session starts with a `hello` snapshot. Match replies to the request ID (`rid`) and handle asynchronous status, change and presence events separately. A simple client can request files, then use an ID from `result.files` to read a source and submit an edit. Substitute the current file ID and sequence number in these examples.

```json
{"op":"files","rid":1}
{"op":"text","id":"FILE_ID","rid":2}
{"op":"edit","id":"FILE_ID","seq":42,"start":0,"delete":0,"text":"% Draft\n","rid":3}
```

The edit must use the latest `result.seq` and UTF-16 offsets. On a stale sequence, read again and reconcile before retrying. Use `mark` and `resolve` to translate between offsets and cursor anchors. The native editor uses the lower-level `change` operation for optimistic local edits. See [the working client tests](../tests/replicas.py) for the account and sync flow.

The default Mac state directory is `~/Library/Application Support/Coset`. Treat it as sensitive. It contains project history, recovery copies and per-project credentials. Keep each shared working folder at a stable path. Use `coset status`, `pause`, `resume`, `flush` and `stop` with the folder path, or `background /path/to/folder on` to keep syncing after editor exit.

## Live branches in 0.5

The [folder service](../sync/src/agent.rs) owns the active branch for one working folder. All project members can open all branches. A branch is identified by its immutable random ID. The original draft has ID `""` and the display name `main`, regardless of its local Git branch name. A branch switch starts in a local client. Receiving a record from another Mac never triggers a checkout.

The [branch journal](../sync/src/branches.rs) uses the existing encrypted project log. Original changes keep their existing record format. A fork records a name, creator, parent ID and the digests of the exact change packets in its base. This includes changes inherited from earlier branches. Two Macs can assign different local sequences to the same history, so a sequence alone cannot identify the fork. The manifest grows with the number of changes, and a single record must fit within the 24 MiB asset limit.

Alternate edits and fork records travel as encrypted blobs. A version prefix and a keyed BLAKE3 tag derived from the project key distinguish them from figures. Old clients retain and acknowledge these blobs while applying only original changes. An upgraded client indexes previously downloaded packets. The relay uses the existing membership checks, ordering, receipts and recovery protocol. It does not need the TeX source, Git credentials or a new database schema. Branch membership is the same as project membership.

Each folder has one upload queue. Inactive edits are saved before acknowledgement and stay out of the editor and disk projection. A connection-local SQLite view selects the inherited changes and the branch’s own edits. File History, Project History and blame read this view. A missing base packet, unsatisfied dependency or unavailable asset stops activation. The active branch has its own checkpoint and edit outbox. Presence on alternate branches includes the branch ID. Older clients ignore its unfamiliar envelope.

Read `status.live` from the initial `hello` or a status response. It contains `id`, `name` and the `branches` array. Put the **current** `branchID` on document, history, presence and switching requests. Omitting it selects the original draft and fails on an alternate branch. Give `switchBranch` the **destination** in `to`. On success, the reply’s `result` is a new `hello`. Replace the editor replica, clear outstanding input from the old branch, and use the new `state` directory for queued edits. `projectState` is the project-wide directory for recovery copies. A folder switch requires a single connected client.

```json
{"op":"createBranch","branchID":"","name":"proof","rid":20}
{"op":"text","branchID":"PROOF_ID","id":"FILE_ID","rid":21}
{"op":"switchBranch","branchID":"PROOF_ID","to":"","rid":22}
{"op":"switchBranch","branchID":"","to":"PROOF_ID","rid":23}
```

### A project and its Git checkout

The [switch transaction](../sync/src/disk/live.rs) runs on the folder’s single writer. First it reconciles the current folder and checks for outstanding recovery writes, external saves and queued edits. It resolves the destination replica, verifies the existing files, saves the changed bytes in a private staging directory and records an intent in SQLite before changing disk contents.

For a [local Git repository](../sync/src/disk/local_git.rs), the service verifies the branch, commits and clean index. Only files whose Git entries differ need the underlying committed bytes restored before Git runs. Coset runs a guarded local switch with hooks, remote guessing and recursive submodules disabled. It creates a missing ref at the current commit without tracking a remote. Creating a new live draft refuses an unrelated existing Git branch with a different tip. Different live branches can have the same name after concurrent offline creation. The picker shows a short ID in that case, and each Mac keeps a separate local Git reference for each draft.

The service writes the selected live files over the checkout, then updates the branch pin and projection together. The watcher sees the final projection, so intermediate checkout files never become ordinary project edits. A folder without Git skips the checkout. A restart checks where Git stopped, restores the previous overlay or completes the selected one, and refuses to overwrite an unexpected file. While `switchPending` is true the folder stays read-only. Preserve outside changes, correct the checkout and use `retryBranch` with the current `branchID` to retry. See the [disposable branch tests](../tests/branches.py).

The [checkout guard](../sync/src/disk/checkout.rs) remembers the first Git HEAD it sees, including the symbolic branch reference. Only a successful Coset switch moves that pin. A normal commit advances a branch without changing that reference. A detached HEAD pins the commit itself. The guard checks the nearest checkout, including a parent repository or a linked worktree with a verified link back to its root. If metadata goes missing or Git holds an index or HEAD lock, reconciliation waits. It checks again after discovery and before replacing or retiring files. These checks reduce races with other processes. They cannot make two independent filesystem writers atomic.

While blocked, incoming project records still reach the local journal. The editor shows the shared text read-only, leaves the other checkout alone, and retries queued edits in order on return. A clean checkout will pick up the latest shared text. Local changes present on the original branch still go through normal external edit handling. A branch rename also changes the pinned reference. Return to the original branch or open a fresh project folder to bind another checkout.

The Git panel runs explicit operations at the project root. For a chapter within a larger repository, use the repository's own tools to avoid committing a parent index from the chapter. Pull, reset, merge or a single-file checkout on the same branch can change the shared draft. For an isolated experiment use a separate working tree outside the shared folder. See the [two-writer branch test](../tests/checkout.py).

## Project History in 0.5

The service already stores encrypted changes and content-addressed assets in its ordered relay log. The [relay](../sync/src/relay.rs) adds a receipt for each new record, including project creation. It writes the authenticated uploader and server time in milliseconds to `frame_info` in the same SQLite transaction. A duplicate upload never changes the receipt. The uploader can be the coauthor who supplied the record after recovery. Receipt time orders neither authorship nor offline composition. Old records have no receipt metadata.

- **Compatibility.** A client requests the optional `timeline` capability in Hello. After a confirming Welcome, each persisted frame going to that client has a sequence number, receipt time, username length and username, followed by the same encrypted packet. Zero time and empty username mark an unknown receipt. Other connections use the original sequence and packet. Cursor presence is unchanged. The [wire tests](../sync/src/wire.rs) cover receipt framing.
- **Order.** The [client](../sync/src/net.rs) maps each confirmed server position to a durable local event, including its own echoed uploads. The download cursor and that mapping advance together. An existing Mac backfills any missing prefix, deduplicating by content. A new server history identifier invalidates the mapping and resets the upload cursor so surviving copies can supply missing data. Local-only projects use local journal order.
- **Content.** The [timeline reader](../sync/src/timeline.rs) replays that order on its own replica. The server sees ciphertext for file paths, text, assets and version labels. A name is an empty Automerge change carrying the encrypted label and the exact target heads, even when naming a past draft. This avoids copying every file or creating a change to the text. A name received ahead of its dependencies appears once the target can be read. Clients can still read downloaded versions offline.
- **Restore.** Two old versions are compared read-only. For the live project the Mac proposes UTF-16 edits or one file restore, checks for a changed file, and asks the service to scan and check again before appending. An intervening change to the same file invalidates the selection. A deleted file requires an unchanged local sequence and a free original path. Restoring preserves the current path after a rename. Changes still in flight from an offline coauthor can later merge in the ordinary way. There is no project-wide rewind.

### Project history API

`timeline` returns `versions`, `through`, `generation`, `shared` and `more`. Use the last row’s `first` as the exclusive `before` bound for older pages. Each row has an immutable `version` array of hashes. A row’s `seq` denotes a position in this timeline. Use the local `seq` from `files` or `text` for edits. An unnamed row can carry `prior` for the state before that group. The browser groups up to 100 consecutive edits by the same writer and uploader at most 60 seconds apart. Set `expanded` to see individual records. Use `named` to see just milestones.

```json
{"op":"timeline","rid":11}
{"op":"timeline","generation":"GENERATION","before":100,"expanded":true,"rid":12}
{"op":"versionFiles","version":["HEAD"],"generation":"GENERATION","rid":13}
{"op":"versionFile","id":"FILE_ID","version":["HEAD"],"generation":"GENERATION","rid":14}
{"op":"versionAsset","id":"FILE_ID","hash":"ASSET_HASH","version":["HEAD"],"generation":"GENERATION","rid":15}
{"op":"nameVersion","name":"First submission","version":["HEAD"],"rid":16}
{"op":"exportVersion","version":["HEAD"],"generation":"GENERATION","rid":17}
{"op":"restoreFile","id":"FILE_ID","version":["HEAD"],"seq":42,"stamp":"CURRENT_REVISION","rid":18}
```

Pass every hash in the selected version. Omit `version` on `nameVersion` to mark the current draft. Omit it on `versionAsset` to request a verified live figure. Asset previews use unpadded URL-safe base64 up to 8 MiB. Larger assets remain available in full in folder copies. Each export writes checked files into a new private subfolder of Recovered Files using the current inclusion policy. The operation returns its `folder` and file `count`. Use an empty `stamp` only for a deleted file. Selective restores use the file API below. See [the timeline tests](../tests/timeline.py).

## Authors and line history

The [writer label](../engine/src/authorship.rs) is part of the encrypted Automerge change. A shared writer’s actor ID starts with 16 fresh random bytes, then the ASCII tag `coset/user/1/` and the canonical username. Separate processes, forks and account changes use independent actor IDs. The editor uses the username attached to the folder. The service uses the same account for imports, restores and guarded edits submitted through the local socket. Local-only folders keep random actor IDs. This needs no server upgrade or journal rewrite. An older client can read an annotated change and continue writing unnamed changes.

History returns the writer’s self-reported `author` and the server receipt’s authenticated `uploader` separately. Either can be null. The label is for collaboration and provides no cryptographic proof of individual authorship. A client with the project key can supply arbitrary changes. Recovery can deliver an edit through a different account. Unknown writers may have a six-character `session` display label derived from the actor hash. Multiple sessions can belong to one person. Comparisons use full identities. Bundles or ambiguous dependency replays can have no single author.

The read-only `blame` query resolves the Automerge operation IDs of visible text to exact original changes. It never diffs the paper against every older revision. Each line lists the most recent surviving contribution from each distinct writer or unknown session, using server order when available and local order for pending changes. Indentation and line breaks only supply credit for otherwise blank lines. An empty trailing line has no contributor. Deletions remain visible in File History. A restore attributes newly inserted text to the person who restored it. Excluded historical paths cannot supply attribution. The [Mac ruler](../mac/Coset/LineAuthors.swift) requests this data only when visible and only enables links after checking the active file’s current revision stamp.

## File History and review in 0.5

The [history reader](../sync/src/history.rs) opens the local journal read-only on a separate worker. It indexes a single active text file by ID, skips asset records and keeps each revision’s Automerge heads. [Batch replay](../engine/src/history.rs) checks ordinary changes and their dependencies in order, then reads the markers at each set of heads. Compound records, duplicates and queued dependencies use normal Automerge loading. It discards the in-memory cache after a minute of inactivity. A checkpoint speeds up normal opening without removing earlier records.

`event_info` records the local receipt time in milliseconds and the origin of new text changes in the same transaction as the journal entry. Origins are `local`, `remote`, `external` and `restore`. Records from older clients on this Mac are `legacy` with a null time. Origin describes how the change reached this folder. It does not identify a person. Local sequence numbers can differ across Macs.

An optional `operation` field comes from explicit markers for `external` saves or `restore` operations inside the change. A coauthor can see these even when their journal records the origin as `remote`. A missing marker gives no information about the command that produced an edit.

In **File History**, the default **Previous revision** comparison reads two immutable versions of a single file. The editor uses the most recent included file revision before the selected row’s `first`, including across page boundaries. Subtracting one from a project sequence could land on an edit to another file or an asset. Grouped rows show the effect of the entire group. The first available revision opens as source. Live changes do not invalidate a historical pair.

The journal records changes to the replica. One command, including an undo of a grouped edit, can emit several changes. A retry sends the same bytes with the same tag. The relay accepts each tag once per room. A fresh edit that puts back the same text has a new change ID. Neither a return to previous text nor a session ID establishes which command or person initiated it.

**Group edits** only changes how the reader presents records. It groups ordinary edits from the same Automerge actor and origin up to 15 seconds apart, with a maximum of 100 steps. For legacy records with no timestamp it looks for successive changes from the same actor, including a deletion followed by an insertion and runs of typing along adjacent character IDs. These are presentation heuristics. The reader keeps separate rows for first appearances, renames, marked external saves, restores and records it cannot classify. To recognize a return to an earlier draft it uses operation counts to find candidates and compares BLAKE3 digests of the complete UTF-8 versions. It checks at most 16 candidates per page. A match can leave different Automerge heads and cursor anchors. The reader retains every revision and never rewrites those heads.

**Current file** reads the latest text and stamp from the service. Only this comparison can prepare a selective restore. An external save held for review always uses the current file. Switching comparisons clears the selection and checks the live stamp again before applying any changes.

### Local API

Use a current, included text file ID. Match responses by `rid` because history reads may complete after later requests. The following requests use example values.

```json
{"op":"history","id":"FILE_ID","members":true,"rid":4}
{"op":"history","id":"FILE_ID","expanded":true,"before":30,"rid":5}
{"op":"revision","id":"FILE_ID","revision":18,"rid":6}
{"op":"text","id":"FILE_ID","rid":7}
{"op":"blame","id":"FILE_ID","rid":9}
{"op":"restore","id":"FILE_ID","seq":42,"stamp":"CURRENT_STAMP","edits":[{"start":120,"delete":0,"text":"Proof.\\n"}],"rid":8}
```

- `history` returns the project sequence, current file stamp, `revisions` newest first and a `more` flag. Each row has `seq`, `first`, `path`, `origin`, `recorded` and `count`. For the next page send the last row’s `first` as the exclusive `before` bound. Pages contain up to 80 rows. Pass `members: true` to include each group's actual sequence numbers and receipt times, newest first. An optional `unchangedSince` identifies the preceding revision whose text matches the group's final text. Pass `expanded: true` for the individual revisions.
- `revision` takes the row’s `seq` as `revision` and returns historical text and path. `text` returns the current text, project `seq` and file `stamp`. The latter covers all concurrent live markers. Compare those strings locally. Keep the two sequence numbers separate.
- `blame` returns the project `seq`, file `stamp`, `lines` and `revisions`. The first entry in `lines` covers source line 1. Each entry contains zero or more local revision numbers. Look them up by `seq` in `revisions`. The same credit fields (`author`, `session`, `uploader`, `local`, `recorded`) appear on file revisions, groups and individual members. To open a specific edit, request expanded history with `before` set to its sequence plus one and check that the first returned sequence matches.
- `restore` submits sorted, disjoint UTF-16 ranges against that one current text. The agent scans the folder and verifies the stamp before making a single new change. With a matching stamp, edits to another chapter are allowed. Without a stamp, the project sequence must still match. If rejected, read again and ask the writer to review a fresh comparison. Never automatically retry old offsets.
- `status.reviews` lists pending private saves with `id`, `token`, `path` and `recorded`. Read one using `{"op":"review","id":"FILE_ID","review":"TOKEN","rid":9}`. Add `review` to a restore to resolve the proposal in the same transaction. To keep the current file, use `dismiss` with the ID, token in `review`, current sequence and stamp. Dismissal removes only the notice.
- `status.sync.pending` counts locally generated records awaiting acknowledgment, capped at 1,001. `lastUpload` is the local time of the last server receipt in milliseconds, or null. A pending review is private and has its own status. A client can finish network sync while an external proposal is under review.

### Saving from another editor

An ordinary file cannot identify the version an editor had open. The [external save check](../sync/src/disk/review.rs) remembers up to four previous projection heads for files affected by incoming changes. It looks for a return to those bytes, edits elsewhere that undo an incoming change, and unusually large deletions. The service verifies private copies of the previous disk text and proposed replacement before recording a review and writing the known version back. Pending bytes stay out of the shared journal. Repeated saves of the same proposal are deduplicated.

When switching drafts, the service remembers the previous projected heads for that branch. For source paths with different text in the two drafts, it also keeps the previous bytes locally until the next switch. This lets a late save from an old buffer enter review without merging the other branch into the current replica.

This check is a heuristic for replacements at the same path. It can miss old buffers or hold an intentional deletion. It cannot retroactively guard projections made entirely by earlier versions. Keep independent backups. The [client tests](../tests/history.py) cover old and new helpers, restart, stale writes, concurrent review and a fresh reader.

## Server operations

The Linux service is built with `cargo build --locked --release -p coset`. The [systemd unit](../deploy/coset-relay.service) uses a dynamic user, a private state directory and a loopback listener. The [gateway](../deploy/Caddyfile) terminates TLS and forwards WebSocket upgrades for `/sync`. The gateway health check does not exercise the account service. The [relay](../sync/src/relay.rs) applies the [directory rules](../sync/src/directory.rs) on the same connection.

Install the Linux binary as `/usr/local/libexec/coset-relay` and the [key command](../deploy/coset-key) as `/usr/local/sbin/coset-key` owned by root with mode `0700`. From the server’s administrative shell, run

```sh
coset-key
```

Each invocation prints one new single-use key. Give that key privately to the intended person. An unused key remains valid until claimed. There is no key generation or key listing operation available over the network. A registration key creates an account and grants no project access. The project owner still needs to invite the username.

Follow the [backup and recovery runbook](Recovery.md) to create and check encrypted online snapshots. Restoring a raw snapshot can reuse positions with the old history identifier and leave writers silently out of sync. Stage a restore with fresh identifiers and reviewed membership before resuming writes. Include space for the write-ahead log. The current unit sets a 160 MiB database cap. When full, remote writes fail and the folder service keeps pending changes locally. Version 0.2 adds directory tables without deleting existing project records. Legacy rooms stay inaccessible from the new protocol.

### Trust and limits

The server sees usernames, public keys, project names, membership, invitations, connection metadata and the account and acceptance time for each new upload. Project changes, figures and selections are encrypted on the client using XChaCha20-Poly1305. Keyed BLAKE3 tags support deduplication within a project. Members share a content key. Removing someone stops the service from sending new records to that account. It cannot retract prior downloads or rotate existing copies of the content key.

The service has no independent security audit. Use trusted coauthors, keep backups, and inspect projects before running external tools. A lost Mac Keychain cannot be recovered through a new activation key. The preview has no account recovery or automatic history pruning.

## Recovery across Mac updates

The editor keeps each unacknowledged change in a private per-branch `Outbox` under Application Support. The filename records the digest of the decoded change. On reconnect the editor validates its journal, applies the entries locally and retries them. SQLite deduplicates by kind and digest. An acknowledged edit can safely be received again after a crash.

A disk save is relative to the heads that produced the last projected bytes. Imports use a fresh Automerge actor on a fork. For an older projection, the fork is isolated to those heads while computing the edit. The exported delta excludes all changes already held by the service, including concurrent changes hidden by isolation. The service forwards the journaled bytes to its attached editors. An external program that overwrites a newer version from an older buffer can still undo new work. Compare or reload first.

Version 0.5 retains existing changes and negotiates optional receipt metadata with the server. New local tables are additive. If an older background service is running, the editor requests a graceful local shutdown once and reconnects to a service advertising `diskVersion` 7 before sending its journal. Each writer needs the new service on their own Mac to get external save review and author labels.

## Mac releases

The [build script](../scripts/build.sh) produces separate local, test and distribution bundles. The public release uses Sparkle, with the public Ed25519 key pinned in [Info.plist](../mac/Info.plist). The matching signing key belongs in the publisher’s login Keychain under `studio.coset.editor`. A fork needs its own key, bundle ID, feed URL and repository. Never include a private key in a bundle or commit.

1. Increase `CFBundleVersion` for each published build. Update `CFBundleShortVersionString`, workspace version, lockfile and [release notes](Release.md). Run the tests listed in the [README](../README.md).
2. Install both Rust standard library targets with `rustup target add aarch64-apple-darwin x86_64-apple-darwin`.
3. Build the [native preview worker](../typeset/Native/README.md) with `typeset/Native/build.sh`. Run `COSET_PAGE_ENGINE=1 scripts/check.sh`, `COSET_PAGE_ENGINE=1 scripts/build.sh --release` and `scripts/package.sh`. Packaging signs the feed and archive, verifies both against the public key in the bundle, verifies an extracted app and prepares the corresponding source.
4. Push the reviewed commit and matching `vX.Y.Z` tag. Attach `dist/Coset-macOS.zip`, `dist/appcast.xml`, `dist/CosetTypeset-source.zip` and `dist/SHA256SUMS` to the same GitHub release. Verify all four assets before publishing. The feed points to the versioned app archive. Mark the release as latest so the stable feed URL resolves.
5. Download the public assets, compare checksums and verify signatures. Keep previously published versioned archives intact.
6. Check the URL that installed apps actually use. Run `curl -fsSL https://github.com/petitnau/coset/releases/latest/download/appcast.xml | cmp - dist/appcast.xml` and confirm it exits successfully. The latest redirect can briefly lag behind the versioned download. If the bytes differ, retry and inspect the release marked latest.
7. Test a writable copy of the previous release with **Coset → Check for Updates**. Verify that quitting installs the new version, then reopen it and confirm the same menu reports the current version. Use a test Mac or a separate macOS login to keep the test independent of a writing session.

Sparkle signing protects the update path. The current Mac preview uses an ad hoc application signature and is not notarized.
