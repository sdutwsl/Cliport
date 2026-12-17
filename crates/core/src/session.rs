use super::{Engine, Peer, Pending, local_ip, plausible_clock, valid_label};
use anyhow::{Context, Result, bail, ensure};
use cliport_protocol::{ALPN, Decision, Hello};
use iroh::{
    EndpointAddr, EndpointId,
    endpoint::{Connection, IncomingAddr, LocalTransportAddr, RecvStream, SendStream},
};
use prost::Message;
use std::{
    net::{IpAddr, Ipv4Addr, Ipv6Addr, SocketAddr},
    time::Duration,
};
use tokio::{
    sync::oneshot,
    time::{sleep, timeout},
};

const HANDSHAKE: Duration = Duration::from_secs(12);
const FIRST_LAN_ATTEMPT: Duration = Duration::from_secs(3);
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

fn routes(state: &super::State, id: &str) -> Vec<SocketAddr> {
    let mut candidates = state
        .found
        .get(id)
        .map(|p| p.addresses.clone())
        .unwrap_or_default();
    if let Some(addr) = state.trusted.get(id).and_then(|p| p.address)
        && local_ip(addr.ip())
        && !candidates.contains(&addr)
    {
        candidates.push(addr);
    }
    candidates
}

fn lan_source(remote: SocketAddr, local: LocalTransportAddr) -> Option<SocketAddr> {
    if local_ip(remote.ip()) {
        return Some(remote);
    }
    // Two profiles on one host may reconnect via a cached VPN address.
    // Require the packet's destination and source to be the same local IP.
    // Save loopback for this case, never the external interface address.
    let LocalTransportAddr::Ip(Some(destination)) = local else {
        return None;
    };
    if destination != remote.ip() || destination.is_unspecified() || destination.is_multicast() {
        return None;
    }
    let ip = match destination {
        IpAddr::V4(_) => IpAddr::V4(Ipv4Addr::LOCALHOST),
        IpAddr::V6(_) => IpAddr::V6(Ipv6Addr::LOCALHOST),
    };
    Some(SocketAddr::new(ip, remote.port()))
}

// QUIC may migrate to a different interface during pairing. Only persist a
// LAN address, but retain the original route if the selected path is outside
// our LAN scope (for example, a VPN interface).
fn reconnect_address(
    selected: Option<SocketAddr>,
    initial: Option<SocketAddr>,
    hello: &Hello,
) -> Option<SocketAddr> {
    let mut addr = selected
        .into_iter()
        .chain(initial)
        .find(|a| local_ip(a.ip()))?;
    if addr.is_ipv4() {
        addr.set_port(hello.port as u16);
    } else if hello.port6 != 0 {
        addr.set_port(hello.port6 as u16);
    }
    Some(addr)
}

