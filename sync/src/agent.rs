//! One writer per project. Messages on the local, user-only Unix socket are
//! JSON lines. The native app uses the same protocol as third-party editors.
use crate::branches::Packet;
use crate::disk::{mkdir_private, Workspace};
use crate::net::{Event, Input, Signal};
use crate::sharing::Sharing;
use crate::store::{Origin, ASSET, CHANGE};
use anyhow::{bail, ensure, Context, Result};
use coset_core::{decode, digest, editor, encode, uid};
use fs2::FileExt;
use futures_util::{SinkExt, StreamExt};
use notify::{RecursiveMode, Watcher};
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;
use tokio::net::{UnixListener, UnixStream};
use tokio::sync::mpsc;
use tokio::time::{interval, Instant};
use tokio_util::codec::{Framed, LinesCodec};

pub const LINE_LIMIT: usize = 96 * 1024 * 1024;
type Outbox = mpsc::Sender<Arc<String>>;
type Clients = BTreeMap<String, Outbox>;
pub struct Paths {
    pub root: PathBuf,
    pub home: PathBuf,
    pub socket: PathBuf,
}
pub fn state_dir() -> Result<PathBuf> {
    if let Some(custom) = std::env::var_os("COSET_HOME") {
        return Ok(custom.into());
    }
    let home = PathBuf::from(std::env::var_os("HOME").context("No home directory")?);
    Ok(if cfg!(target_os = "macos") {
        home.join("Library/Application Support/Coset")
    } else {
        home.join(".local/share/coset")
    })
}
impl Paths {
    pub fn new(folder: &Path) -> Result<Self> {
        let root = folder.canonicalize()?;
        ensure!(root.is_dir(), "Expected a folder");
        let id = digest(root.as_os_str().as_encoded_bytes());
        let home = state_dir()?.join("Projects").join(&id[..24]);
        mkdir_private(&home)?;
        let stem = digest(home.as_os_str().as_encoded_bytes());
        let sockets = PathBuf::from(format!("/tmp/coset-{}", unsafe { libc::geteuid() }));
        mkdir_private(&sockets)?;
        let socket = sockets.join(format!("{}.sock", &stem[..32]));
        Ok(Self { root, home, socket })
    }
}
enum Request {
    Attach(String, Outbox),
    Line(String, Value),
    Detach(String),
    Proposal(String, Value, Result<Value>),
}
async fn connection(mut socket: UnixStream, sender: mpsc::Sender<Request>) -> Result<()> {
    let key = uid();
    let (writer, mut output) = mpsc::channel::<Arc<String>>(128);
    sender.send(Request::Attach(key.clone(), writer)).await?;
    let (read, write) = socket.split();
    let mut messages = Framed::new(read, LinesCodec::new_with_max_length(LINE_LIMIT));
    let mut frames = Framed::new(write, LinesCodec::new_with_max_length(LINE_LIMIT));
    let result = async {
        loop {
            tokio::select! {
                line=messages.next()=>{
                    let Some(line)=line else{break};
                    let value:Value=serde_json::from_str(&line?)?;
                    sender.send(Request::Line(key.clone(),value)).await?;
                }
                line=output.recv()=>{
                    let Some(line)=line else{break};
                    frames.send(line.as_str()).await?;
                }
            }
        }
        Ok(())
    }
    .await;
    let _ = sender.send(Request::Detach(key)).await;
    result
}
fn multicast(clients: &mut Clients, value: Value, skip: Option<&str>) {
    let frame = Arc::new(value.to_string());
    clients.retain(|id, tx| Some(id.as_str()) == skip || tx.try_send(frame.clone()).is_ok());
}
fn send(clients: &mut Clients, who: &str, value: Value) {
    if let Some(c) = clients.get(who) {
        if c.try_send(Arc::new(value.to_string())).is_err() {
            clients.remove(who);
        }
    }
}
struct Agent {
    folder: Workspace,
    history: crate::history::Reader,
    reviews: Vec<Value>,
    sharing: Sharing,
    clients: Clients,
    last_disk: Instant,
    last_checkpoint: i64,
    disk_pending: Option<Instant>,
    alert: Option<String>,
    checkout_blocked: bool,
    last_status: Value,
    menu_state: Option<Value>,
    running: bool,
    last_activity: Instant,
}
impl Agent {
    fn hello(&self, snapshot: &[u8]) -> Value {
        json!({"type":"hello","version":1,"data":encode(snapshot),
                "root":self.folder.root,"state":self.folder.draft_state(),
                "projectState":self.folder.home,"status":self.status()})
    }

