use super::{Engine, Peer, Pending, local_ip, plausible_clock, valid_label};
use anyhow::{Context, Result, bail, ensure};
use cliport_protocol::{ALPN, Decision, Hello};
use iroh::{
    EndpointAddr, EndpointId,
    endpoint::{Connection, IncomingAddr, RecvStream, SendStream},
};
use prost::Message;
use std::{net::SocketAddr, time::Duration};
use tokio::{
    sync::oneshot,
    time::{sleep, timeout},
};

const HANDSHAKE: Duration = Duration::from_secs(12);
const PAIRING: Duration = Duration::from_secs(120);

pub(super) async fn write(tx: &mut SendStream, msg: &impl Message) -> Result<()> {
    let bytes = msg.encode_to_vec();
    tx.write_all(&u32::try_from(bytes.len())?.to_be_bytes())
        .await?;
    tx.write_all(&bytes).await?;
    Ok(())
}

pub(super) async fn read<M: Message + Default>(rx: &mut RecvStream, limit: usize) -> Result<M> {
    let mut prefix = [0; 4];
    rx.read_exact(&mut prefix).await?;
    let len = u32::from_be_bytes(prefix) as usize;
    ensure!(len <= limit, "oversize frame");
    let mut buf = vec![0; len];
    rx.read_exact(&mut buf).await?;
    Ok(M::decode(buf.as_slice())?)
}

impl Engine {
    pub(super) async fn listen(self) {
        while let Some(incoming) = self.0.endpoint.accept().await {
            let addr = match incoming.remote_addr() {
                IncomingAddr::Ip(addr) if self.0.relay.is_some() || local_ip(addr.ip()) => {
                    Some(addr)
                }
                IncomingAddr::Relay { url, .. } if Some(&url) == self.0.relay.as_ref() => None,
                _ => {
                    incoming.refuse();
                    continue;
                }
            };
            let Ok(permit) = self.0.incoming.clone().try_acquire_owned() else {
                incoming.refuse();
                continue;
            };
            let app = self.clone();
            tokio::spawn(async move {
                let _permit = permit;
                if let Ok(Ok(conn)) = timeout(HANDSHAKE, async { incoming.await }).await {
                    app.session(conn, addr, None).await;
                }
            });
        }
    }

    pub(super) async fn reconnect(self) {
        let mut tick = 0u64;
        loop {
            tokio::select! {
                _ = self.stopped() => return,
                _ = sleep(Duration::from_secs(3)) => {}
            }
            tick += 1;
            let ids: Vec<_> = {
                let s = self.state();
                s.trusted
                    .keys()
                    .filter(|id| !s.online.contains_key(*id))
                    .cloned()
                    .collect()
            };
            for id in ids {
                // Prefer a single initiator but recover even when only one address is usable.
                if self.id() < id || tick.is_multiple_of(3) {
                    let _ = self.dial(&id, None, false);
                }
            }
        }
    }

    pub(super) fn dial(&self, id: &str, address: Option<SocketAddr>, pair: bool) -> Result<()> {
        let key = id.parse::<EndpointId>()?;
        let mut s = self.state();
        ensure!(
            !s.pending.contains_key(id) && !s.online.contains_key(id),
            "already connected or pending"
        );
        ensure!(pair || s.trusted.contains_key(id), "untrusted");
        let candidates = match address {
            Some(addr) => vec![addr],
            None => {
                let mut discovered = s
                    .found
                    .get(id)
                    .map(|p| p.addresses.clone())
                    .unwrap_or_default();
                if let Some(addr) = s.trusted.get(id).and_then(|p| p.address)
                    && local_ip(addr.ip())
                    && !discovered.contains(&addr)
                {
                    discovered.push(addr);
                }
                discovered
            }
        };
        let address = candidates.first().copied();
        let mut target = EndpointAddr::new(key);
        for addr in candidates {
            ensure!(
                addr.port() != 0 && (local_ip(addr.ip()) || self.0.relay.is_some()),
                "expected a LAN address"
            );
            target = target.with_ip_addr(addr);
        }
        if let Some(relay) = &self.0.relay {
            target = target.with_relay_url(relay.clone());
        } else {
            ensure!(
                address.is_some(),
                "address unknown, specify IP:port or enable a relay"
            );
        }
        ensure!(
            s.dialing.len() < 32 && s.dialing.insert(id.into()),
            "already connecting or busy"
        );
        let app = self.clone();
        let id = id.to_owned();
        tokio::spawn(async move {
            let result = timeout(HANDSHAKE, app.0.endpoint.connect(target, ALPN)).await;
            app.state().dialing.remove(&id);
            match result {
                Ok(Ok(conn)) => app.session(conn, address, Some(pair)).await,
                _ if pair => {
                    app.warn("connection failed, verify the address and public key".into())
                }
                _ => {}
            }
        });
        Ok(())
    }

