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
5. The receiving editor applies the changes, resolves cursor anchors and schedules local typesetting. [Fast previews](../mac/Coset/FastPreview.swift) reuse a compatible preamble. [Ordinary builds](../mac/Coset/Typesetter.swift) check the result, handle references and run BibTeX as needed. Export creates a clean build.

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

## Server operations

The Linux service is built with `cargo build --locked --release -p coset`. The [systemd unit](../deploy/coset-relay.service) uses a dynamic user, a private state directory and a loopback listener. The [gateway](../deploy/Caddyfile) terminates TLS and forwards WebSocket upgrades for `/sync`. The gateway health check does not exercise the account service. The [relay](../sync/src/relay.rs) applies the [directory rules](../sync/src/directory.rs) on the same connection.

Install the Linux binary as `/usr/local/libexec/coset-relay` and the [key command](../deploy/coset-key) as `/usr/local/sbin/coset-key` owned by root with mode `0700`. From the server’s administrative shell, run

```sh
coset-key
```

Each invocation prints one new single-use key. Give that key privately to the intended person. An unused key remains valid until claimed. There is no key generation or key listing operation available over the network. A registration key creates an account and grants no project access. The project owner still needs to invite the username.

Back up the active database using SQLite’s online backup interface. Include space for the write-ahead log. The current unit sets a 160 MiB database cap. When full, remote writes fail and the folder service keeps pending changes locally. Version 0.2 adds directory tables without deleting existing project records. Legacy rooms stay inaccessible from the new protocol.

### Trust and limits

The server sees usernames, public keys, project names, membership, invitations and connection metadata. Project changes, figures and selections are encrypted on the client using XChaCha20-Poly1305. Keyed BLAKE3 tags support deduplication within a project. Members share a content key. Removing someone stops the service from sending new records to that account. It cannot retract prior downloads or rotate existing copies of the content key.

The service has no independent security audit. Use trusted coauthors, keep backups, and inspect projects before running external tools. A lost Mac Keychain cannot be recovered through a new activation key. The preview has no account recovery or automatic history pruning.

## Recovery across Mac updates

The editor keeps each unacknowledged change in a private per-folder `Outbox` under Application Support. The filename records the digest of the decoded change. On reconnect the editor validates its journal, applies the entries locally and retries them. SQLite deduplicates by kind and digest. An acknowledged edit can safely be received again after a crash.

A disk save is relative to the heads that produced the last projected bytes. Imports use a fresh Automerge actor on a fork. For an older projection, the fork is isolated to those heads while computing the edit. The exported delta excludes all changes already held by the service, including concurrent changes hidden by isolation. The service forwards the journaled bytes to its attached editors. An external program that overwrites a newer version from an older buffer can still undo new work. Compare or reload first.

Version 0.3 retains the previous local database and network protocol. If a 0.2 background service is still running, the new editor requests a graceful local shutdown once and reconnects before sending its journal.

## Mac releases

The [build script](../scripts/build.sh) produces separate local, test and distribution bundles. The public release uses Sparkle, with the public Ed25519 key pinned in [Info.plist](../mac/Info.plist). The matching signing key belongs in the publisher’s login Keychain under `studio.coset.editor`. A fork needs its own key, bundle ID, feed URL and repository. Never include a private key in a bundle or commit.

1. Increase `CFBundleVersion` for each published build. Update `CFBundleShortVersionString`, workspace version, lockfile and [release notes](Release.md). Run the tests listed in the [README](../README.md).
2. Install both Rust standard library targets with `rustup target add aarch64-apple-darwin x86_64-apple-darwin`.
3. Run `scripts/build.sh --release` and `scripts/package.sh`. The latter signs the feed and archive, verifies both against the public key in the bundle and verifies an extracted copy of the app.
4. Push the reviewed commit and matching `vX.Y.Z` tag. Attach `dist/Coset-macOS.zip`, `dist/appcast.xml` and `dist/SHA256SUMS` to the same GitHub release. The feed points to the versioned archive. Mark the release as latest so the stable feed URL resolves.
5. Download the public assets, compare checksums and verify signatures. Keep previously published versioned archives intact.
6. Check the URL that installed apps actually use. Run `curl -fsSL https://github.com/petitnau/coset/releases/latest/download/appcast.xml | cmp - dist/appcast.xml` and confirm it exits successfully. The latest redirect can briefly lag behind the versioned download. If the bytes differ, retry and inspect the release marked latest.
7. Test a writable copy of the previous release with **Coset → Check for Updates**. Verify that quitting installs the new version, then reopen it and confirm the same menu reports the current version. Use a test Mac or a separate macOS login to keep the test independent of a writing session.

Sparkle signing protects the update path. The current Mac preview uses an ad hoc application signature and is not notarized.