    fn status(&self) -> Value {
        json!({"type":"status","pid":std::process::id(),"sync":self.sharing.summary(&self.folder.store),"diskVersion":9,
               "live":self.folder.store.branch_status().ok(),
               "switchPending":self.folder.switch_pending().unwrap_or(true),
               "disk":if self.alert.is_some(){"attention"}else if self.disk_pending.is_some(){"writing"}else{"saved"},
               "checkoutBlocked":self.checkout_blocked,"error":self.alert,"warnings":self.folder.warnings,"reviews":self.reviews,
               "rules":self.folder.rules(),"seq":self.folder.store.latest().unwrap_or(-1)})
    }
    fn notify(&mut self) {
        let s = self.status();
        if self.last_status != s {
            if let Err(e) = self.update_menu(&s) {
                eprintln!("Could not update background status: {e}")
            }
            multicast(&mut self.clients, s.clone(), None);
            self.last_status = s;
        }
    }
    fn update_menu(&mut self, s: &Value) -> Result<()> {
        // This is private, transient metadata for the optional macOS menu.
        // Never include endpoints, credentials, document data, or invitations.
        let value = if s["sync"]["background"] == true {
            json!({"root":self.folder.root,"pid":s["pid"],
                   "online":s["sync"]["online"],"paused":s["sync"]["paused"],
                   "attention":self.alert.is_some() || !self.folder.warnings.is_empty() || !self.reviews.is_empty()})
        } else {
            Value::Null
        };
        if self.menu_state.as_ref() == Some(&value) {
            return Ok(());
        }
        let destination = self.folder.home.join("monitor.json");
        if value.is_null() {
            if destination.exists() {
                fs::remove_file(destination)?
            }
        } else {
            let file = tempfile::NamedTempFile::new_in(&self.folder.home)?;
            serde_json::to_writer(&file, &value)?;
            file.persist(destination)?;
        }
        self.menu_state = Some(value);
        Ok(())
    }
    fn mark_dirty(&mut self) {
        self.disk_pending.get_or_insert_with(Instant::now);
    }
    fn publish(&mut self, bytes: &[u8], skip: Option<&str>) {
        if !bytes.is_empty() {
            multicast(
                &mut self.clients,
                json!({"type":"change","data":encode(bytes)}),
                skip,
            );
        }
        let _ = self.sharing.signal.send(Signal::Changed);
    }
    fn scan(&mut self) -> Result<()> {
        self.folder.doc.set_writer(self.sharing.username())?;
        self.last_disk = Instant::now();
        self.disk_pending = None;
        let mut seq = self.folder.store.latest()?;
        let result = self.folder.reconcile();
        let reviews = self.folder.reviews();
        // This is the single writer. Forward exactly the changes already
        // journaled by this scan, even if a later file failed to import.
        while let Some((at, data)) = self.folder.store.next_edit(seq)? {
            seq = at;
            self.publish(&data, None);
        }
        let result = result.and(reviews.map(|rows| self.reviews = rows));
        self.checkout_blocked = result.is_err() && self.folder.check_branch().is_err();
        self.alert = result.as_ref().err().map(|e| format!("{e:#}"));
        let latest = self.folder.store.latest()?;
        if latest - self.last_checkpoint >= 384 {
            self.folder.store.checkpoint(&mut self.folder.doc)?;
            self.last_checkpoint = latest;
        }
        self.notify();
        result
    }
    fn incoming(&mut self, kind: u8, body: &[u8], epoch: &str) -> Result<()> {
        let store = &self.folder.store;
        if store.contains_packet(kind, &digest(body))? {
            return Ok(());
        }
        let active = store.branch_id();
        let edit = if kind == CHANGE {
            active.is_empty().then_some(body)
        } else {
            match store.packet(body)? {
                Packet::Asset => {
                    if self.folder.receive(ASSET, body, Some(epoch))? {
                        self.mark_dirty();
                    }
                    return Ok(());
                }
                Packet::Fork(_) => None,
                Packet::Edit { id, delta } => (id == active).then_some(delta),
            }
        };
        if let Some(delta) = edit {
            if self.folder.receive(CHANGE, delta, Some(epoch))? {
                self.publish(delta, None);
                self.mark_dirty();
            }
        } else {
            // Persist inactive edits before acknowledging them. They must
            // never pass through the open document, disk watcher or editor.
            self.folder
                .store
                .commit_packet(kind, body, Origin::Remote(epoch), &[])?;
            self.notify();
        }
        Ok(())
    }