    async fn session(&self, conn: Connection, addr: Option<SocketAddr>, outgoing: Option<bool>) {
        let id = conn.remote_id().to_string();
        let sid = conn.stable_id();
        let result = self.authenticate(&conn, addr, outgoing).await;
        if let Err(err) = result {
            tracing::debug!(peer=%id, %err, "handshake ended");
            if outgoing == Some(true) {
                self.warn(format!("pairing failed: {err}"));
            }
        } else {
            self.receive(&conn).await;
        }
        let mut s = self.state();
        if s.pending.get(&id).is_some_and(|p| p.session == sid) {
            s.pending.remove(&id);
        }
        if s.online.get(&id).is_some_and(|c| c.stable_id() == sid) {
            s.online.remove(&id);
        }
        conn.close(0u32.into(), b"session ended");
    }

    async fn authenticate(
        &self,
        conn: &Connection,
        addr: Option<SocketAddr>,
        outgoing: Option<bool>,
    ) -> Result<()> {
        let id = conn.remote_id().to_string();
        let config = &self.0.config;
        let local = Hello {
            name: config.name.clone(),
            platform: config.platform.clone(),
            port: self.port().into(),
            port6: self.port6().unwrap_or(0).into(),
            pair: outgoing == Some(true),
            clock: self.state().clock,
        };
        let (mut tx, mut rx, hello) = timeout(HANDSHAKE, async {
            let (mut tx, mut rx) = if outgoing.is_some() {
                conn.open_bi().await?
            } else {
                conn.accept_bi().await?
            };
            if outgoing.is_some() {
                write(&mut tx, &local).await?;
            }
            let hello: Hello = read(&mut rx, 1024).await?;
            ensure!(
                valid_label(&hello.name)
                    && valid_label(&hello.platform)
                    && (1..=65535).contains(&hello.port)
                    && hello.port6 <= 65535
                    && plausible_clock(hello.clock),
                "invalid hello"
            );
            if outgoing.is_none() {
                ensure!(
                    hello.pair || self.state().trusted.contains_key(&id),
                    "pairing required"
                );
                write(&mut tx, &local).await?;
            } else {
                ensure!(!hello.pair, "unexpected pairing response");
            }
            Ok::<_, anyhow::Error>((tx, rx, hello))
        })
        .await??;
        let address = conn
            .paths()
            .iter()
            .find(|p| p.is_selected())
            .and_then(|path| {
                if let iroh::TransportAddr::Ip(addr) = path.remote_addr() {
                    Some(*addr)
                } else {
                    None
                }
            })
            .or(addr)
            .filter(|a| local_ip(a.ip()))
            .map(|mut a| {
                if a.is_ipv4() {
                    a.set_port(hello.port as u16);
                } else if hello.port6 != 0 {
                    a.set_port(hello.port6 as u16);
                }
                a
            });
        let peer = Peer {
            id: id.clone(),
            name: hello.name,
            platform: hello.platform,
            address,
            addresses: Vec::new(),
        };
        let pair = outgoing.unwrap_or(hello.pair);
        if pair {
            let mut bytes = [0; 4];
            conn.export_keying_material(&mut bytes, b"EXPORTER-Cliport-pair-v1", ALPN)
                .map_err(|_| anyhow::anyhow!("TLS channel binding unavailable"))?;
            let code = format!("{:06}", u32::from_be_bytes(bytes) % 1_000_000);
            let (decision, confirmed) = oneshot::channel();
            {
                let mut s = self.state();
                ensure!(
                    s.pending.len() < 8
                        && !s.pending.contains_key(&id)
                        && !s.online.contains_key(&id),
                    "busy"
                );
                s.pending.insert(
                    id.clone(),
                    Pending {
                        peer: peer.clone(),
                        code,
                        decision: Some(decision),
                        session: conn.stable_id(),
                    },
                );
            }
            // Never send a clipboard byte until both UI decisions refer to this same TLS session.
            let confirm = async {
                let accepted = confirmed.await.context("canceled")?;
                write(&mut tx, &Decision { accepted }).await?;
                ensure!(accepted, "rejected locally");
                Ok::<_, anyhow::Error>(())
            };
            let verify = async {
                ensure!(
                    read::<Decision>(&mut rx, 16).await?.accepted,
                    "peer rejected pairing"
                );
                Ok::<_, anyhow::Error>(())
            };
            tokio::select! {
                _ = conn.closed() => bail!("connection lost"),
                _ = sleep(PAIRING) => bail!("confirmation expired"),
                res = async { tokio::try_join!(confirm,verify) } => { res?; }
            }
        }
        tx.finish()?;
        let mut s = self.state();
        if pair {
            ensure!(
                s.pending
                    .get(&id)
                    .is_some_and(|p| p.session == conn.stable_id()),
                "canceled"
            );
            s.pending.remove(&id);
        } else {
            ensure!(
                s.trusted.contains_key(&id) && !s.pending.contains_key(&id),
                "trust revoked"
            );
        }
        // Resolve simultaneous reconnects identically at both ends.
        if let Some(old) = s.online.get(&id) {
            ensure!(outgoing.is_some() == (self.id() < id), "duplicate session");
            old.close(0u32.into(), b"duplicate");
        }
        s.store.trust(&peer)?;
        s.clock = s.clock.max(hello.clock);
        self.0.hints.send_replace(s.clock);
        s.trusted.insert(id.clone(), peer);
        s.online.insert(id, conn.clone());
        s.warning = None;
        Ok(())
    }
}
