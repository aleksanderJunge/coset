//! Central service. The directory owns account and membership state.
//! Only authenticated members can send or receive project records.
//! The relay handles encrypted documents and keeps cursor traffic ephemeral.
use crate::directory;
use crate::store::PRESENCE;
use crate::wire::{websocket_config, Control, Hello, Receipt};
use anyhow::{anyhow, bail, ensure, Context, Result};
use coset_core::{encode, records::validate_packet};
use futures_util::{SinkExt, StreamExt};
use rusqlite::{params, Connection, OptionalExtension};
use serde_json::{json, Value};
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

#[derive(Clone)]
enum Notice {
    Dirty,
    Live {
        origin: String,
        room: String,
        bytes: Bytes,
    },
}
type Frame = (i64, Vec<u8>, Option<Receipt>);

#[derive(Clone)]
pub struct Relay {
    db: Arc<Mutex<Connection>>,
    events: broadcast::Sender<Notice>,
}
impl Relay {
    pub fn open(path: &Path) -> Result<Self> {
        let c = Connection::open(path)?;
        c.busy_timeout(Duration::from_secs(8))?;
        c.execute_batch("PRAGMA journal_mode=WAL;
            PRAGMA synchronous=FULL;
            CREATE TABLE IF NOT EXISTS rooms(room TEXT PRIMARY KEY,epoch TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS frames(seq INTEGER PRIMARY KEY,room TEXT NOT NULL,tag BLOB NOT NULL,data BLOB NOT NULL,UNIQUE(room,tag));
            CREATE INDEX IF NOT EXISTS byroom ON frames(room,seq);")?;
        directory::initialize(&c)?;
        Ok(Self {
            db: Arc::new(Mutex::new(c)),
            events: broadcast::channel(256).0,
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
    fn check(&self, h: &Hello) -> Result<()> {
        ensure!(
            h.version == 2 && h.after >= 0,
            "Open this project from the latest Coset project list."
        );
        ensure!(
            directory::permitted(&self.db.lock().unwrap(), &h.room, &h.member)?,
            "This account no longer has access to the project."
        );
        Ok(())
    }
    fn join(&self, h: &Hello) -> Result<(String, i64)> {
        self.check(h)?;
        let db = self.db.lock().unwrap();
        let epoch = db.query_row("SELECT epoch FROM rooms WHERE room=?", [&h.room], |r| {
            r.get(0)
        })?;
        let latest = db.query_row(
            "SELECT coalesce(max(seq),0) FROM frames WHERE room=?",
            [&h.room],
            |r| r.get(0),
        )?;
        Ok((epoch, latest))
    }
    fn store(&self, h: &Hello, packet: &[u8]) -> Result<()> {
        let room = h.room.as_str();
        let mut db = self.db.lock().unwrap();
        let tx = db.transaction()?;
        ensure!(
            directory::permitted(&tx, room, &h.member)?,
            "Project access has ended."
        );
        let changed = tx.execute(
            "INSERT OR IGNORE INTO frames(room,tag,data) VALUES(?,?,?)",
            params![room, &packet[1..33], packet],
        )?;
        if changed > 0 {
            directory::record_receipt(&tx, &h.member.username)?;
            tx.execute(
                "UPDATE projects SET updated=unixepoch() WHERE room=?",
                [room],
            )?;
        }
        tx.commit()?;
        if changed > 0 {
            let _ = self.events.send(Notice::Dirty);
        }
        Ok(())
    }
    fn next(&self, h: &Hello, after: i64) -> Result<Option<Frame>> {
        let db = self.db.lock().unwrap();
        ensure!(
            directory::permitted(&db, &h.room, &h.member)?,
            "Project access has ended."
        );
        Ok(db
            .query_row(
                "SELECT f.seq,f.data,i.received,i.uploader FROM frames f LEFT JOIN frame_info i ON i.seq=f.seq
                 WHERE f.room=? AND f.seq>? ORDER BY f.seq LIMIT 1",
                params![h.room, after],
                |r| {
                    let receipt = match r.get::<_,Option<i64>>(2)? {
                        Some(received) => Some(Receipt { received, uploaded_by:r.get(3)? }),
                        None => None,
                    };
                    Ok((r.get(0)?,r.get(1)?,receipt))
                },
            )
            .optional()?)
    }
    fn directory(&self, request: &Value) -> Value {
        let result = directory::handle(&mut self.db.lock().unwrap(), request);
        match result {
            Ok(data) => {
                if request["op"] == "remove" {
                    let _ = self.events.send(Notice::Dirty);
                }
                json!({"ok":true,"result":data})
            }
            Err(error) => {
                let reason = if error.is::<rusqlite::Error>() {
                    "The server could not save this request. Try again.".to_string()
                } else {
                    error.to_string()
                };
                json!({"ok":false,"error":reason})
            }
        }
    }
    pub async fn run(self, listener: TcpListener) -> Result<()> {
        // Bound total sessions, including short-lived directory requests.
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
            accept_async_with_config(
                socket,
                Some(
                    websocket_config()
                        .max_frame_size(Some(65536))
                        .max_message_size(Some(65536)),
                ),
            ),
        )
        .await??;
        let msg = timeout(Duration::from_secs(10), ws.next())
            .await?
            .context("No handshake")??;
        ensure!(
            msg.is_text() && msg.len() <= 65536,
            "Expected a small request"
        );
        let request: Value = serde_json::from_str(msg.to_text()?)?;
        if request["type"] == "directory" {
            let response = self.directory(&request);
            timeout(
                Duration::from_secs(10),
                ws.send(Message::Text(response.to_string().into())),
            )
            .await??;
            let _ = ws.close(None).await;
            return Ok(());
        }
        let Ok(h) = serde_json::from_value::<Hello>(request) else {
            ws.send(control(Control::Error {
                message:
                    "Open the project from Coset’s project list. A registered account is required."
                        .into(),
            })?)
            .await?;
            return Ok(());
        };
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
        // Clients wait for Welcome before sending any project bytes. Increase
        // the frame budget only after the account and room have been checked.
        let mut ws = tokio_tungstenite::WebSocketStream::from_raw_socket(
            ws.into_inner(),
            tokio_tungstenite::tungstenite::protocol::Role::Server,
            Some(websocket_config()),
        )
        .await;
        let mut seq = if epoch == h.epoch && h.after <= through {
            h.after
        } else {
            0
        };
        ws.send(control(Control::Welcome {
            epoch,
            through,
            timeline: h.timeline,
        })?)
        .await?;
        let origin = coset_core::uid();
        let mut pending = true;
        let mut heart = interval(Duration::from_secs(12));
        let mut last = Instant::now();
        loop {
            tokio::select! {
                _=heart.tick()=>{
                    if self.check(&h).is_err(){
                        ws.send(control(Control::Error{message:"Project access has ended.".into()})?).await?;
                        return Ok(());
                    }
                    ensure!(last.elapsed()<Duration::from_secs(50),"Connection expired");
                    ws.send(Message::Ping(Bytes::new())).await?;
                    pending=true;
                }
                event=events.recv()=>{
                    if self.check(&h).is_err(){
                        ws.send(control(Control::Error{message:"Project access has ended.".into()})?).await?;
                        return Ok(());
                    }
                    match event{
                        Ok(Notice::Live{origin:peer,room,bytes})=>{
                            if peer!=origin&&room==h.room{ws.send(Message::Binary(bytes)).await?}
                        }
                        _=>pending=true,
                    }
                }
                _=std::future::ready(()), if pending=>{
                    if let Some((next,data,receipt))=self.next(&h,seq)?{
                        let mut out=Vec::with_capacity(data.len()+41);
                        out.extend_from_slice(&next.to_be_bytes());
                        if h.timeline { Receipt::write(receipt.as_ref(), &mut out); }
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
                            self.check(&h)?;
                            validate_packet(&bytes)?;
                            if bytes[0]==PRESENCE {
                                // Stamp the authenticated identity outside the private cursor payload.
                                let mut out=vec![0;8];
                                out.push(h.member.username.len() as u8);
                                out.extend_from_slice(h.member.username.as_bytes());
                                out.extend_from_slice(&bytes);
                                let _=self.events.send(Notice::Live{origin:origin.clone(),room:h.room.clone(),bytes:out.into()});
                            }else{
                                if let Err(e)=self.store(&h,&bytes){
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
    fn fixture(relay: &Relay) -> Result<Hello> {
        use crate::wire::Member;
        let room = "a".repeat(64);
        let ticket = encode(&[3; 32]);
        let hash = coset_core::digest(format!("folder:{room}:ada:{ticket}").as_bytes());
        let db = relay.db.lock().unwrap();
        db.execute("INSERT INTO accounts VALUES('ada','test','test',0)", [])?;
        db.execute("INSERT INTO rooms VALUES(?,'epoch')", [&room])?;
        db.execute("INSERT INTO projects VALUES(?,'Sample','ada',0,0)", [&room])?;
        db.execute(
            "INSERT INTO members VALUES(?,'ada','opaque',?,0)",
            params![room, hash],
        )?;
        Ok(Hello {
            version: 2,
            timeline: true,
            room,
            epoch: String::new(),
            after: 0,
            member: Member {
                username: "ada".into(),
                ticket,
            },
        })
    }
    #[test]
    fn old_rooms_are_preserved_but_cannot_be_joined_or_claimed() -> Result<()> {
        let temp = tempfile::tempdir()?;
        let path = temp.path().join("relay.sqlite");
        let old = Connection::open(&path)?;
        old.execute_batch("CREATE TABLE rooms(room TEXT PRIMARY KEY,epoch TEXT NOT NULL);
            CREATE TABLE frames(seq INTEGER PRIMARY KEY,room TEXT NOT NULL,tag BLOB NOT NULL,data BLOB NOT NULL,UNIQUE(room,tag));")?;
        let legacy = "b".repeat(64);
        old.execute("INSERT INTO rooms VALUES(?,'original')", [&legacy])?;
        old.execute(
            "INSERT INTO frames(room,tag,data) VALUES(?,x'AA',x'ABCD')",
            [&legacy],
        )?;
        drop(old);
        let relay = Relay::open(&path)?;
        let mut h = fixture(&relay)?;
        assert!(relay.join(&h).is_ok());
        h.version = 1;
        assert!(relay.join(&h).is_err());
        h.version = 2;
        h.room = legacy.clone();
        assert!(relay.join(&h).is_err());
        assert!(relay.next(&h, 0).is_err());
        assert!(relay.store(&h, &[2; 128]).is_err());
        let db = relay.db.lock().unwrap();
        assert_eq!(
            db.query_row(
                "SELECT hex(data) FROM frames WHERE room=?",
                [&legacy],
                |r| r.get::<_, String>(0)
            )?,
            "ABCD"
        );
        assert_eq!(
            db.query_row(
                "SELECT count(*) FROM members WHERE room=?",
                [&legacy],
                |r| r.get::<_, u32>(0)
            )?,
            0
        );
        Ok(())
    }
    #[test]
    fn replay_by_a_different_member_preserves_first_receipt() -> Result<()> {
        let relay = Relay::open(Path::new(":memory:"))?;
        let mut h = fixture(&relay)?;
        let packet = [1; 128];
        relay.store(&h, &packet)?;
        let (seq, _, first) = relay.next(&h, 0)?.unwrap();
        let first = first.unwrap();
        assert_eq!(first.uploaded_by, "ada");
        assert!(first.received > 0);
        h.member.username = "bruno".into();
        let hash =
            coset_core::digest(format!("folder:{}:bruno:{}", h.room, h.member.ticket).as_bytes());
        {
            let db = relay.db.lock().unwrap();
            db.execute(
                "INSERT INTO accounts VALUES('bruno','bruno-hash','bruno-public-key',0)",
                [],
            )?;
            db.execute(
                "INSERT INTO members VALUES(?,'bruno','opaque',?,0)",
                params![h.room, hash],
            )?;
        }
        relay.store(&h, &packet)?;
        let (again, _, receipt) = relay.next(&h, 0)?.unwrap();
        let receipt = receipt.unwrap();
        assert_eq!(again, seq);
        assert_eq!(receipt.received, first.received);
        assert_eq!(receipt.uploaded_by, "ada");
        assert!(relay.next(&h, seq)?.is_none());
        Ok(())
    }
    #[test]
    fn membership_is_checked_on_every_read_and_write() -> Result<()> {
        let relay = Relay::open(Path::new(":memory:"))?;
        let mut h = fixture(&relay)?;
        assert!(relay.join(&h).is_ok());
        relay.store(&h, &[1; 128])?;
        assert!(relay.next(&h, 0)?.is_some());
        h.member.username = "eve".into();
        assert!(relay.join(&h).is_err());
        h.member.username = "ada".into();
        relay
            .db
            .lock()
            .unwrap()
            .execute("DELETE FROM members", [])?;
        assert!(relay.join(&h).is_err());
        assert!(relay.next(&h, 0).is_err());
        assert!(relay.store(&h, &[2; 128]).is_err());
        Ok(())
    }
    #[test]
    fn database_limit_preserves_prior_records() -> Result<()> {
        let folder = tempfile::tempdir()?;
        let relay = Relay::open(&folder.path().join("relay.sqlite"))?;
        relay.limit_mib(1)?;
        let member = fixture(&relay)?;
        let first = vec![1_u8; 1024];
        relay.store(&member, &first)?;
        assert!(relay.store(&member, &vec![2_u8; 1_050_000]).is_err());
        assert_eq!(relay.next(&member, 0)?.unwrap().1, first);
        assert!(relay.next(&member, 1)?.is_none());
        Ok(())
    }
}
