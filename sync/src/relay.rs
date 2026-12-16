//! Small opaque WebSocket store. It has no project keys or Automerge logic.
//! Offline clients resume by server sequence. A fresh epoch invalidates cursors
//! after a database reset. Presence never reaches SQLite.
use crate::store::PRESENCE;
use crate::wire::{validate_packet, websocket_config, Control, Hello};
use anyhow::{anyhow, bail, ensure, Context, Result};
use coset_core::{encode, uid};
use futures_util::{SinkExt, StreamExt};
use rusqlite::{params, Connection, OptionalExtension};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::broadcast;
use tokio::time::{interval, timeout, Instant};
use tokio_tungstenite::{
    accept_async_with_config,
    tungstenite::{Bytes, Message},
};

#[derive(Clone, Default)]
pub struct Policy {
    /// Direct host restricts access to one random, pre-authorized channel.
    pub only_room: Option<String>,
    /// Optional credential for creating a room on a self-hosted relay.
    pub create_token: Option<String>,
}
#[derive(Clone)]
enum Notice {
    Dirty,
    Live {
        origin: String,
        room: String,
        bytes: Bytes,
    },
}
#[derive(Clone)]
pub struct Relay {
    db: Arc<Mutex<Connection>>,
    events: broadcast::Sender<Notice>,
    policy: Policy,
}
impl Relay {
    pub fn open(path: &Path, policy: Policy) -> Result<Self> {
        let c = Connection::open(path)?;
        c.busy_timeout(Duration::from_secs(8))?;
        c.execute_batch("PRAGMA journal_mode=WAL;
            PRAGMA synchronous=FULL;
            CREATE TABLE IF NOT EXISTS rooms(room TEXT PRIMARY KEY,epoch TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS frames(seq INTEGER PRIMARY KEY,room TEXT NOT NULL,tag BLOB NOT NULL,data BLOB NOT NULL,UNIQUE(room,tag));
            CREATE INDEX IF NOT EXISTS byroom ON frames(room,seq);")?;
        Ok(Self {
            db: Arc::new(Mutex::new(c)),
            events: broadcast::channel(256).0,
            policy,
        })
    }
    /// Bound persistent data and keep the WAL small between checkpoints.
    /// SQLite returns SQLITE_FULL instead of acknowledging a dropped edit.
    pub fn limit_mib(&self, size: u32) -> Result<()> {
        ensure!(size >= 1, "Storage budget must be positive");
        let db = self.db.lock().unwrap();
        let page_size: i64 = db.query_row("PRAGMA page_size", [], |row| row.get(0))?;
        let limit = (size as i64 * 1024 * 1024) / page_size;
        let actual: i64 = db.query_row(&format!("PRAGMA max_page_count={limit}"), [], |row| {
            row.get(0)
        })?;
        ensure!(
            actual == limit,
            "Current relay database is larger than its budget"
        );
        db.execute_batch("PRAGMA wal_autocheckpoint=512; PRAGMA journal_size_limit=8388608;")?;
        Ok(())
    }
    fn join(&self, h: &Hello) -> Result<(String, i64)> {
        ensure!(h.version == 1 && h.after >= 0, "Unsupported protocol");
        ensure!(
            h.room.len() == 64 && h.room.bytes().all(|b| b.is_ascii_hexdigit()),
            "Invalid room"
        );
        ensure!(
            self.policy.only_room.as_ref().is_none_or(|s| s == &h.room),
            "Room unavailable"
        );
        let db = self.db.lock().unwrap();
        let epoch: Option<String> = db
            .query_row("SELECT epoch FROM rooms WHERE room=?", [&h.room], |r| {
                r.get(0)
            })
            .optional()?;
        let epoch = if let Some(e) = epoch {
            e
        } else {
            if let Some(secret) = &self.policy.create_token {
                let t = crate::wire::creation_proof(secret, &h.room);
                ensure!(
                    h.create
                        .as_ref()
                        .is_some_and(|s| blake3::hash(s.as_bytes()) == blake3::hash(t.as_bytes())),
                    "A valid server creation token is required"
                );
            }
            let e = uid();
            db.execute(
                "INSERT INTO rooms(room,epoch) VALUES(?,?)",
                params![h.room, e],
            )?;
            e
        };
        let latest = db.query_row(
            "SELECT coalesce(max(seq),0) FROM frames WHERE room=?",
            [&h.room],
            |r| r.get(0),
        )?;
        Ok((epoch, latest))
    }
    fn store(&self, room: &str, packet: &[u8]) -> Result<()> {
        let changed = self.db.lock().unwrap().execute(
            "INSERT OR IGNORE INTO frames(room,tag,data) VALUES(?,?,?)",
            params![room, &packet[1..33], packet],
        )?;
        if changed > 0 {
            let _ = self.events.send(Notice::Dirty);
        }
        Ok(())
    }
    fn next(&self, room: &str, after: i64) -> Result<Option<(i64, Vec<u8>)>> {
        Ok(self
            .db
            .lock()
            .unwrap()
            .query_row(
                "SELECT seq,data FROM frames WHERE room=? AND seq>? ORDER BY seq LIMIT 1",
                params![room, after],
                |r| Ok((r.get(0)?, r.get(1)?)),
            )
            .optional()?)
    }
    pub async fn run(self, listener: TcpListener) -> Result<()> {
        // Dropping this task must revoke every open direct connection too.
        let mut clients = tokio::task::JoinSet::new();
        loop {
            tokio::select! {
                accept=listener.accept()=>{
                    let (socket,_)=accept?;
                    if clients.len()>=64{continue}
                    let relay=self.clone();
                    clients.spawn(async move{let _=relay.serve(socket).await;});
                }
                _=clients.join_next(), if !clients.is_empty()=>{}
            }
        }
    }
    async fn serve(&self, socket: TcpStream) -> Result<()> {
        socket.set_nodelay(true)?;
        let mut ws = timeout(
            Duration::from_secs(10),
            accept_async_with_config(socket, Some(websocket_config())),
        )
        .await??;
        let msg = timeout(Duration::from_secs(10), ws.next())
            .await?
            .context("No handshake")??;
        ensure!(msg.is_text() && msg.len() <= 4096, "Expected small hello");
        let h: Hello = serde_json::from_str(msg.to_text()?)?;
        let mut events = self.events.subscribe();
        let (epoch, through) = match self.join(&h) {
            Ok(ok) => ok,
            Err(e) => {
                ws.send(control(Control::Error {
                    message: e.to_string(),
                })?)
                .await?;
                return Err(e);
            }
        };
        let mut seq = if epoch == h.epoch && h.after <= through {
            h.after
        } else {
            0
        };
        ws.send(control(Control::Welcome { epoch, through })?)
            .await?;
        let origin = uid();
        let mut pending = true;
        let mut heart = interval(Duration::from_secs(12));
        let mut last = Instant::now();
        loop {
            tokio::select! {
                _=heart.tick()=>{
                    ensure!(last.elapsed()<Duration::from_secs(50),"Connection expired");
                    ws.send(Message::Ping(Bytes::new())).await?;
                    pending=true;
                }
                event=events.recv()=>{
                    match event{
                        Ok(Notice::Live{origin:peer,room,bytes})=>{
                            if peer!=origin&&room==h.room{ws.send(Message::Binary(bytes)).await?}
                        }
                        _=>pending=true,
                    }
                }
                _=std::future::ready(()), if pending=>{
                    if let Some((next,data))=self.next(&h.room,seq)?{
                        let mut out=Vec::with_capacity(data.len()+8);
                        out.extend_from_slice(&next.to_be_bytes());
                        out.extend_from_slice(&data);
                        timeout(Duration::from_secs(35),ws.send(Message::Binary(out.into()))).await??;
                        seq=next;
                    }else{pending=false}
                }
                msg=ws.next()=>{
                    last=Instant::now();
                    match msg.transpose()?{
                        None|Some(Message::Close(_))=>return Ok(()),
                        Some(Message::Ping(_))=>ws.flush().await?,
                        Some(Message::Pong(_))=>{},
                        Some(Message::Binary(bytes))=>{
                            validate_packet(&bytes)?;
                            if bytes[0]==PRESENCE {
                                let mut out=vec![0;8];out.extend_from_slice(&bytes);
                                let _=self.events.send(Notice::Live{origin:origin.clone(),room:h.room.clone(),bytes:out.into()});
                            }else{
                                if let Err(e)=self.store(&h.room,&bytes){
                                    ws.send(control(Control::Error{message:"Relay storage unavailable. Your changes remain saved locally.".into()})?).await?;
                                    return Err(e);
                                }
                                ws.send(control(Control::Ack{tag:encode(&bytes[1..33])})?).await?;
                            }
                        }
                        _=>bail!("Expected encrypted record"),
                    }
                }
            }
        }
    }
}
pub fn control(value: Control) -> Result<Message> {
    Ok(Message::Text(
        serde_json::to_string(&value)
            .map_err(|e| anyhow!(e))?
            .into(),
    ))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn credential_is_scoped_to_one_room() -> Result<()> {
        let token = uid();
        let relay = Relay::open(
            Path::new(":memory:"),
            Policy {
                only_room: None,
                create_token: Some(token.clone()),
            },
        )?;
        let mut h = Hello {
            version: 1,
            room: "a".repeat(64),
            epoch: "".to_owned(),
            after: 0,
            create: None,
        };
        assert!(relay.join(&h).is_err());
        h.create = Some(crate::wire::creation_proof(&token, &h.room));
        let epoch = relay.join(&h)?.0;
        h.room = "b".repeat(64);
        assert!(relay.join(&h).is_err());
        h.room = "a".repeat(64);
        h.create = None;
        assert_eq!(relay.join(&h)?.0, epoch);
        Ok(())
    }
    #[test]
    fn database_limit_preserves_prior_records() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let relay = Relay::open(&folder.path().join("relay.sqlite"), Policy::default())?;
        relay.limit_mib(1)?;
        let first = vec![1_u8; 1024];
        relay.store("demo", &first)?;
        assert!(relay.store("demo", &vec![2_u8; 1_050_000]).is_err());
        assert_eq!(relay.next("demo", 0)?.unwrap().1, first);
        assert!(relay.next("demo", 1)?.is_none());
        Ok(())
    }
}