    fn event(&mut self, event: Event) {
        if self.sharing.generation != event.generation {
            return;
        }
        match event.input {
            Input::Received {
                kind,
                body,
                epoch,
                ack,
            } => {
                let _ = ack.send(self.incoming(kind, &body, &epoch));
            }
            Input::Presence(bytes) => {
                if let Ok(mut v) = serde_json::from_slice::<Value>(&bytes) {
                    if v["liveBranch"].as_str().unwrap_or("") != self.folder.store.branch_id() {
                        return;
                    }
                    if !self.folder.store.branch_id().is_empty() {
                        // The relay supplies the name, never trust the inner payload.
                        if !v["cursor"].is_object() {
                            return;
                        }
                        let name = v["name"].take();
                        v = v["cursor"].take();
                        v["name"] = name;
                    }
                    multicast(
                        &mut self.clients,
                        json!({"type":"presence","value":v}),
                        None,
                    );
                }
            }
            Input::Status {
                online,
                synced,
                note,
            } => {
                if let Some(v) = self.sharing.links.get_mut(event.slot) {
                    *v = json!({"online":online,"synced":synced,"note":note});
                }
                self.notify();
            }
        }
    }
    // A very short checkout can end before the next filesystem scan. Publish
    // the blocked status immediately so the editor knows to retry its durable
    // outbox when a clean scan clears the warning.
    fn check_checkout(&mut self) -> Result<()> {
        self.folder.check_branch().inspect_err(|err| {
            self.alert = Some(format!("{err:#}"));
            self.checkout_blocked = true;
            self.mark_dirty();
            self.notify();
        })
    }

