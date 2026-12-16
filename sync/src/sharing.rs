use crate::net::{Event, Link, Signal};
use crate::relay::{Policy, Relay};
use crate::store::Store;
use crate::wire::Invite;
use anyhow::{bail, ensure, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::net::{IpAddr, Ipv4Addr};
use std::path::Path;
use tokio::net::TcpListener;
use tokio::sync::{broadcast, mpsc};
use tokio::task::JoinHandle;

#[derive(Clone, Serialize, Deserialize)]
pub struct Host {
    pub port: u16,
    pub loopback: bool,
}
#[derive(Clone, Serialize, Deserialize)]
pub struct Settings {
    pub invite: Invite,
    pub host: Option<Host>,
    pub paused: bool,
    pub background: bool,
    #[serde(default)]
    pub create_token: Option<String>,
}
pub struct Sharing {
    pub config: Option<Settings>,
    pub signal: broadcast::Sender<Signal>,
    pub generation: u64,
    pub links: Vec<Value>,
    tasks: Vec<JoinHandle<()>>,
    sender: mpsc::Sender<Event>,
}
impl Drop for Sharing {
    fn drop(&mut self) {
        for task in &self.tasks {
            task.abort();
        }
    }
}
impl Sharing {
    pub fn new(sender: mpsc::Sender<Event>) -> Self {
        Self {
            config: None,
            generation: 0,
            links: vec![],
            signal: broadcast::channel(128).0,
            tasks: vec![],
            sender,
        }
    }
    async fn halt(&mut self) {
        self.generation += 1;
        self.links.clear();
        // Wait for the embedded listener to close before a rapid resume.
        for task in &self.tasks {
            task.abort();
        }
        for task in self.tasks.drain(..) {
            let _ = task.await;
        }
    }
    pub fn summary(&self) -> Value {
        let Some(c) = &self.config else {
            return json!({"mode":"local","links":[],"online":false,"paused":false,"background":false});
        };
        let mode = match (&c.host, c.invite.nearby.is_some()) {
            (Some(_), true) => "hybrid",
            (Some(h), false) => {
                if h.loopback {
                    "device"
                } else {
                    "nearby"
                }
            }
            (None, _) => "shared",
        };
        let online = self.links.iter().any(|l| l["online"] == true);
        let synced = self.links.iter().any(|l| l["synced"] == true);
        json!({"mode":mode,"online":online,"synced":synced,"links":self.links,"paused":c.paused,"background":c.background,
               "server":c.invite.url,"nearby":c.invite.nearby})
    }
    pub async fn restore(&mut self, db: &Store, home: &Path) -> Result<()> {
        self.halt().await;
        self.config = db.get("settings")?;
        self.start(home, None).await
    }
    async fn start(&mut self, home: &Path, prepared: Option<TcpListener>) -> Result<()> {
        let Some(c) = &self.config else { return Ok(()) };
        if c.paused {
            return Ok(());
        }
        let mut urls = vec![c.invite.url.clone()];
        if let Some(extra) = &c.invite.nearby {
            urls.push(extra.clone())
        }
        if let Some(h) = &c.host {
            let listener = if let Some(l) = prepared {
                l
            } else {
                listen(h.loopback, h.port)
                    .await
                    .context("Could not resume local sharing on the original port")?
            };
            let last = urls.len() - 1;
            urls[last] = format!("ws://127.0.0.1:{}/", h.port);
            let relay = Relay::open(
                &home.join("shared.sqlite"),
                Policy {
                    only_room: Some(c.invite.room()),
                    create_token: None,
                },
            )?;
            self.tasks.push(tokio::spawn(async move {
                let _ = relay.run(listener).await;
            }));
        }
        for (slot, endpoint) in urls.into_iter().enumerate() {
            let create_token = if slot == 0 {
                c.create_token.clone()
            } else {
                None
            };
            let link = Link {
                invite: c.invite.clone(),
                endpoint,
                home: home.to_owned(),
                slot,
                create_token,
                input: self.sender.clone(),
                signal: self.signal.clone(),
                generation: self.generation,
            };
            self.links
                .push(json!({"online":false,"synced":false,"note":"Connecting"}));
            self.tasks.push(tokio::spawn(link.run()));
        }
        Ok(())
    }
    pub async fn configure(&mut self, db: &Store, home: &Path, cmd: &Value) -> Result<Value> {
        let op = cmd["op"].as_str().context("Expected sharing operation")?;
        let mut next = self.config.clone();
        let mut prepared = None;
        match op {
            "invite" => {
                return Ok(json!({"code":next.context("This project is private")?.invite.code()}))
            }
            "share" => {
                ensure!(
                    next.is_none(),
                    "Already shared. Disconnect before starting another room."
                );
                let mode = cmd["mode"].as_str().unwrap_or("device");
                ensure!(
                    matches!(mode, "device" | "nearby" | "relay" | "hybrid"),
                    "Unknown mode"
                );
                let (host, direct) = if mode != "relay" {
                    let local = mode == "device" || cmd["address"] == "127.0.0.1";
                    let port = cmd["port"].as_u64().unwrap_or(0).try_into()?;
                    let listener = listen(local, port).await?;
                    let port = listener.local_addr()?.port();
                    let address = if local {
                        "127.0.0.1".to_string()
                    } else {
                        cmd["address"]
                            .as_str()
                            .filter(|v| !v.is_empty())
                            .map(String::from)
                            .or_else(nearby_address)
                            .context(
                                "No active LAN address. Use This Mac or supply a network address.",
                            )?
                    };
                    ensure!(
                        address
                            .bytes()
                            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'-'),
                        "Invalid local hostname"
                    );
                    prepared = Some(listener);
                    (
                        Some(Host {
                            port,
                            loopback: local,
                        }),
                        Some(format!("ws://{address}:{port}/")),
                    )
                } else {
                    (None, None)
                };
                let mut invite = if mode == "device" || mode == "nearby" {
                    Invite::fresh(direct.as_deref().unwrap())?
                } else {
                    Invite::fresh(cmd["url"].as_str().context("Supply a relay address")?)?
                };
                if mode == "hybrid" {
                    invite.nearby = direct;
                }
                let create_token = cmd["createToken"]
                    .as_str()
                    .filter(|s| !s.is_empty())
                    .map(|s| crate::wire::creation_proof(s, &invite.room()));
                if create_token.is_some() {
                    let url = url::Url::parse(&invite.url)?;
                    ensure!(
                        url.scheme() == "wss"
                            || matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]")),
                        "A remote relay with a creation token needs wss://"
                    );
                }
                next = Some(Settings {
                    invite,
                    host,
                    paused: false,
                    background: cmd["background"].as_bool().unwrap_or(false),
                    create_token,
                });
            }
            "join" => {
                ensure!(
                    next.is_none() && db.latest()? == 0,
                    "Join in a new empty folder"
                );
                let invite = Invite::parse(cmd["code"].as_str().context("Expected an invite")?)?;
                next = Some(Settings {
                    invite,
                    host: None,
                    paused: false,
                    background: cmd["background"].as_bool().unwrap_or(false),
                    create_token: None,
                });
            }
            "disconnect" => next = None,
            "pause" | "resume" => {
                next.as_mut().context("No project connected")?.paused = op == "pause"
            }
            "background" => {
                let c = next
                    .as_mut()
                    .context("Share a project to use background syncing")?;
                c.background = cmd["enabled"].as_bool().context("Missing enabled flag")?;
                db.set("settings", c)?;
                self.config = next;
                return Ok(json!({}));
            }
            _ => bail!("Unknown sharing operation"),
        }
        let prior = self.config.take();
        self.halt().await;
        self.config = next;
        if let Err(e) = self.start(home, prepared).await {
            self.halt().await;
            self.config = prior;
            let _ = self.start(home, None).await;
            return Err(e);
        }
        match &self.config {
            Some(c) => db.set("settings", c)?,
            None => db.delete("settings")?,
        }
        Ok(if op == "share" {
            json!({"code":self.config.as_ref().unwrap().invite.code()})
        } else {
            json!({})
        })
    }
}
async fn listen(local: bool, port: u16) -> Result<TcpListener> {
    Ok(TcpListener::bind((
        if local {
            Ipv4Addr::LOCALHOST
        } else {
            Ipv4Addr::UNSPECIFIED
        },
        port,
    ))
    .await?)
}
pub fn nearby_address() -> Option<String> {
    // Query addresses only. No probe or network traffic.
    let mut list = std::ptr::null_mut();
    let mut choices = Vec::new();
    unsafe {
        if libc::getifaddrs(&mut list) != 0 {
            return None;
        }
        let mut ptr = list;
        while !ptr.is_null() {
            let interface = &*ptr;
            let addr = interface.ifa_addr;
            if !addr.is_null()
                && (*addr).sa_family as i32 == libc::AF_INET
                && (interface.ifa_flags as i32 & libc::IFF_UP) != 0
            {
                let address = &*(addr.cast::<libc::sockaddr_in>());
                let ip = Ipv4Addr::from(address.sin_addr.s_addr.to_ne_bytes());
                let name = std::ffi::CStr::from_ptr(interface.ifa_name).to_string_lossy();
                if ip.is_private()
                    && (name.starts_with("en") || name.starts_with("wl") || name.starts_with("eth"))
                {
                    choices.push(IpAddr::V4(ip).to_string())
                }
            }
            ptr = interface.ifa_next;
        }
        libc::freeifaddrs(list);
    }
    choices.into_iter().next()
}
