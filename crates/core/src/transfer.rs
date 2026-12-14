use super::{
    Change, Content, Engine, now,
    session::{read, write},
};
use anyhow::{Context, Result, ensure};
use cliport_protocol::{ClockHint, FileOffer, MAX_FILE, MAX_FRAME, Receipt, Update, update::Body};
use iroh::endpoint::{Connection, RecvStream, SendStream};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};
use tokio::{
    fs::File,
    io::{AsyncReadExt, AsyncWriteExt},
    task::JoinSet,
    time::timeout,
};

const TRANSFER: Duration = Duration::from_secs(300);
const HEADER: Duration = Duration::from_secs(15);
const CHUNK: usize = 64 * 1024;

async fn offer(path: &Path) -> Result<FileOffer> {
    let meta = tokio::fs::symlink_metadata(path).await?;
    ensure!(
        meta.is_file() && meta.len() <= MAX_FILE,
        "expected a regular file up to 512 MiB"
    );
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .context("non UTF-8 filename")?;
    let mut file = File::open(path).await?.take(MAX_FILE + 1);
    let mut hash = blake3::Hasher::new();
    let mut buf = vec![0; CHUNK];
    let mut size = 0;
    loop {
        let n = file.read(&mut buf).await?;
        if n == 0 {
            break;
        }
        hash.update(&buf[..n]);
        size += n as u64;
    }
    ensure!(size == meta.len(), "file changed");
    let offer = FileOffer {
        name: name.into(),
        size,
        hash: hash.finalize().as_bytes().to_vec(),
    };
    offer.validate()?;
    Ok(offer)
}

async fn send(conn: Connection, update: Arc<Update>, path: Option<PathBuf>) -> Result<bool> {
    let (mut tx, mut rx) = conn.open_bi().await?;
    write(&mut tx, &*update).await?;
    if let (Some(Body::File(info)), Some(path)) = (&update.body, path) {
        let mut input = File::open(path).await?.take(info.size);
        let mut buf = vec![0; CHUNK];
        loop {
            let n = input.read(&mut buf).await?;
            if n == 0 {
                break;
            }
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

impl Engine {
    /// Send directly to each connected, trusted peer. Received events are never forwarded.
    pub async fn publish(&self, content: Content, apply: bool) -> Result<usize> {
        let mut epoch = self.0.pause_epoch.subscribe();
        tokio::select! {
            biased;
            _ = epoch.changed() => anyhow::bail!("paused"),
            _ = self.stopped() => anyhow::bail!("stopped"),
            result = self.publish_inner(content, apply) => result,
        }
    }

    async fn publish_inner(&self, content: Content, apply: bool) -> Result<usize> {
        ensure!(!self.paused(), "paused");
        let (body, path) = match &content {
            Content::Clip(clip) => {
                clip.validate()?;
                ensure!(!clip.sensitive(), "sensitive content filtered");
                (Body::Clip(clip.clone()), None)
            }
            Content::File(path) => (Body::File(offer(path).await?), Some(path.clone())),
        };
        let (peers, clock) = {
            let mut s = self.state();
            ensure!(!s.paused, "paused");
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
            (s.online.values().cloned().collect::<Vec<_>>(), clock)
        };
        let update = Arc::new(Update {
            origin: self.0.endpoint.id().as_bytes().to_vec(),
            clock,
            timestamp_ms: now(),
            body: Some(body),
        });
        let mut jobs = JoinSet::new();
        for peer in peers {
            let limit = if path.is_some() { TRANSFER } else { HEADER };
            jobs.spawn(timeout(limit, send(peer, update.clone(), path.clone())));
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
                    .is_some_and(|c| c.stable_id() == conn.stable_id()),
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
                    .is_some_and(|c| c.stable_id() == conn.stable_id())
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
                ensure!(self.0.config.receive_files, "file reception disabled");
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