    /// Simple plugins can submit guarded edits without linking a CRDT. The
    /// serialized event loop makes the compare and append one logical action.
    fn apply_edit(&mut self, v: &Value) -> Result<Value> {
        self.check_checkout()?;
        self.folder.doc.set_writer(self.sharing.username())?;
        let seq = self.folder.store.latest()?;
        let id = v["id"].as_str().unwrap_or("");
        let files = self.folder.doc.entries()?;
        let file = files.iter().find(|f| f.id == id);
        let restore = v["op"] == "restore";
        // A comparison can outlive an edit to a different chapter. A stamp
        // covers all concurrent live markers, including renames and deletion.
        if (restore || v["op"] == "dismiss") && v.get("stamp").is_some() {
            ensure!(
                v["seq"].as_i64().is_some_and(|s| s > 0 && s <= seq)
                    && file.is_some_and(|f| v["stamp"] == f.revision),
                "The file changed during review. Compare it again."
            );
        } else {
            ensure!(
                v["seq"].as_i64() == Some(seq),
                "Stale or missing seq. Read the file again before editing."
            );
        }
        let reviewed = if restore || v["op"] == "dismiss" {
            v["review"].as_str()
        } else {
            None
        };
        if v["op"] == "dismiss" {
            self.folder
                .dismiss(id, reviewed.context("Missing review")?)?;
            self.reviews = self.folder.reviews()?;
            self.notify();
            return Ok(json!({"seq":seq}));
        }
        if v["op"] != "create" {
            let f = file.context("File no longer exists")?;
            ensure!(
                self.folder.file_is_allowed(&f.path),
                "File excluded on this device"
            );
        }
        if v["op"] == "rename" || v["op"] == "create" {
            let path = v["path"].as_str().context("Missing path")?;
            ensure!(
                self.folder.file_is_allowed(path),
                "Unsupported or excluded path"
            );
            ensure!(
                coset_core::paths::file_type(path) == Some(file.is_some_and(|f| !f.is_text())),
                "File type mismatch"
            );
        }
        if v["op"] == "edit" || v["op"] == "create" {
            let text = v["text"].as_str().unwrap_or("");
            ensure!(
                text.len() <= 4 * 1024 * 1024 && !text.contains('\0'),
                "Only UTF-8 source up to 4 MiB is accepted"
            );
            if v["op"] == "edit" {
                let current = self.folder.doc.text(id)?;
                let start = v["start"].as_u64().context("Missing start")? as usize;
                let end = start
                    .checked_add(v["delete"].as_u64().context("Missing delete")? as usize)
                    .context("Invalid edit")?;
                let mut count = 0;
                let mut valid = false;
                for ch in current.chars() {
                    if count == start {
                        valid = true
                    }
                    if count >= end {
                        break;
                    }
                    count += ch.len_utf16();
                }
                ensure!(
                    (valid || count == start) && count == end,
                    "Range must be on UTF-16 character boundaries"
                );
            }
        }
        let batch;
        let command = if restore {
            ensure!(
                file.is_some_and(|f| f.is_text()),
                "Select a source file to restore."
            );
            if let Some(token) = reviewed {
                self.folder.review(id, token)?;
            }
            batch = json!({"op":"batchEdit","id":id,"edits":v["edits"],"restoring":true});
            &batch
        } else {
            v
        };
        let result = (|| -> Result<(Value, Vec<u8>)> {
            let response = editor::handle(&mut self.folder.doc, command)?;
            let bytes = decode(response["data"].as_str().context("Missing delta")?)?;
            self.folder.validate()?;
            if !bytes.is_empty() {
                self.folder.store.commit_event(
                    CHANGE,
                    &bytes,
                    if restore {
                        Origin::Restore(reviewed)
                    } else {
                        Origin::Local
                    },
                    &[],
                )?;
            }
            Ok((response, bytes))
        })();
        let (response, bytes) = match result {
            Ok(data) => data,
            Err(error) => {
                self.folder.doc = self.folder.store.load()?;
                return Err(error);
            }
        };
        if !bytes.is_empty() {
            self.publish(&bytes, None);
            self.mark_dirty();
            if reviewed.is_some() {
                self.reviews = self.folder.reviews()?;
                self.notify();
            }
        }
        Ok(json!({"id":response["id"],"seq":self.folder.store.latest()?}))
    }
    /// A named version is a metadata-only change. Restoring a historical
    /// file creates one ordinary edit on top of the current graph.
    fn apply_version(&mut self, v: &Value) -> Result<Value> {
        self.scan()?;
        self.folder.doc.set_writer(self.sharing.username())?;
        let naming = v["op"] == "nameVersion";
        let version = if naming && v.get("version").is_none() {
            self.folder.doc.version()
        } else {
            crate::timeline::version(v)?
        };
        let (bytes, origin) = if naming {
            let name = v["name"].as_str().context("Choose a version name.")?;
            (
                self.folder.doc.bookmark(version.clone(), name)?,
                Origin::Local,
            )
        } else {
            let id = v["id"].as_str().context("Missing file ID")?;
            let old = self
                .folder
                .doc
                .entries_at(&version)?
                .into_iter()
                .find(|f| f.id == id)
                .context("This file did not exist in that version.")?;
            ensure!(
                self.folder.file_is_allowed(&old.path),
                "That path is excluded on this Mac."
            );
            let latest = self.folder.store.latest()?;
            let now = self.folder.doc.entries()?.into_iter().find(|f| f.id == id);
            if let Some(file) = &now {
                ensure!(
                    self.folder.file_is_allowed(&file.path),
                    "That path is excluded on this Mac."
                );
                ensure!(
                    v["stamp"] == file.revision
                        && v["seq"].as_i64().is_some_and(|s| s > 0 && s <= latest),
                    "The file changed during review. Compare it again."
                );
            } else {
                ensure!(
                    v["stamp"].as_str() == Some("") && v["seq"].as_i64() == Some(latest),
                    "The project changed. Compare it again before bringing back this file."
                );
            }
            if let Some(hash) = &old.blob {
                let bytes = self
                    .folder
                    .store
                    .asset(hash)?
                    .context("Waiting for the previous asset to sync.")?;
                ensure!(digest(&bytes) == *hash, "Could not verify the old asset.");
            }
            (
                self.folder.doc.restore_file(&old, &version)?,
                Origin::Restore(None),
            )
        };
        ensure!(
            !bytes.is_empty() && self.folder.record(CHANGE, &bytes, origin)?,
            "No new version was saved."
        );
        self.publish(&bytes, None);
        self.mark_dirty();
        Ok(json!({"seq":self.folder.store.latest()?, "version":version}))
    }

