//! DNS-SD provides connection hints, never keys to trust implicitly.
use super::{Engine, Peer, local_ip, valid_label};
use anyhow::Result;
use iroh::EndpointId;
use mdns_sd::{ResolvedService, ServiceDaemon, ServiceEvent, ServiceInfo};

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
    let ip = info
        .get_addresses_v4()
        .into_iter()
        .filter(|ip| local_ip((*ip).into()))
        .min()?;
    Some(Peer {
        id,
        name: name.into(),
        platform: platform.into(),
        address: Some((ip, info.get_port()).into()),
    })
}

impl Engine {
    pub(super) fn discover(&self) -> Result<()> {
        let daemon = ServiceDaemon::new()?;
        let id = self.id();
        let config = &self.0.config;
        let properties = [
            ("v", "1"),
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
