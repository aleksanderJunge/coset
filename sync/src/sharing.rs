//! Each attachment has a single route, fixed in the client binary.
//! There is no host field in project state or in editor commands.
use crate::net::{Event, Link, Signal};
use crate::store::Store;
use crate::wire::Member;
use anyhow::{bail, ensure, Context, Result};
use coset_core::{decode, records::RecordKey};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::Path;
use tokio::sync::{broadcast, mpsc};
use tokio::task::JoinHandle;

const STATE: &str = "coset_account_v2";
#[derive(Clone, Serialize, Deserialize)]
pub struct Settings {
    key: RecordKey,
    member: Member,
    pub paused: bool,
    pub background: bool,
}
pub struct Sharing {
    pub config: Option<Settings>,
    pub signal: broadcast::Sender<Signal>,
    pub generation: u64,
    pub links: Vec<Value>,
    task: Option<JoinHandle<()>>,
    sender: mpsc::Sender<Event>,
}
impl Drop for Sharing {
    fn drop(&mut self) {
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }
}
impl Sharing {
    pub fn username(&self) -> Option<&str> {
        self.config
            .as_ref()
            .map(|settings| settings.member.username.as_str())
    }

    pub fn new(sender: mpsc::Sender<Event>) -> Self {
        Self {
            config: None,
            signal: broadcast::channel(128).0,
            generation: 0,
            links: vec![],
            task: None,
            sender,
        }
    }
    pub fn summary(&self, db: &Store) -> Value {
        match &self.config {
            None => {
                json!({"mode":"local","links":[],"online":false,"paused":false,"background":false})
            }
            Some(c) => {
                let room = c.key.room();
                let progress = crate::net::uploads(db, &room).ok();
                let pending = progress.map(|(count, _)| count);
                json!({"mode":"project","room":room,"username":c.member.username,"links":self.links,
                "pending":pending, "lastUpload":progress.and_then(|(_,last)| last),
                "historyThrough":db.shared_through().ok(),
                "online":self.links.first().is_some_and(|l|l["online"]==true),
                "synced":pending==Some(0) && self.links.first().is_some_and(|l|l["synced"]==true),
                "paused":c.paused,"background":c.background})
            }
        }
    }
    pub async fn restore(&mut self, db: &Store, home: &Path) -> Result<()> {
        // Old peer settings can never reconnect. Keep original history intact.
        self.config = db.get(STATE)?;
        if let Some(c) = &self.config {
            db.enable_branches(&c.key)?;
        }
        self.start(home).await;
        Ok(())
    }
    async fn start(&mut self, home: &Path) {
        self.generation += 1;
        self.links.clear();
        if let Some(task) = self.task.take() {
            task.abort();
            let _ = task.await;
        }
        let Some(c) = &self.config else { return };
        if c.paused {
            return;
        }
        let link = Link {
            key: c.key.clone(),
            member: c.member.clone(),
            home: home.to_owned(),
            slot: 0,
            input: self.sender.clone(),
            signal: self.signal.clone(),
            generation: self.generation,
        };
        self.links
            .push(json!({"online":false,"synced":false,"note":"Connecting"}));
        self.task = Some(tokio::spawn(link.run()));
    }
    pub async fn configure(&mut self, db: &Store, home: &Path, v: &Value) -> Result<Value> {
        let op = v["op"].as_str().context("Expected a sync operation")?;
        let mut next = self.config.clone();
        match op {
            "attach" => {
                ensure!(
                    v.get("url").is_none()
                        && v.get("address").is_none()
                        && v.get("nearby").is_none(),
                    "The server is fixed."
                );
                let key = RecordKey::parse(v["key"].as_str().context("Missing project key")?)?;
                ensure!(v["room"] == key.room(), "Wrong project key.");
                let username = crate::directory::username(
                    v["username"].as_str().context("Missing username")?,
                )?;
                let ticket = v["ticket"]
                    .as_str()
                    .context("Missing project access")?
                    .to_owned();
                ensure!(decode(&ticket)?.len() == 32, "Invalid project access.");
                if let Some(c) = &next {
                    ensure!(
                        c.key.room() == key.room() && c.member.username == username,
                        "Another project already uses this folder."
                    );
                } else {
                    ensure!(
                        db.latest()? == 0,
                        "Choose a new, empty folder for this project."
                    );
                }
                db.enable_branches(&key)?;
                next = Some(Settings {
                    key,
                    member: Member { username, ticket },
                    paused: next.as_ref().is_some_and(|c| c.paused),
                    background: next.as_ref().is_some_and(|c| c.background),
                });
            }
            "pause" | "resume" => {
                next.as_mut().context("No connected project")?.paused = op == "pause"
            }
            "background" => {
                let c = next.as_mut().context("No connected project")?;
                c.background = v["enabled"].as_bool().context("Missing setting")?;
            }
            "disconnect" => {
                ensure!(
                    db.branch_id().is_empty(),
                    "Switch back to the main draft before disconnecting this folder."
                );
                next = None
            }
            _ => bail!("Unknown sync operation"),
        }
        match &next {
            Some(c) => db.set(STATE, c)?,
            None => db.delete(STATE)?,
        }
        self.config = next;
        if op != "background" {
            self.start(home).await;
        }
        Ok(self.summary(db))
    }
}