    fn switch_branch(&mut self, op: &str, v: &Value) -> Result<Value> {
        ensure!(
            self.clients.len() == 1,
            "Close other editors connected to this folder before switching live branches."
        );
        let result = if op == "retryBranch" {
            self.folder.recover_switch()
        } else {
            self.scan()?;
            let (to, create) = if op == "createBranch" {
                (
                    "",
                    Some(
                        v["name"]
                            .as_str()
                            .context("Enter a name for the new live branch.")?,
                    ),
                )
            } else {
                (v["to"].as_str().context("Choose a live branch.")?, None)
            };
            self.folder.switch_live(to, create, self.sharing.username())
        };
        if let Err(error) = result {
            if self.folder.switch_pending().unwrap_or(true) {
                self.alert = Some(format!("{error:#}"));
                self.checkout_blocked = true;
                self.notify();
            }
            return Err(error);
        }
        self.history = crate::history::Reader::default();
        // The switch has already committed. Cache the exact snapshot sent
        // to the editor so returning to this branch needs only its new edits.
        // A cache write failure must not turn a completed switch into an error.
        let snapshot = self.folder.doc.snapshot();
        self.last_checkpoint = if self.folder.doc.missing_dependencies() {
            0
        } else {
            self.folder
                .store
                .save_checkpoint(&snapshot)
                .unwrap_or_else(|e| {
                    eprintln!("Could not cache local branch after switching: {e}");
                    0
                })
        };
        self.reviews.clear();
        self.alert = None;
        self.checkout_blocked = false;
        let _ = self.sharing.signal.send(Signal::Changed);
        // The reply carries a new snapshot. Never multicast a delta between
        // branches, even if they happen to have identical current contents.
        self.mark_dirty();
        Ok(self.hello(&snapshot))
    }

