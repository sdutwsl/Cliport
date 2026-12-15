use super::{
    Change, Content, Engine, now,
    session::{read, write},
};
use anyhow::{Context, Result, ensure};
use cliport_protocol::{ClockHint, FileOffer, MAX_FILE, MAX_FRAME, Receipt, Update, update::Body};
use iroh::endpoint::{Connection, RecvStream, SendStream};
use std::{path::Path, sync::Arc, time::Duration};
use tokio::{
    fs::File,
    io::{AsyncReadExt, AsyncSeekExt, AsyncWriteExt},
    sync::watch,
    task::JoinSet,
    time::timeout,
};

const TRANSFER: Duration = Duration::from_secs(300);
const HEADER: Duration = Duration::from_secs(15);
const CHUNK: usize = 64 * 1024;

struct Publication {
    sessions: Vec<Connection>,
    winner: (u64, String),
    epoch: watch::Receiver<()>,
}

// Keep the original open handle. A later rename must not redirect an approved
// transfer to another file. Recheck each chunk before putting it on the wire.
struct Source {
    file: tokio::sync::Mutex<File>,
    chunks: Vec<blake3::Hash>,
}

impl Source {
    async fn read(&self, index: usize, bytes: &mut [u8]) -> Result<()> {
        let mut file = self.file.lock().await;
        file.seek(std::io::SeekFrom::Start((index * CHUNK) as u64))
            .await?;
        file.read_exact(bytes).await?;
        drop(file);
        ensure!(
            self.chunks.get(index) == Some(&blake3::hash(bytes)),
            "file changed during transfer"
        );
        Ok(())
    }
}

async fn offer(path: &Path) -> Result<(FileOffer, Arc<Source>)> {
    let meta = tokio::fs::symlink_metadata(path).await?;
    ensure!(
        meta.is_file() && meta.len() <= MAX_FILE,
        "expected a regular file up to 512 MiB"
    );
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .context("non UTF-8 filename")?;
    let mut file = File::open(path).await?;
    let opened = file.metadata().await?;
    ensure!(
        opened.is_file() && opened.len() == meta.len(),
        "file changed"
    );
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        ensure!(
            opened.ino() == meta.ino() && opened.dev() == meta.dev(),
            "file replaced"
        );
    }
    let mut hash = blake3::Hasher::new();
    let mut buf = vec![0; CHUNK];
    let size = opened.len();
    let mut chunks = Vec::with_capacity(size.div_ceil(CHUNK as u64) as usize);
    let mut left = size;
    while left > 0 {
        let n = left.min(CHUNK as u64) as usize;
        file.read_exact(&mut buf[..n]).await?;
        hash.update(&buf[..n]);
        chunks.push(blake3::hash(&buf[..n]));
        left -= n as u64;
    }
    ensure!(file.metadata().await?.len() == size, "file changed");
    let offer = FileOffer {
        name: name.into(),
        size,
        hash: hash.finalize().as_bytes().to_vec(),
    };
    offer.validate()?;
    Ok((
        offer,
        Arc::new(Source {
            file: tokio::sync::Mutex::new(file),
            chunks,
        }),
    ))
}

async fn send(conn: Connection, update: Arc<Update>, source: Option<Arc<Source>>) -> Result<bool> {
    let (mut tx, mut rx) = conn.open_bi().await?;
    write(&mut tx, &*update).await?;
    if let (Some(Body::File(info)), Some(source)) = (&update.body, source) {
        let mut buf = vec![0; CHUNK];
        for i in 0..source.chunks.len() {
            let n = (info.size - (i * CHUNK) as u64).min(CHUNK as u64) as usize;
            source.read(i, &mut buf[..n]).await?;
            tx.write_all(&buf[..n]).await?;
        }
    }
    tx.finish()?;
    Ok(read::<Receipt>(&mut rx, 16).await?.applied)
}

async fn stage(rx: &mut RecvStream, dir: &Path, info: &FileOffer) -> Result<tempfile::TempPath> {
    info.validate()?;
    super::store::private_dir(dir)?;
    let (file, path) = tempfile::NamedTempFile::new_in(dir)?.into_parts();
    let mut file = File::from_std(file);
    let mut hash = blake3::Hasher::new();
    let mut buf = vec![0; CHUNK];
    let mut size = 0;
    while let Some(n) = rx.read(&mut buf).await? {
        size += n as u64;
        ensure!(size <= info.size, "file too large");
        hash.update(&buf[..n]);
        file.write_all(&buf[..n]).await?;
    }
    file.flush().await?;
    ensure!(
        size == info.size && hash.finalize().as_bytes().as_slice() == info.hash,
        "file verification failed"
    );
    Ok(path)
}

