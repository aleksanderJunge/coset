//! One writer per project. Messages on the local, user-only Unix socket are
//! JSON lines. The native app uses the same protocol as third-party editors.
use crate::disk::{mkdir_private, Workspace};
use crate::net::{Event, Input, Signal};
use crate::sharing::Sharing;
use crate::store::{ASSET, CHANGE};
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
    sharing: Sharing,
    clients: Clients,
    last_disk: Instant,
    last_checkpoint: i64,
    disk_pending: Option<Instant>,
    alert: Option<String>,
    last_status: Value,
    menu_state: Option<Value>,
    running: bool,
    last_activity: Instant,
}
impl Agent {
    fn status(&self) -> Value {
        json!({"type":"status","pid":std::process::id(),"sync":self.sharing.summary(),"diskVersion":2,
               "disk":if self.alert.is_some(){"attention"}else if self.disk_pending.is_some(){"writing"}else{"saved"},
               "error":self.alert,"warnings":self.folder.warnings,"rules":self.folder.rules(),"seq":self.folder.store.latest().unwrap_or(-1)})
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
                   "attention":self.alert.is_some() || !self.folder.warnings.is_empty()})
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
        self.last_disk = Instant::now();
        self.disk_pending = None;
        let mut seq = self.folder.store.latest()?;
        let result = self.folder.reconcile();
        // This is the single writer. Forward exactly the changes already
        // journaled by this scan, even if a later file failed to import.
        while let Some(record) = self.folder.store.next(seq, "")? {
            seq = record.seq;
            if record.kind == CHANGE {
                self.publish(&record.bytes, None);
            }
        }
        self.alert = result.as_ref().err().map(|e| format!("{e:#}"));
        let latest = self.folder.store.latest()?;
        if latest - self.last_checkpoint >= 384 {
            self.folder.store.checkpoint(&mut self.folder.doc)?;
            self.last_checkpoint = latest;
        }
        self.notify();
        result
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
                let result = self.folder.receive(kind, &body, Some(&epoch));
                if matches!(result, Ok(true)) {
                    self.publish(if kind == ASSET { &[] } else { &body }, None);
                    self.mark_dirty();
                }
                let _ = ack.send(result.map(|_| ()));
            }
            Input::Presence(bytes) => {
                if let Ok(v) = serde_json::from_slice::<Value>(&bytes) {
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
    /// Simple plugins can submit guarded edits without linking a CRDT. The
    /// serialized event loop makes the compare and append one logical action.
    fn apply_edit(&mut self, v: &Value) -> Result<Value> {
        self.folder.check_branch()?;
        let seq = self.folder.store.latest()?;
        ensure!(
            v["seq"].as_i64() == Some(seq),
            "Stale or missing seq. Read the file again before editing."
        );
        let id = v["id"].as_str().unwrap_or("");
        let files = self.folder.doc.entries()?;
        let file = files.iter().find(|f| f.id == id);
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
        let result = (|| -> Result<(Value, Vec<u8>)> {
            let response = editor::handle(&mut self.folder.doc, v)?;
            let bytes = decode(response["data"].as_str().context("Missing delta")?)?;
            self.folder.validate()?;
            if !bytes.is_empty() {
                self.folder.store.append(CHANGE, &bytes, None)?;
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
        }
        Ok(json!({"id":response["id"],"seq":self.folder.store.latest()?}))
    }
    async fn command(&mut self, from: &str, v: &Value) -> Result<Value> {
        let op = v["op"].as_str().context("Missing operation")?;
        match op {
            "status" => Ok(self.status()),
            "files" => {
                let mut files = self.folder.doc.entries()?;
                files.retain(|f| self.folder.file_is_allowed(&f.path));
                Ok(json!({"seq":self.folder.store.latest()?,"files":files}))
            }
            "snapshot" => Ok(json!({"data":encode(&self.folder.doc.snapshot())})),
            "text" | "mark" | "resolve" => {
                let id = v["id"].as_str().context("Missing file ID")?;
                ensure!(
                    self.folder
                        .doc
                        .entries()?
                        .iter()
                        .any(|f| f.id == id && self.folder.file_is_allowed(&f.path)),
                    "No such file in this project"
                );
                let mut reply = editor::handle(&mut self.folder.doc, v)?;
                reply["seq"] = json!(self.folder.store.latest()?);
                Ok(reply)
            }
            "edit" | "create" | "rename" | "delete" => self.apply_edit(v),
            "presence" => {
                let data = serde_json::to_vec(&v["value"])?;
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
                self.folder.check_branch()?;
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
    async fn handle(&mut self, req: Request) {
        self.last_activity = Instant::now();
        match req {
            Request::Attach(id, tx) => {
                let hello = json!({"type":"hello","version":1,"data":encode(&self.folder.doc.snapshot()),
                    "root":self.folder.root,"state":self.folder.home,"status":self.status()});
                let _ = tx.try_send(Arc::new(hello.to_string()));
                self.clients.insert(id, tx);
            }
            Request::Detach(id) => {
                self.clients.remove(&id);
            }
            Request::Line(id, v) => {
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
        clients: BTreeMap::new(),
        sharing,
        last_checkpoint,
        last_disk: Instant::now(),
        disk_pending: None,
        alert: None,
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
            Some(req)=inbox.recv()=>agent.handle(req).await,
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