    async fn command(&mut self, from: &str, v: &Value) -> Result<Value> {
        let op = v["op"].as_str().context("Missing operation")?;
        match op {
            "status" => Ok(self.status()),
            "createBranch" | "switchBranch" | "retryBranch" => self.switch_branch(op, v),
            "files" => {
                let mut files = self.folder.doc.entries()?;
                files.retain(|f| self.folder.file_is_allowed(&f.path));
                Ok(json!({"seq":self.folder.store.latest()?,"files":files}))
            }
            "snapshot" => Ok(json!({"data":encode(&self.folder.doc.snapshot())})),
            "text" | "mark" | "resolve" => {
                let id = v["id"].as_str().context("Missing file ID")?;
                let stamp = self
                    .folder
                    .doc
                    .entries()?
                    .into_iter()
                    .find(|f| f.id == id && self.folder.file_is_allowed(&f.path))
                    .context("No such file in this project")?
                    .revision;
                let mut reply = editor::handle(&mut self.folder.doc, v)?;
                reply["seq"] = json!(self.folder.store.latest()?);
                if op == "text" {
                    reply["stamp"] = json!(stamp);
                }
                Ok(reply)
            }
            "edit" | "create" | "rename" | "delete" => self.apply_edit(v),
            "review" => self.folder.review(
                v["id"].as_str().context("Missing file ID")?,
                v["review"].as_str().context("Missing review")?,
            ),
            "nameVersion" | "restoreFile" => self.apply_version(v),
            "restore" | "dismiss" => {
                // Include unsampled disk writes in the version check.
                self.scan()?;
                self.apply_edit(v)
            }
            "presence" => {
                let branch = self.folder.store.branch_id();
                let data = if branch.is_empty() {
                    serde_json::to_vec(&v["value"])?
                } else {
                    // Legacy clients ignore presence messages without a session.
                    serde_json::to_vec(&json!({"liveBranch":branch,"cursor":v["value"]}))?
                };
                ensure!(data.len() <= 4096, "Presence too large");
                let _ = self.sharing.signal.send(Signal::Presence(data));
                multicast(
                    &mut self.clients,
                    json!({"type":"presence","value":v["value"]}),
                    Some(from),
                );
                Ok(json!({}))
            }
            "change" => {
                self.check_checkout()?;
                let data = decode(v["data"].as_str().context("Missing edit data")?)?;
                let token = digest(&data);
                if let Some(expected) = v["token"].as_str() {
                    ensure!(token == expected, "Corrupt edit")
                }
                if !data.is_empty() && self.folder.receive(CHANGE, &data, None)? {
                    self.publish(&data, Some(from));
                    self.mark_dirty();
                }
                Ok(json!({"token":token}))
            }
            "flush" => {
                self.scan()?;
                Ok(self.status())
            }
            "attach" | "pause" | "resume" | "disconnect" | "background" => {
                if op == "attach" {
                    self.scan()?;
                    if self.sharing.config.is_none() {
                        ensure!(
                            fs::read_dir(&self.folder.root)?
                                .all(|e| e.is_ok_and(|e| e.file_name() == ".DS_Store")),
                            "Choose an empty folder for a shared project."
                        );
                    }
                }
                let value = self
                    .sharing
                    .configure(&self.folder.store, &self.folder.home, v)
                    .await?;
                self.notify();
                Ok(value)
            }
            "stop" => {
                let _ = self.scan();
                self.running = false;
                Ok(json!({}))
            }
            _ => bail!("Unknown operation {op}"),
        }
    }
    // Runs on the sole folder writer. The history worker may have run for
    // several seconds. Include unsampled external saves, compare both live
    // tips and only then journal the worker's ordinary tracked suggestion.
    fn publish_passage(&mut self, plan: Value) -> Result<Value> {
        use crate::comparison::STALE;
        ensure!(
            plan["parent"] == self.folder.store.branch_id() && !self.folder.switch_pending()?,
            STALE
        );
        self.scan()?;
        let child = plan["from"].as_str().context(STALE)?;
        ensure!(
            plan["username"] == json!(self.sharing.username())
                && plan["rules"] == self.folder.rules()
                && plan["heads"] == json!(self.folder.doc.version())
                && plan["lastEdit"] == self.folder.store.last_edit(child)?,
            STALE
        );
        let bytes = decode(plan["data"].as_str().context(STALE)?)?;
        ensure!(self.folder.receive(CHANGE, &bytes, None)?, STALE);
        self.publish(&bytes, None);
        self.notify();
        Ok(json!({"thread":plan["thread"],"id":plan["id"]}))
    }

