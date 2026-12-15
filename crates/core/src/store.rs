use std::{
    collections::BTreeMap,
    fs::{self, File},
    net::SocketAddr,
    path::Path,
};

use anyhow::{Context, Result};
use iroh::SecretKey;
use rusqlite::{Connection, OptionalExtension, params};
use serde::Serialize;

pub struct Store {
    db: Connection,
    _lock: File,
}

#[derive(Clone, Serialize)]
pub struct Peer {
    pub id: String,
    pub name: String,
    pub platform: String,
    pub address: Option<SocketAddr>,
    // Only the selected LAN path is persisted. Discovery can supply alternatives.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub addresses: Vec<SocketAddr>,
}

#[derive(Serialize)]
pub struct Entry {
    time: i64,
    origin: String,
    text: String,
}

pub fn private_dir(path: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder.recursive(true).create(path)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        anyhow::ensure!(
            fs::metadata(path)?.permissions().mode() & 0o077 == 0,
            "profile must be private. Choose a new directory with --data-dir"
        );
    }
    Ok(())
}

impl Store {
    pub fn open(dir: &Path) -> Result<Self> {
        private_dir(dir)?;
        let lock = File::options()
            .create(true)
            .truncate(false)
            .write(true)
            .open(dir.join("instance.lock"))?;
        lock.try_lock().context("this profile is already running")?;
        let db = Connection::open(dir.join("cliport.sqlite3"))?;
        db.execute_batch("
            PRAGMA secure_delete = ON;
            CREATE TABLE IF NOT EXISTS identity (
                id INTEGER PRIMARY KEY CHECK(id=1), secret BLOB NOT NULL, clock INTEGER NOT NULL
            );
            CREATE TABLE IF NOT EXISTS preferences (
                id INTEGER PRIMARY KEY CHECK(id=1), paused INTEGER NOT NULL DEFAULT 0
            );
            INSERT OR IGNORE INTO preferences(id) VALUES (1);
            CREATE TABLE IF NOT EXISTS peers (
                id TEXT PRIMARY KEY, name TEXT NOT NULL, platform TEXT NOT NULL, address TEXT
            );
            CREATE TABLE IF NOT EXISTS history (
                id INTEGER PRIMARY KEY, time INTEGER NOT NULL, origin TEXT NOT NULL, text TEXT NOT NULL
            );
        ")?;
        Ok(Self { db, _lock: lock })
    }

    pub fn identity(&self) -> Result<(SecretKey, u64)> {
        let row = self
            .db
            .query_row("SELECT secret, clock FROM identity WHERE id=1", [], |row| {
                Ok((row.get::<_, [u8; 32]>(0)?, row.get::<_, i64>(1)?))
            })
            .optional()?;
        if let Some((key, clock)) = row {
            return Ok((SecretKey::from_bytes(&key), u64::try_from(clock)?));
        }
        let key = SecretKey::generate();
        self.db
            .execute("INSERT INTO identity VALUES (1, ?, 0)", [key.to_bytes()])?;
        Ok((key, 0))
    }

    pub fn paused(&self) -> Result<bool> {
        Ok(self
            .db
            .query_row("SELECT paused FROM preferences WHERE id=1", [], |row| {
                row.get(0)
            })?)
    }

    pub fn set_paused(&self, paused: bool) -> Result<()> {
        self.db
            .execute("UPDATE preferences SET paused=? WHERE id=1", [paused])?;
        Ok(())
    }

    pub fn peers(&self) -> Result<BTreeMap<String, Peer>> {
        let mut stmt = self
            .db
            .prepare("SELECT id,name,platform,address FROM peers")?;
        let rows = stmt.query_map([], |r| {
            let id: String = r.get(0)?;
            Ok((
                id.clone(),
                Peer {
                    id,
                    name: r.get(1)?,
                    platform: r.get(2)?,
                    address: r.get::<_, Option<String>>(3)?.and_then(|s| s.parse().ok()),
                    addresses: Vec::new(),
                },
            ))
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn trust(&self, peer: &Peer) -> Result<()> {
        self.db.execute(
            "INSERT OR REPLACE INTO peers VALUES (?,?,?,?)",
            params![
                peer.id,
                peer.name,
                peer.platform,
                peer.address.map(|a| a.to_string())
            ],
        )?;
        Ok(())
    }

    pub fn forget(&self, id: &str) -> Result<()> {
        self.db.execute("DELETE FROM peers WHERE id=?", [id])?;
        Ok(())
    }

    pub fn record(
        &mut self,
        clock: u64,
        time: u64,
        origin: &str,
        text: Option<&str>,
    ) -> Result<()> {
        let tx = self.db.transaction()?;
        tx.execute(
            "UPDATE identity SET clock=? WHERE id=1",
            [i64::try_from(clock)?],
        )?;
        if let Some(text) = text {
            tx.execute(
                "INSERT INTO history(time,origin,text) VALUES (?,?,?)",
                params![i64::try_from(time)?, origin, text],
            )?;
            tx.execute("DELETE FROM history WHERE id NOT IN (SELECT id FROM history ORDER BY id DESC LIMIT 50)", [])?;
        }
        tx.commit()?;
        Ok(())
    }

    pub fn history(&self) -> Result<Vec<Entry>> {
        let mut stmt = self
            .db
            .prepare("SELECT time, origin, text FROM history ORDER BY id DESC LIMIT 50")?;
        let rows = stmt.query_map([], |r| {
            Ok(Entry {
                time: r.get(0)?,
                origin: r.get(1)?,
                text: r.get(2)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub fn clear(&self) -> Result<()> {
        self.db.execute("DELETE FROM history", [])?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn persists_identity_and_only_opted_in_text() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let dir = tmp.path().join("profile");
        let mut s = Store::open(&dir)?;
        let id = s.identity()?.0.public();
        assert!(Store::open(&dir).is_err());
        s.record(1, 0, "a", None)?;
        assert!(s.history()?.is_empty());
        for n in 2..60 {
            s.record(n, n, "a", Some("test"))?;
        }
        drop(s);
        let s = Store::open(&dir)?;
        assert_eq!(s.identity()?.0.public(), id);
        assert_eq!(s.identity()?.1, 59);
        assert_eq!(s.history()?.len(), 50);
        s.clear()?;
        assert!(s.history()?.is_empty());
        Ok(())
    }
}
