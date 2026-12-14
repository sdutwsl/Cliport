//! DNS-SD provides connection hints, never keys to trust implicitly.
use super::{Engine, Peer, local_ip, valid_label};
use anyhow::Result;
use iroh::EndpointId;
use mdns_sd::{ResolvedService, ScopedIp, ServiceDaemon, ServiceEvent, ServiceInfo};
use std::net::{SocketAddr, SocketAddrV6};

const SERVICE: &str = "_cliport._udp.local.";

fn peer(info: &ResolvedService) -> Option<Peer> {
    if info.get_property_val_str("v")? != "1" || info.get_port() == 0 {
        return None;
    }
    let id = info
        .get_property_val_str("id")?
        .parse::<EndpointId>()
        .ok()?
        .to_string();
    let name = info.get_property_val_str("name")?;
    let platform = info.get_property_val_str("os")?;
    if !valid_label(name) || !valid_label(platform) {
        return None;
    }
    // IPv4 and IPv6 sockets can have different ephemeral ports. Retain all
    // local candidates, since the alphabetically first NIC may be a VM bridge.
    let port6 = info
        .get_property_val_str("udp6")
        .and_then(|v| v.parse::<u16>().ok())
        .unwrap_or(0);
    let mut addresses = info
        .get_addresses()
        .iter()
        .filter(|ip| local_ip(ip.to_ip_addr()))
        .filter_map(|ip| match ip {
            ScopedIp::V4(v4) => Some(SocketAddr::new((*v4.addr()).into(), info.get_port())),
            ScopedIp::V6(v6) if port6 != 0 => {
                let scope = if v6.addr().is_unicast_link_local() {
                    v6.scope_id().index
                } else {
                    0
                };
                if v6.addr().is_unicast_link_local() && scope == 0 {
                    return None;
                }
                Some(SocketAddr::V6(SocketAddrV6::new(
                    *v6.addr(),
                    port6,
                    0,
                    scope,
                )))
            }
            _ => None,
        })
        .collect::<Vec<_>>();
    addresses.sort_unstable();
    addresses.dedup();
    addresses.truncate(16);
    Some(Peer {
        id,
        name: name.into(),
        platform: platform.into(),
        address: Some(*addresses.first()?),
        addresses,
    })
}

impl Engine {
    pub(super) fn discover(&self) -> Result<()> {
        let daemon = ServiceDaemon::new()?;
        let id = self.id();
        let config = &self.0.config;
        let port6 = self.port6().unwrap_or(0).to_string();
        let properties = [
            ("v", "1"),
            ("udp6", &port6),
            ("name", &config.name),
            ("os", &config.platform),
            ("id", &id),
        ];
        let instance = format!("cliport-{}", &id[..20]);
        let service = ServiceInfo::new(
            SERVICE,
            &instance,
            &format!("{instance}.local."),
            "",
            self.port(),
            &properties[..],
        )?
        .enable_addr_auto();
        let fullname = service.get_fullname().to_owned();
        let events = daemon.browse(SERVICE)?;
        daemon.register(service)?;
        let engine = self.clone();
        tokio::spawn(async move {
            let mut instances = std::collections::HashMap::new();
            loop {
                tokio::select! {
                    _ = engine.stopped() => break,
                    event = events.recv_async() => match event {
                        Ok(ServiceEvent::ServiceResolved(info)) => {
                            let Some(p) = peer(&info) else { continue };
                            if p.id == id { continue; }
                            let mut s = engine.state();
                            if instances.len() < 128 || instances.contains_key(info.get_fullname()) {
                                let old = instances.insert(info.get_fullname().to_owned(), p.id.clone());
                                if let Some(previous) = old { s.found.remove(&previous); }
                                s.found.insert(p.id.clone(), p);
                            }
                        }
                        Ok(ServiceEvent::ServiceRemoved(_, name)) => {
                            if let Some(id) = instances.remove(&name) { engine.state().found.remove(&id); }
                        }
                        Ok(_) => {}
                        Err(_) => break,
                    }
                }
            }
            let _ = daemon.unregister(&fullname);
            let _ = daemon.shutdown();
            engine.state().mdns = false;
        });
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_multiple_interfaces_without_public_candidates() {
        let id = iroh::SecretKey::generate().public().to_string();
        let properties = [
            ("v", "1"),
            ("id", &id),
            ("name", "Test"),
            ("os", "Linux"),
            ("udp6", "4321"),
        ];
        let info = ServiceInfo::new(
            SERVICE,
            "test",
            "test.local.",
            "192.168.2.4,10.1.2.3,203.0.113.1,fd00::a,2001:db8::1",
            1234,
            &properties[..],
        )
        .unwrap();
        let peer = peer(&info.as_resolved_service()).unwrap();
        assert_eq!(peer.addresses.len(), 3);
        for expected in ["10.1.2.3:1234", "192.168.2.4:1234", "[fd00::a]:4321"] {
            assert!(peer.addresses.contains(&expected.parse().unwrap()));
        }
    }
}