    async fn handle(&mut self, req: Request, inbox: &mpsc::Sender<Request>) {
        self.last_activity = Instant::now();
        match req {
            Request::Attach(id, tx) => {
                let snapshot = self.folder.doc.snapshot();
                let hello = self.hello(&snapshot);
                let _ = tx.try_send(Arc::new(hello.to_string()));
                self.clients.insert(id, tx);
            }
            Request::Detach(id) => {
                self.clients.remove(&id);
            }
            Request::Proposal(id, mut reply, plan) => {
                if !self.clients.contains_key(&id) {
                    return;
                }
                let result = plan.and_then(|plan| self.publish_passage(plan));
                reply["ok"] = json!(result.is_ok());
                match result {
                    Ok(data) => reply["result"] = data,
                    Err(e) => reply["error"] = json!(format!("{e:#}")),
                }
                send(&mut self.clients, &id, reply);
            }
            Request::Line(id, mut v) => {
                // Legacy integrations only know the original draft. A delayed
                // edit, restore or cursor must never follow a branch switch.
                if !matches!(
                    v["op"].as_str(),
                    Some(
                        "status"
                            | "stop"
                            | "flush"
                            | "pause"
                            | "resume"
                            | "disconnect"
                            | "background"
                            | "attach"
                    )
                ) && v["branchID"].as_str().unwrap_or("") != self.folder.store.branch_id()
                {
                    send(
                        &mut self.clients,
                        &id,
                        json!({"type":"reply","op":v["op"],"rid":v["rid"],
                        "ok":false,"error":"The live branch changed. Reopen this draft before continuing."}),
                    );
                    return;
                }
                if v["op"] == "suggestBranch" {
                    v["username"] = json!(self.sharing.username());
                    let sender = inbox.clone();
                    let client = id.clone();
                    let mut reply = json!({"type":"reply","op":v["op"],"rid":v["rid"]});
                    let header = reply.clone();
                    if let Err(e) = self.history.submit(
                        &self.folder,
                        self.sharing.config.is_some(),
                        &v,
                        move |result| {
                            let _ = sender.blocking_send(Request::Proposal(client, header, result));
                        },
                    ) {
                        reply["ok"] = json!(false);
                        reply["error"] = json!(format!("{e:#}"));
                        send(&mut self.clients, &id, reply);
                    }
                    return;
                }
                if matches!(
                    v["op"].as_str(),
                    Some(
                        "compareBranch"
                            | "history"
                            | "revision"
                            | "blame"
                            | "timeline"
                            | "versionFiles"
                            | "versionFile"
                            | "versionAsset"
                            | "exportVersion"
                    )
                ) {
                    let Some(client) = self.clients.get(&id).cloned() else {
                        return;
                    };
                    // Reserve space before queuing the read. A stalled client
                    // must not block other editors or lose a requested reply.
                    let Ok(slot) = client.try_reserve_owned() else {
                        self.clients.remove(&id);
                        return;
                    };
                    let header = json!({"type":"reply","op":v["op"],"rid":v["rid"]});
                    let mut reply = header.clone();
                    let result = self.history.submit(
                        &self.folder,
                        self.sharing.config.is_some(),
                        &v,
                        move |result| {
                            reply["ok"] = json!(result.is_ok());
                            match result {
                                Ok(data) => reply["result"] = data,
                                Err(e) => reply["error"] = json!(format!("{e:#}")),
                            }
                            slot.send(Arc::new(reply.to_string()));
                        },
                    );
                    if let Err(e) = result {
                        let mut reply = header;
                        reply["ok"] = json!(false);
                        reply["error"] = json!(format!("{e:#}"));
                        send(&mut self.clients, &id, reply);
                    }
                    return;
                }
                let result = self.command(&id, &v).await;
                if v["op"] != "presence" || result.is_err() || v.get("rid").is_some() {
                    let mut reply =
                        json!({"type":"reply","op":v["op"],"rid":v["rid"],"ok":result.is_ok()});
                    match result {
                        Ok(data) => reply["result"] = data,
                        Err(e) => reply["error"] = Value::String(format!("{e:#}")),
                    }
                    send(&mut self.clients, &id, reply);
                }
            }
        }
    }
}

