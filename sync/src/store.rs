//! Persistent, append-only operations. Disk projection has its own checkpoint.
//! A crashed writer can replay all committed changes even if the editor or
//! relay had not yet seen the acknowledgement.
use anyhow::{ensure, Context, Result};
use coset_core::{digest, Replica};
use rusqlite::{params, Connection, OptionalExtension};
use serde::{de::DeserializeOwned, Serialize};
use std::path::Path;
use std::time::Duration;

pub const CHANGE: u8 = 1;
pub const ASSET: u8 = 2;
pub const PRESENCE: u8 = 3;
pub const MAX_ASSET: usize = 24 * 1024 * 1024;
pub const MAX_CHANGE: usize = 32 * 1024 * 1024;

#[derive(Debug)]
pub struct Record {
    pub seq: i64,
    pub kind: u8,
    pub bytes: Vec<u8>,
}
pub struct Store(pub Connection);

impl Store {
    pub fn open(home: &Path) -> Result<Self> {
        let c = Connection::open(home.join("replica.sqlite"))?;
        c.busy_timeout(Duration::from_secs(8))?;
        c.execute_batch("PRAGMA journal_mode=WAL;
            PRAGMA synchronous=FULL;
            PRAGMA foreign_keys=ON;
            CREATE TABLE IF NOT EXISTS events (
                seq INTEGER PRIMARY KEY,
                kind INTEGER NOT NULL,
                hash TEXT NOT NULL,
                data BLOB NOT NULL,
                source TEXT,
                UNIQUE(kind,hash)
            );
            CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS snapshot (id INTEGER PRIMARY KEY CHECK(id=1),seq INTEGER NOT NULL,data BLOB NOT NULL);")?;
        Ok(Self(c))
    }
    pub fn get<T: DeserializeOwned>(&self, key: &str) -> Result<Option<T>> {
        let opt: Option<String> = self
            .0
            .query_row("SELECT value FROM meta WHERE key=?", [key], |r| r.get(0))
            .optional()?;
        Ok(opt.map(|s| serde_json::from_str(&s)).transpose()?)
    }
    pub fn set<T: Serialize + ?Sized>(&self, key: &str, value: &T) -> Result<()> {
        self.0.execute(
            "INSERT OR REPLACE INTO meta(key,value) VALUES (?,?)",
            params![key, serde_json::to_string(value)?],
        )?;
        Ok(())
    }
    pub fn delete(&self, key: &str) -> Result<()> {
        self.0.execute("DELETE FROM meta WHERE key=?", [key])?;
        Ok(())
    }
    pub fn latest(&self) -> Result<i64> {
        Ok(self
            .0
            .query_row("SELECT coalesce(max(seq),0) FROM events", [], |r| r.get(0))?)
    }
    pub fn contains(&self, kind: u8, hash: &str) -> Result<bool> {
        Ok(self.0.query_row(
            "SELECT EXISTS(SELECT 1 FROM events WHERE kind=? AND hash=?)",
            params![kind, hash],
            |r| r.get(0),
        )?)
    }
    pub fn next(&self, seq: i64, source: &str) -> Result<Option<Record>> {
        Ok(self.0.query_row("SELECT seq,kind,data FROM events WHERE seq>? AND (source IS NULL OR source<>?) ORDER BY seq LIMIT 1", params![seq,source],
            |r|Ok(Record{seq:r.get(0)?,kind:r.get(1)?,bytes:r.get(2)?})).optional()?)
    }
    pub fn asset(&self, hash: &str) -> Result<Option<Vec<u8>>> {
        Ok(self
            .0
            .query_row(
                "SELECT data FROM events WHERE kind=2 AND hash=?",
                [hash],
                |r| r.get(0),
            )
            .optional()?)
    }
    pub fn append(&self, kind: u8, bytes: &[u8], source: Option<&str>) -> Result<bool> {
        ensure!(matches!(kind, CHANGE | ASSET), "Invalid persistent record");
        ensure!(
            bytes.len() <= if kind == ASSET { MAX_ASSET } else { MAX_CHANGE },
            "Record too large"
        );
        Ok(self.0.execute(
            "INSERT OR IGNORE INTO events(kind,hash,data,source) VALUES(?,?,?,?)",
            params![kind, digest(bytes), bytes, source],
        )? != 0)
    }
    pub fn load(&self) -> Result<Replica> {
        let checkpoint: Option<(i64, Vec<u8>)> = self
            .0
            .query_row("SELECT seq,data FROM snapshot WHERE id=1", [], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .optional()?;
        let (seq, mut doc) = match checkpoint {
            Some((seq, data)) => (
                seq,
                Replica::load(&data).context("Corrupt local checkpoint")?,
            ),
            None => (0, Replica::new()),
        };
        let mut stmt = self
            .0
            .prepare("SELECT data FROM events WHERE seq>? AND kind=1 ORDER BY seq")?;
        let iter = stmt.query_map([seq], |r| r.get::<_, Vec<u8>>(0))?;
        for bytes in iter {
            doc.receive(&bytes?)
                .context("Cannot replay local changes")?;
        }
        Ok(doc)
    }
    pub fn checkpoint(&self, doc: &mut Replica) -> Result<()> {
        if doc.missing_dependencies() {
            return Ok(());
        }
        let seq = self.latest()?;
        self.0.execute(
            "INSERT OR REPLACE INTO snapshot(id,seq,data) VALUES(1,?,?)",
            params![seq, doc.snapshot()],
        )?;
        Ok(())
    }
}