impl Engine {
    pub(super) async fn listen(self) {
        while let Some(incoming) = self.0.endpoint.accept().await {
            // Iroh can race several paths for one connection. Ignore each
            // disallowed path without aborting a concurrent LAN handshake.
            let addr = match incoming.remote_addr() {
                IncomingAddr::Ip(addr) if self.0.relay.is_some() => Some(addr),
                IncomingAddr::Ip(addr) => {
                    let Some(lan) = lan_source(addr, incoming.local_addr()) else {
                        incoming.ignore();
                        continue;
                    };
                    Some(lan)
                }
                IncomingAddr::Relay { url, .. } if Some(&url) == self.0.relay.as_ref() => None,
                _ => {
                    incoming.ignore();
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
            // Try all stored addresses immediately on process restoration.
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
            tokio::select! {
                _ = self.stopped() => return,
                _ = sleep(Duration::from_secs(3)) => {}
            }
            tick += 1;
        }
    }

    fn target(
        &self,
        key: EndpointId,
        candidates: &[SocketAddr],
        prefer_routed: bool,
    ) -> Result<EndpointAddr> {
        let mut target = EndpointAddr::new(key);
        // On hosts with virtual NICs, the same link-local IPv6 address may be
        // announced on many scopes. Try private IPv4 and ULA first. An IPv6-only
        // LAN with only link-local candidates still gets an immediate attempt.
        let primary = |a: &SocketAddr| match a.ip() {
            std::net::IpAddr::V4(v4) => v4.is_private(),
            std::net::IpAddr::V6(v6) => v6.is_unique_local(),
        };
        let filter = prefer_routed && candidates.iter().any(primary);
        for &addr in candidates {
            ensure!(
                addr.port() != 0 && (local_ip(addr.ip()) || self.0.relay.is_some()),
                "expected a LAN address"
            );
            if !filter || primary(&addr) {
                target = target.with_ip_addr(addr);
            }
        }
        if let Some(relay) = &self.0.relay {
            target = target.with_relay_url(relay.clone());
        } else {
            ensure!(
                !candidates.is_empty(),
                "address unknown, specify IP:port or enable a relay"
            );
        }
        Ok(target)
    }

    async fn connect_to(&self, target: EndpointAddr, limit: Duration) -> Result<Connection> {
        tracing::debug!(
            ipv4 = target.ip_addrs().filter(|a| a.is_ipv4()).count(),
            ipv6 = target.ip_addrs().filter(|a| a.is_ipv6()).count(),
            relay = self.0.relay.is_some(),
            "dialing peer"
        );
        Ok(timeout(limit, self.0.endpoint.connect(target, ALPN)).await??)
    }

    pub(super) fn dial(&self, id: &str, address: Option<SocketAddr>, pair: bool) -> Result<()> {
        let key = id.parse::<EndpointId>()?;
        let mut s = self.running_state()?;
        ensure!(
            !s.pending.contains_key(id) && !s.online.contains_key(id),
            "already connected or pending"
        );
        ensure!(pair || s.trusted.contains_key(id), "untrusted");
        let local_lookup = address.is_none() && self.0.relay.is_none() && self.0.config.mdns;
        let candidates = match address {
            Some(addr) => vec![addr],
            None => routes(&s, id),
        };
        let mut address = candidates.first().copied();
        let target = self.target(key, &candidates, local_lookup)?;
        ensure!(
            s.dialing.len() < 32 && s.dialing.insert(id.into()),
            "already connecting or busy"
        );
        if pair {
            s.warning = None;
        }
        let app = self.clone();
        let id = id.to_owned();
        tokio::spawn(async move {
            let limit = if local_lookup {
                FIRST_LAN_ATTEMPT
            } else {
                HANDSHAKE
            };
            let mut result = app.connect_to(target, limit).await;
            if result.is_err() && local_lookup {
                // DNS-SD records can arrive in separate datagrams or change ports
                // mid-dial. Re-read the candidates once, within the original budget.
                let latest = {
                    let s = app.state();
                    (!s.online.contains_key(&id)
                        && !s.pending.contains_key(&id)
                        && (pair || s.trusted.contains_key(&id)))
                    .then(|| routes(&s, &id))
                };
                if let Some(latest) = latest
                    && let Ok(next) = app.target(key, &latest, false)
                {
                    address = latest.first().copied();
                    result = app.connect_to(next, HANDSHAKE - limit).await;
                }
            }
            app.state().dialing.remove(&id);
            match result {
                Ok(conn) => app.session(conn, address, Some(pair)).await,
                Err(err) => {
                    tracing::debug!(%err, "connection failed");
                    if pair {
                        app.warn("connection failed, verify the address and public key".into())
                    }
                }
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
        if s.online
            .get(&id)
            .is_some_and(|c| c.connection.stable_id() == sid)
        {
            s.online.remove(&id);
            self.0.connections.send_replace(s.online.len());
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
            instance: self.0.instance,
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
        let selected = conn
            .paths()
            .iter()
            .find(|p| p.is_selected())
            .and_then(|path| {
                if let iroh::TransportAddr::Ip(addr) = path.remote_addr() {
                    Some(*addr)
                } else {
                    None
                }
            });
        let peer = Peer {
            id: id.clone(),
            address: reconnect_address(selected, addr, &hello),
            name: hello.name,
            platform: hello.platform,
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
                let mut s = self.running_state()?;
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
        let mut s = self.running_state()?;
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
            // A sticky mobile service or desktop worker may have restarted
            // before QUIC timed out the old connection. Only break ties by
            // identity when both connections are from the same process.
            let restarted =
                old.instance != 0 && hello.instance != 0 && old.instance != hello.instance;
            ensure!(
                restarted || outgoing.is_some() == (self.id() < id),
                "duplicate session"
            );
            old.connection.close(0u32.into(), b"duplicate");
        }
        s.store()?.trust(&peer)?;
        s.clock = s.clock.max(hello.clock);
        self.0.hints.send_replace(s.clock);
        s.trusted.insert(id.clone(), peer);
        s.online.insert(
            id,
            super::Session {
                connection: conn.clone(),
                instance: hello.instance,
            },
        );
        self.0.connections.send_replace(s.online.len());
        s.warning = None;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_same_host_traffic_can_use_an_external_interface_in_lan_mode() -> Result<()> {
        let remote = "100.64.1.2:4321".parse::<SocketAddr>()?;
        let local = |ip| LocalTransportAddr::Ip(Some(ip));
        assert_eq!(
            lan_source(remote, local(remote.ip())),
            Some("127.0.0.1:4321".parse()?)
        );
        assert_eq!(lan_source(remote, local("100.64.1.3".parse()?)), None);
        assert_eq!(lan_source(remote, LocalTransportAddr::Ip(None)), None);
        let v6 = "[2001:db8::3]:5678".parse::<SocketAddr>()?;
        assert_eq!(lan_source(v6, local(v6.ip())), Some("[::1]:5678".parse()?));
        assert_eq!(lan_source(v6, local("2001:db8::4".parse()?)), None);
        let private = "192.168.2.2:1234".parse()?;
        assert_eq!(
            lan_source(private, LocalTransportAddr::Ip(None)),
            Some(private)
        );
        Ok(())
    }

    #[test]
    fn path_migration_cannot_erase_the_original_lan_route() -> Result<()> {
        let hello = Hello {
            port: 1234,
            port6: 5678,
            ..Hello::default()
        };
        let external = Some("[2001:db8::2]:3333".parse()?);
        let initial = Some("192.168.1.50:2444".parse()?);
        let local = Some("[fe80::2%3]:5555".parse()?);
        assert_eq!(
            reconnect_address(external, initial, &hello),
            Some("192.168.1.50:1234".parse()?)
        );
        assert_eq!(
            reconnect_address(local, initial, &hello),
            Some("[fe80::2%3]:5678".parse()?)
        );
        assert_eq!(reconnect_address(external, None, &hello), None);
        assert_eq!(reconnect_address(None, external, &hello), None);
        Ok(())
    }

    #[tokio::test]
    async fn lan_attempts_prefer_private_addresses_and_keep_link_local_fallback() -> Result<()> {
        let tmp = tempfile::tempdir()?;
        let app = Engine::start(crate::Config {
            dir: tmp.path().join("profile"),
            mdns: false,
            ..crate::Config::default()
        })
        .await?;
        let id = iroh::SecretKey::generate().public();
        let addresses = [
            "10.1.2.3:1234".parse()?,
            "[fd00::3]:1234".parse()?,
            "[fe80::2%1]:1234".parse()?,
            "[fe80::2%2]:1234".parse()?,
        ];
        let preferred = app.target(id, &addresses, true)?;
        assert_eq!(preferred.ip_addrs().count(), 2);
        assert!(preferred.ip_addrs().all(|a| addresses[..2].contains(a)));
        assert_eq!(app.target(id, &addresses, false)?.ip_addrs().count(), 4);
        assert_eq!(app.target(id, &addresses[2..], true)?.ip_addrs().count(), 2);
        app.close().await;
        Ok(())
    }
}
