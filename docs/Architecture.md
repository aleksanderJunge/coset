# How Coset works

Coset has three separate processes. The Mac app draws the editor, invokes TeX locally and displays the PDF. A per-folder service handles persistence, file changes and networking. An optional WebSocket relay keeps encrypted operations available between sessions. The editor works offline and the folder service also works without the editor.

## From a keystroke to a coauthor

1. The native editor applies a UTF-16 edit to an in-process Automerge replica through the [Rust bridge](../engine/src/editor.rs). Stable file IDs let cursors follow a rename. A coauthor’s range is represented by document anchors.
2. The [agent](../sync/src/agent.rs) serializes writes for the folder and journals changes in a local SQLite database. It forwards changes to other editors and queues them for active network connections. Asset bytes travel separately, keyed by content.
3. The [disk adapter](../sync/src/disk.rs) tracks each file’s last projected version, digest and filesystem identity. It rechecks the previous contents before replacing a file and records pending writes for crash recovery. External edits are applied to the previous disk version and merged with work since that version. Notifications trigger scans. Periodic scans catch missed notifications.
4. The [transport](../sync/src/net.rs) records acknowledgments and resumes each connection separately. Server and direct connections can carry the same operation. Duplicate content is recognized on receipt. Selections travel as temporary presence messages and do not enter the relay history.
5. The receiving editor applies the changes, resolves cursor anchors and schedules local typesetting. [Fast previews](../mac/Coset/FastPreview.swift) reuse a compatible preamble. [Ordinary builds](../mac/Coset/Typesetter.swift) check the result, handle references and run BibTeX as needed. Export creates a clean build.

## Other editors

Run `cargo build --locked --release`. Use `target/release/coset connect /path/to/folder` to open a JSON Lines session on standard input and output. The same binary is in `Coset.app/Contents/Helpers/coset`. Connecting starts the service if necessary. Its local socket is in a user-only directory.

A session starts with a `hello` snapshot. Match replies to the request ID (`rid`) and handle asynchronous status, change and presence events separately. A simple client can request files, then use an ID from `result.files` to read a source and submit an edit. Substitute the current file ID and sequence number in these examples.

```json
{"op":"files","rid":1}
{"op":"text","id":"FILE_ID","rid":2}
{"op":"edit","id":"FILE_ID","seq":42,"start":0,"delete":0,"text":"% Draft\n","rid":3}
```

The edit must use the latest `result.seq` and UTF-16 offsets. On a stale sequence, read again and reconcile before retrying. Use `mark` and `resolve` to translate between offsets and cursor anchors. The native editor uses the lower-level `change` operation for optimistic local edits. See [the working client tests](../tests/replicas.py) for both collaboration routes.

The default Mac state directory is `~/Library/Application Support/Coset`. Treat it as sensitive. It contains project history, recovery copies and private invite material. Keep each shared working folder at a stable path. Use `coset status`, `pause`, `resume`, `flush` and `stop` with the folder path, or `background /path/to/folder on` to keep syncing after editor exit.

## Running a relay

For a private local test, start the relay in an empty state directory and select `ws://127.0.0.1:7654` in Share → Server.

```sh
/path/to/coset relay --bind 127.0.0.1:7654 --store relay.sqlite --max-store-mib 160
```

On Linux, build the CLI with `cargo build --locked --release -p coset`. The [systemd unit](../deploy/coset-relay.service) expects the binary at `/usr/local/libexec/coset-relay` and a strong random creation key in a root-only file at `/etc/coset-relay/create-token`. Generate 32 random bytes encoded as lowercase hex. Keep the key stable across restarts. The unit passes it as a service credential. Adapt [the Caddy site](../deploy/Caddyfile) to your own hostname, use TLS and keep the relay bound to loopback. The health path checks the gateway. Test a real join to verify the relay. Allow extra disk space for SQLite journals and backups.

The Mac Share sheet accepts an operator key for a custom server. On a trusted operator Mac, the bundled `Coset --store-relay-key` command can also read the default server’s key from a secure pipe and save it to the login Keychain. It refuses to overwrite a different key. Coauthors only need the invite.

### Trust and limits

A [room invite](../sync/src/wire.rs) carries a random 256-bit secret and endpoints. The client derives an opaque room ID, authenticates content with XChaCha20-Poly1305 and uses keyed BLAKE3 tags for deduplication. Creating a protected room uses a separate proof bound to that room. The operator key stays out of invites. The relay can observe connection details, room IDs, frame types, sizes, timing and repeated content within a room.

The current service is designed for small groups of trusted people. The shared key does not identify individual writers. A leaked link exposes the history and grants editing access. Disconnecting leaves prior copies and stored data in place. Start a new room with a new link to restrict future collaboration. History is append-only with no automatic pruning. The service has no independent security audit. Keep a backup and inspect a project before running tools on it.

## Mac releases

The [build script](../scripts/build.sh) produces separate local, test and distribution bundles. The public release uses Sparkle, with the public Ed25519 key pinned in [Info.plist](../mac/Info.plist). The matching signing key belongs in the publisher’s login Keychain under `studio.coset.editor`. A fork needs its own key, bundle ID, feed URL and repository. Never include a private key in a bundle or commit.

1. Increase `CFBundleVersion` for each published build. Update `CFBundleShortVersionString`, workspace version, lockfile and [release notes](Release.md). Run the tests listed in the [README](../README.md).
2. Install both Rust standard library targets with `rustup target add aarch64-apple-darwin x86_64-apple-darwin`.
3. Run `scripts/build.sh --release` and `scripts/package.sh`. The latter signs the feed and archive, verifies both against the public key in the bundle and verifies an extracted copy of the app.
4. Push the reviewed commit and matching `vX.Y.Z` tag. Attach `dist/Coset-macOS.zip`, `dist/appcast.xml` and `dist/SHA256SUMS` to the same GitHub release. The feed points to the versioned archive. Mark the release as latest so the stable feed URL resolves.
5. Download the public assets, compare checksums and verify signatures. Keep previously published versioned archives intact.

Sparkle signing protects the update path. The current Mac preview uses an ad hoc application signature and is not notarized.