pub async fn run(paths: Paths, stay: bool) -> Result<()> {
    let lock = fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(paths.home.join("agent.lock"))?;
    lock.try_lock_exclusive()
        .context("Another Coset service is active for this folder")?;
    let folder = Workspace::open(&paths.root, &paths.home)?;
    let (msg_tx, mut inbox) = mpsc::channel(256);
    let (event_tx, mut events) = mpsc::channel(192);
    let mut sharing = Sharing::new(event_tx);
    let last_checkpoint = folder.store.latest()?;
    let _ = fs::remove_file(&paths.socket);
    let listener = UnixListener::bind(&paths.socket)?;
    fs::set_permissions(&paths.socket, fs::Permissions::from_mode(0o600))?;
    let restore = sharing.restore(&folder.store, &folder.home).await;
    let mut agent = Agent {
        folder,
        history: crate::history::Reader::default(),
        reviews: Vec::new(),
        clients: BTreeMap::new(),
        sharing,
        last_checkpoint,
        last_disk: Instant::now(),
        disk_pending: None,
        alert: None,
        checkout_blocked: false,
        last_status: Value::Null,
        menu_state: None,
        running: true,
        last_activity: Instant::now(),
    };
    let _ = agent.scan();
    if let Err(e) = restore {
        agent
            .sharing
            .links
            .push(json!({"online":false,"synced":false,"note":format!("{e:#}")}));
    }
    let (fs_tx, mut dirty) = mpsc::channel::<()>(1);
    let mut watcher = notify::recommended_watcher(move |ev: notify::Result<notify::Event>| {
        if ev.is_ok_and(|e| !e.kind.is_access()) {
            let _ = fs_tx.try_send(());
        }
    })
    .ok();
    if let Some(w) = &mut watcher {
        let _ = w.watch(&paths.root, RecursiveMode::Recursive);
    }
    let mut tick = interval(Duration::from_millis(40));
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut terminate = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())?;
    while agent.running {
        tokio::select! {
            accepted=listener.accept()=>{
                let (socket,_)=accepted?;
                tokio::spawn(connection(socket,msg_tx.clone()));
            }
            Some(req)=inbox.recv()=>agent.handle(req,&msg_tx).await,
            Some(event)=events.recv()=>agent.event(event),
            Some(_)=dirty.recv()=>agent.mark_dirty(),
            _=tick.tick()=>{
                if agent.disk_pending.is_some_and(|d|d.elapsed()>=Duration::from_millis(65))||agent.last_disk.elapsed()>=Duration::from_secs(3){
                    let _=agent.scan();
                }
                if !stay&&agent.clients.is_empty()&&agent.last_activity.elapsed()>Duration::from_secs(8)
                    &&!agent.sharing.config.as_ref().is_some_and(|s|s.background){break}
            }
            _=terminate.recv()=>break,
            _=tokio::signal::ctrl_c()=>break,
        }
    }
    let _ = agent.scan();
    let _ = fs::remove_file(paths.home.join("monitor.json"));
    agent.folder.store.checkpoint(&mut agent.folder.doc)?;
    let _ = fs::remove_file(&paths.socket);
    // Give the per-client writer a chance to deliver the final local reply.
    tokio::time::sleep(Duration::from_millis(40)).await;
    Ok(())
}