pub(super) fn inbox(dir: &Path) -> Result<serde_json::Value> {
    use serde_json::json;
    if !dir.try_exists()? {
        return Ok(json!([]));
    }
    let mut files = Vec::new();
    for item in std::fs::read_dir(dir)? {
        let item = item?;
        if !item.file_type()?.is_file() {
            continue;
        }
        let name = item.file_name();
        let Some(name) = name.to_str() else {
            continue;
        };
        let mut parts = name.splitn(3, '-');
        let (Some(prefix), Some(clock), Some(display)) = (parts.next(), parts.next(), parts.next())
        else {
            continue;
        };
        if prefix.len() != 12
            || !prefix.bytes().all(|b| b.is_ascii_hexdigit())
            || clock.parse::<u64>().is_err()
        {
            continue;
        }
        let meta = item.metadata()?;
        files.push((
            meta.modified().ok(),
            json!({"name":display,"path":item.path(),"size":meta.len(),"sender":prefix}),
        ));
    }
    files.sort_by_key(|entry| std::cmp::Reverse(entry.0));
    Ok(serde_json::Value::Array(
        files.into_iter().take(100).map(|entry| entry.1).collect(),
    ))
}

impl Engine {
    /// Send directly to each connected, trusted peer. Received events are never forwarded.
    pub fn publish(
        &self,
        content: Content,
        apply: bool,
    ) -> impl Future<Output = Result<usize>> + Send + 'static + use<> {
        self.publish_with(apply, std::future::ready(Ok(content)))
    }

    // Capture the audience before a file is opened or a desktop task is queued.
    // A peer joining later must never get a copy, even if it has the same key
    // as a disconnected session. A newer edit also cancels a slow preparation.
    pub(super) fn publish_with<F>(
        &self,
        apply: bool,
        load: F,
    ) -> impl Future<Output = Result<usize>> + Send + 'static + use<F>
    where
        F: Future<Output = Result<Content>> + Send + 'static,
    {
        let start = {
            let s = self.state();
            (!s.paused).then(|| Publication {
                sessions: s.online.values().map(|s| s.connection.clone()).collect(),
                winner: s.winner.clone(),
                epoch: self.0.pause_epoch.subscribe(),
            })
        };
        let app = self.clone();
        async move {
            let start = start.context("paused")?;
            let mut epoch = start.epoch.clone();
            tokio::select! {
                biased;
                _ = epoch.changed() => anyhow::bail!("paused"),
                _ = app.stopped() => anyhow::bail!("stopped"),
                result = async { app.publish_inner(start, load.await?, apply).await } => result,
            }
        }
    }

    async fn publish_inner(
        &self,
        start: Publication,
        content: Content,
        apply: bool,
    ) -> Result<usize> {
        let (body, source) = match &content {
            Content::Clip(clip) => {
                ensure!(
                    !self.0.config.text_only || (clip.items.len() == 1 && clip.plain().is_some()),
                    "text-only mode"
                );
                clip.validate()?;
                ensure!(!clip.sensitive(), "sensitive content filtered");
                (Body::Clip(clip.clone()), None)
            }
            Content::File(path) => {
                ensure!(!self.0.config.text_only, "text-only mode");
                let (file, source) = offer(path).await?;
                (Body::File(file), Some(source))
            }
        };
        let clock = {
            let mut s = self.state();
            ensure!(!s.paused && !start.epoch.has_changed()?, "paused");
            ensure!(s.winner == start.winner, "superseded");
            let clock = s.clock + 1;
            self.commit(
                &mut s,
                Change {
                    origin: self.id(),
                    clock,
                    content,
                },
                apply,
            )?;
            clock
        };
        let update = Arc::new(Update {
            origin: self.0.endpoint.id().as_bytes().to_vec(),
            clock,
            timestamp_ms: now(),
            body: Some(body),
        });
        let mut jobs = JoinSet::new();
        for peer in start.sessions {
            if !self
                .state()
                .online
                .get(&peer.remote_id().to_string())
                .is_some_and(|c| c.connection.stable_id() == peer.stable_id())
            {
                continue;
            }
            let limit = if source.is_some() { TRANSFER } else { HEADER };
            jobs.spawn(timeout(limit, send(peer, update.clone(), source.clone())));
        }
        let mut delivered = 0;
        while let Some(result) = jobs.join_next().await {
            if matches!(result, Ok(Ok(Ok(true)))) {
                delivered += 1;
            }
        }
        self.state().sent += delivered as u64;
        Ok(delivered)
    }

    // Clock hints are independent of large data streams. Do not echo a hint.
    async fn send_hints(&self, conn: &Connection) -> Result<()> {
        let mut hints = self.0.hints.subscribe();
        hints.mark_changed();
        while hints.changed().await.is_ok() {
            let clock = *hints.borrow_and_update();
            timeout(HEADER, async {
                let mut tx = conn.open_uni().await?;
                write(&mut tx, &ClockHint { clock }).await?;
                tx.finish()?;
                Ok::<_, anyhow::Error>(())
            })
            .await??;
        }
        Ok(())
    }

    async fn receive_hints(&self, conn: &Connection) -> Result<()> {
        let id = conn.remote_id().to_string();
        loop {
            let mut rx = conn.accept_uni().await?;
            let hint: ClockHint = timeout(HEADER, read(&mut rx, 16)).await??;
            ensure!(super::plausible_clock(hint.clock), "invalid clock hint");
            let mut s = self.state();
            ensure!(
                s.online
                    .get(&id)
                    .is_some_and(|c| c.connection.stable_id() == conn.stable_id()),
                "revoked"
            );
            s.clock = s.clock.max(hint.clock);
        }
    }

    pub(super) async fn receive(&self, conn: &Connection) {
        tokio::select! {
            _ = self.send_hints(conn) => {}
            _ = self.receive_hints(conn) => {}
            _ = self.receive_updates(conn) => {}
        }
    }

    async fn receive_updates(&self, conn: &Connection) {
        let mut jobs = JoinSet::new();
        loop {
            tokio::select! {
                next = conn.accept_bi() => {
                    let Ok((tx,rx)) = next else { break };
                    let Ok(permit) = self.0.transfers.clone().try_acquire_owned() else { continue };
                    let app = self.clone();
                    let conn = conn.clone();
                    let mut epoch = self.0.pause_epoch.subscribe();
                    if self.paused() { continue; }
                    jobs.spawn(async move {
                        let _permit = permit;
                        tokio::select! {
                            biased;
                            _ = epoch.changed() => {}
                            result = timeout(TRANSFER,app.handle(conn,tx,rx)) => {
                                if let Ok(Err(err)) = result {
                                    tracing::debug!(%err, "update declined");
                                }
                            }
                        }
                    });
                },
                Some(_) = jobs.join_next(), if !jobs.is_empty() => {}
            }
        }
    }

    async fn handle(&self, conn: Connection, mut tx: SendStream, mut rx: RecvStream) -> Result<()> {
        let update: Update = timeout(HEADER, read(&mut rx, MAX_FRAME)).await??;
        ensure!(
            update.origin == conn.remote_id().as_bytes(),
            "origin mismatch"
        );
        let id = conn.remote_id().to_string();
        let clock = update.clock;
        let active = |s: &super::State| {
            !s.paused
                && s.online
                    .get(&id)
                    .is_some_and(|c| c.connection.stable_id() == conn.stable_id())
                && (clock, id.as_str()) > (s.winner.0, s.winner.1.as_str())
                && clock > 0
                && super::plausible_clock(clock)
        };
        ensure!(active(&self.state()), "stale or paused");
        let mut staged = None;
        let content = match update.body.context("missing body")? {
            Body::Clip(mut clip) => {
                clip.validate()?;
                ensure!(!clip.sensitive(), "sensitive");
                if self.0.config.text_only {
                    clip = cliport_protocol::Clip::text(clip.plain().context("text required")?);
                }
                Content::Clip(clip)
            }
            Body::File(info) => {
                ensure!(
                    !self.0.config.text_only && self.0.config.receive_files,
                    "file reception disabled"
                );
                let dir = self.0.config.dir.join("inbox");
                staged = Some(stage(&mut rx, &dir, &info).await?);
                // No traversal, executable permissions, automatic opening or replacement.
                let dest = dir.join(format!("{}-{clock}-{}", &id[..12], info.name));
                Content::File(dest)
            }
        };
        {
            // Revocation or a concurrent copy can win while bytes are in flight.
            let mut s = self.state();
            ensure!(active(&s), "superseded");
            if let (Some(temp), Content::File(path)) = (staged, &content) {
                temp.persist_noclobber(path)?;
            }
            self.commit(
                &mut s,
                Change {
                    origin: id,
                    clock,
                    content,
                },
                true,
            )?;
            s.received += 1;
        }
        write(&mut tx, &Receipt { applied: true }).await?;
        tx.finish()?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn changing_or_replacing_an_offered_file_does_not_send_other_bytes() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let path = tmp.path().join("example.txt");
        std::fs::write(&path, b"original")?;
        let (_, source) = offer(&path).await?;
        let mut bytes = [0; 8];
        source.read(0, &mut bytes).await?;
        assert_eq!(&bytes, b"original");
        #[cfg(unix)]
        {
            let other = tmp.path().join("saved.txt");
            std::fs::rename(&path, &other)?;
            std::os::unix::fs::symlink(&other, &path)?;
            assert!(offer(&path).await.is_err());
            std::fs::remove_file(&path)?;
            std::fs::write(&path, b"replaced")?;
            source.read(0, &mut bytes).await?;
            assert_eq!(&bytes, b"original");
            std::fs::write(&other, b"modified")?;
        }
        #[cfg(not(unix))]
        std::fs::write(&path, b"modified")?;
        assert!(source.read(0, &mut bytes).await.is_err());
        Ok(())
    }
}
