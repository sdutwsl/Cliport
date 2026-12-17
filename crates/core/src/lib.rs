//! Shared runtime. UI, desktop and mobile adapters submit the same commands.
//! No adapter is allowed to grant trust on the basis of discovery data.
mod discovery;
pub mod ipc;
mod session;
mod store;
mod transfer;

use anyhow::{Context, Result, ensure};
use base64::{Engine as _, prelude::BASE64_STANDARD};
use cliport_protocol::{ALPN, Clip, HTML, Item, MAX_CLOCK, MAX_IMAGE, PNG, TEXT};
use iroh::{
    Endpoint, EndpointId, RelayMap, RelayMode, RelayUrl,
    endpoint::{Connection, presets},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{
    collections::{BTreeMap, BTreeSet},
    net::{IpAddr, SocketAddr},
    path::PathBuf,
    sync::{Arc, Mutex, MutexGuard},
    time::{SystemTime, UNIX_EPOCH},
};
use store::{Peer, Store};
use tokio::sync::{Semaphore, oneshot, watch};

#[derive(Clone, Deserialize, Serialize)]
#[serde(default)]
pub struct Config {
    pub dir: PathBuf,
    pub name: String,
    pub platform: String,
    pub port: u16,
    pub mdns: bool,
    pub relay: Option<String>,
    pub history: bool,
    pub receive_files: bool,
    pub share_files: bool,
    pub text_only: bool,
    pub headless: bool,
}

impl Default for Config {
    fn default() -> Self {
        Self {
            dir: PathBuf::new(),
            name: "Cliport".into(),
            platform: std::env::consts::OS.into(),
            port: 0,
            mdns: true,
            relay: None,
            history: false,
            receive_files: false,
            share_files: false,
            text_only: false,
            headless: false,
        }
    }
}

#[derive(Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case")]
pub enum Request {
    Status,
    Pair {
        id: String,
        address: Option<SocketAddr>,
    },
    Approve {
        id: String,
        code: String,
    },
    Reject {
        id: String,
    },
    Revoke {
        id: String,
    },
    Pause {
        paused: bool,
    },
    Send {
        text: String,
    },
    SendHtml {
        text: String,
        html: String,
    },
    SendImage {
        path: PathBuf,
    },
    SendFile {
        path: PathBuf,
    },
    ReadImage {
        revision: String,
    },
    Inbox,
    Read,
    History,
    ClearHistory,
    Stop,
}

#[derive(Clone)]
pub struct Engine(Arc<Inner>);

struct Inner {
    instance: u64,
    config: Config,
    endpoint: Endpoint,
    port: u16,
    relay: Option<RelayUrl>,
    state: Mutex<State>,
    changed: watch::Sender<Option<Arc<Change>>>,
    connections: watch::Sender<usize>,
    shutdown: watch::Sender<bool>,
    pause_epoch: watch::Sender<()>,
    hints: watch::Sender<u64>,
    incoming: Arc<Semaphore>,
    transfers: Arc<Semaphore>,
}

struct Pending {
    peer: Peer,
    code: String,
    decision: Option<oneshot::Sender<bool>>,
    session: usize,
}

struct Session {
    connection: Connection,
    instance: u64,
}

struct State {
    store: Option<Store>,
    trusted: BTreeMap<String, Peer>,
    found: BTreeMap<String, Peer>,
    pending: BTreeMap<String, Pending>,
    dialing: BTreeSet<String>,
    online: BTreeMap<String, Session>,
    clock: u64,
    winner: (u64, String),
    latest: Option<Arc<Change>>,
    paused: bool,
    mdns: bool,
    warning: Option<String>,
    sent: u64,
    received: u64,
}

impl State {
    fn store(&mut self) -> Result<&mut Store> {
        self.store.as_mut().context("engine stopped")
    }
}

#[derive(Clone)]
pub enum Content {
    Clip(Clip),
    File(PathBuf),
}

pub struct Change {
    pub origin: String,
    pub clock: u64,
    pub content: Content,
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

// No real profile could have generated more than one event per microsecond
// since the epoch. Keep a remote counter far away from SQLite's signed limit.
fn plausible_clock(clock: u64) -> bool {
    clock < MAX_CLOCK && clock <= now().max(1_577_836_800_000).saturating_mul(1000)
}

fn valid_label(label: &str) -> bool {
    !label.trim().is_empty() && label.len() <= 96 && !label.chars().any(char::is_control)
}

fn local_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => v4.is_private() || v4.is_loopback() || v4.is_link_local(),
        IpAddr::V6(v6) => v6.is_unique_local() || v6.is_loopback() || v6.is_unicast_link_local(),
    }
}

impl Engine {
    pub async fn start(config: Config) -> Result<Self> {
        ensure!(
            valid_label(&config.name) && valid_label(&config.platform),
            "invalid name or platform"
        );
        ensure!(!config.dir.as_os_str().is_empty(), "profile path required");
        let store = Store::open(&config.dir)?;
        let (secret, clock) = store.identity()?;
        let trusted = store.peers()?;
        let paused = store.paused()?;
        ensure!(plausible_clock(clock), "invalid stored clock");
        let relay = config
            .relay
            .as_deref()
            .map(str::parse::<RelayUrl>)
            .transpose()?;
        if let Some(url) = &relay {
            ensure!(
                url.username().is_empty()
                    && url.password().is_none()
                    && url.query().is_none()
                    && url.fragment().is_none()
                    && url.path() == "/",
                "relay URL must be an origin without credentials, path, query or fragment"
            );
            ensure!(
                url.scheme() == "https"
                    || (url.scheme() == "http"
                        && matches!(url.host_str(), Some("localhost" | "127.0.0.1"))),
                "use an HTTPS relay"
            );
        }
        let mode = match &relay {
            None => RelayMode::Disabled,
            Some(url) => RelayMode::Custom(RelayMap::from_iter([url.clone()])),
        };
        // Minimal deliberately omits public DNS publishing and discovery.
        let report = if relay.is_none() {
            iroh::endpoint::NetReportConfig::minimal()
        } else {
            iroh::endpoint::NetReportConfig::default()
        };
        let endpoint = Endpoint::builder(presets::Minimal)
            .portmapper_config(iroh::endpoint::PortmapperConfig::Disabled)
            .net_report_config(report)
            .secret_key(secret)
            .alpns(vec![ALPN.to_vec()])
            .relay_mode(mode)
            .transport_config(
                iroh::endpoint::QuicTransportConfig::builder()
                    .keep_alive_interval(std::time::Duration::from_secs(5))
                    .build(),
            )
            .bind_addr(SocketAddr::from(([0, 0, 0, 0], config.port)))?
            .bind()
            .await?;
        let port = endpoint
            .bound_sockets()
            .into_iter()
            .find(SocketAddr::is_ipv4)
            .context("no IPv4 socket")?
            .port();
        let app = Self(Arc::new(Inner {
            instance: getrandom::u64()?.max(1),
            config,
            endpoint,
            port,
            relay,
            state: Mutex::new(State {
                store: Some(store),
                trusted,
                clock,
                winner: (clock, "~".into()),
                found: Default::default(),
                pending: Default::default(),
                dialing: Default::default(),
                online: Default::default(),
                latest: None,
                paused,
                mdns: false,
                warning: None,
                sent: 0,
                received: 0,
            }),
            changed: watch::channel(None).0,
            connections: watch::channel(0).0,
            shutdown: watch::channel(false).0,
            pause_epoch: watch::channel(()).0,
            hints: watch::channel(clock).0,
            incoming: Arc::new(Semaphore::new(32)),
            transfers: Arc::new(Semaphore::new(6)),
        }));
        if app.0.config.mdns {
            match app.discover() {
                Ok(()) => app.state().mdns = true,
                Err(err) => app.warn(format!("mDNS unavailable: {err}")),
            }
        }
        tokio::spawn(app.clone().listen());
        tokio::spawn(app.clone().reconnect());
        Ok(app)
    }

    fn state(&self) -> MutexGuard<'_, State> {
        self.0.state.lock().expect("state poisoned")
    }

    fn running_state(&self) -> Result<MutexGuard<'_, State>> {
        let state = self.state();
        ensure!(!*self.0.shutdown.borrow(), "engine stopped");
        Ok(state)
    }

    pub fn id(&self) -> String {
        self.0.endpoint.id().to_string()
    }
    pub fn port(&self) -> u16 {
        self.0.port
    }
    fn port6(&self) -> Option<u16> {
        self.0
            .endpoint
            .bound_sockets()
            .into_iter()
            .find(SocketAddr::is_ipv6)
            .map(|addr| addr.port())
    }
    pub fn subscribe(&self) -> watch::Receiver<Option<Arc<Change>>> {
        self.0.changed.subscribe()
    }
    /// A connection event must never replace a pending clipboard update.
    pub fn subscribe_connections(&self) -> watch::Receiver<usize> {
        self.0.connections.subscribe()
    }
    /// Native mobile network callbacks report handovers which are not
    /// necessarily visible to the Rust network monitor.
    pub async fn network_changed(&self) {
        self.0.endpoint.network_change().await;
    }

    pub fn paused(&self) -> bool {
        self.state().paused
    }
    pub fn warn(&self, message: String) {
        tracing::warn!("{message}");
        self.state().warning = Some(message);
    }

    pub async fn stopped(&self) {
        let _ = self.0.shutdown.subscribe().wait_for(|v| *v).await;
    }

    fn begin_shutdown(&self) {
        let mut s = self.state();
        if self.0.shutdown.send_replace(true) {
            return;
        }
        // Invalidate outstanding permissions and transfers before closing
        // sockets. Leave the user's persisted pause preference untouched.
        s.paused = true;
        s.pending.clear();
        s.online.clear();
        self.0.connections.send_replace(0);
        s.latest = None;
        self.0.pause_epoch.send_replace(());
        self.0.changed.send_replace(None);
    }

    pub async fn close(&self) {
        self.begin_shutdown();
        self.0.endpoint.close().await;
        // Network tasks and FFI calls may outlive this await. Close the DB
        // and release its lock under the same mutex that protects every write.
        self.state().store.take();
    }

    fn status(&self) -> Value {
        let state = self.state();
        let pending: Vec<_> = state
            .pending
            .values()
            .map(|p| {
                json!({
                    "id":p.peer.id, "name":p.peer.name, "platform":p.peer.platform,
                    "code":p.code, "approved":p.decision.is_none(),
                })
            })
            .collect();
        let trusted: Vec<_> = state
            .trusted
            .values()
            .map(|p| {
                let conn = state.online.get(&p.id).map(|s| &s.connection);
                let path = conn.and_then(|c| {
                    c.paths()
                        .iter()
                        .find(|p| p.is_selected())
                        .map(|p| if p.is_relay() { "relay" } else { "direct" })
                });
                json!({
                    "id":p.id, "name":p.name, "platform":p.platform, "address":p.address,
                    "online":conn.is_some(), "path":path,
                })
            })
            .collect();
        let discovered: Vec<_> = state
            .found
            .values()
            .filter(|p| !state.trusted.contains_key(&p.id))
            .collect();
        json!({
            "id": self.id(), "name":self.0.config.name, "platform": self.0.config.platform,
            "pid": std::process::id(), "port": self.port(), "port6":self.port6(), "headless":self.0.config.headless,
            "addresses": self.0.endpoint.addr().ip_addrs().filter(|addr|self.0.relay.is_some() || local_ip(addr.ip())).collect::<Vec<_>>(),
            "mdns":state.mdns, "relay":self.0.config.relay, "paused":state.paused,
            "relay_connected": self.0.endpoint.addr().relay_urls().next().is_some(),
            "share_files":self.0.config.share_files,"text_only":self.0.config.text_only,
            "history":self.0.config.history, "receive_files":self.0.config.receive_files,
            "discovered":discovered, "trusted":trusted, "pending":pending, "sent":state.sent,
            "received":state.received, "warning":state.warning,
            "revision":state.latest.as_ref().map(|e| format!("{}/{}",e.origin,e.clock)),
        })
    }

    /// Commands originate exclusively from the local control channel or in-process FFI.
    pub async fn request(&self, command: Request) -> Result<Value> {
        ensure!(
            matches!(command, Request::Stop) || !*self.0.shutdown.borrow(),
            "engine stopped"
        );
        match command {
            Request::Status => return Ok(self.status()),
            Request::Pair { id, address } => {
                let id = id.parse::<EndpointId>()?.to_string();
                ensure!(id != self.id(), "cannot pair with self");
                self.dial(&id, address, true)?;
            }
            Request::Approve { id, code } => {
                let mut s = self.running_state()?;
                let p = s.pending.get_mut(&id).context("no pending request")?;
                ensure!(p.code == code, "pairing code mismatch");
                p.decision
                    .take()
                    .context("already confirmed")?
                    .send(true)
                    .map_err(|_| anyhow::anyhow!("request expired"))?;
            }
            Request::Reject { id } => {
                let mut s = self.running_state()?;
                let p = s.pending.remove(&id).context("no pending request")?;
                if let Some(tx) = p.decision {
                    let _ = tx.send(false);
                }
            }
            Request::Revoke { id } => {
                let mut s = self.running_state()?;
                ensure!(s.trusted.contains_key(&id), "unknown device");
                s.store()?.forget(&id)?;
                s.trusted.remove(&id);
                s.pending.remove(&id);
                if let Some(conn) = s.online.remove(&id) {
                    self.0.connections.send_replace(s.online.len());
                    conn.connection.close(1u32.into(), b"revoked");
                }
            }
            Request::Pause { paused } => {
                let mut s = self.running_state()?;
                if s.paused != paused {
                    s.store()?.set_paused(paused)?;
                    s.paused = paused;
                    // Abort work begun before a pause, even if the user resumes quickly.
                    self.0.pause_epoch.send_replace(());
                    self.0.changed.send_replace(None);
                }
            }
            Request::Send { text } => {
                let delivered = self.publish(Content::Clip(Clip::text(text)), true).await?;
                return Ok(json!({"delivered": delivered}));
            }
            Request::SendHtml { text, html } => {
                let clip = Clip {
                    items: vec![Item::new(HTML, html), Item::new(TEXT, text)],
                };
                let delivered = self.publish(Content::Clip(clip), true).await?;
                return Ok(json!({"delivered": delivered}));
            }
            Request::SendImage { path } => {
                use tokio::io::AsyncReadExt;
                ensure!(!self.0.config.text_only, "images disabled");
                let delivered = self
                    .publish_with(true, async move {
                        let meta = tokio::fs::symlink_metadata(&path).await?;
                        ensure!(
                            meta.is_file() && meta.len() <= MAX_IMAGE as u64,
                            "expected a PNG up to 12 MiB"
                        );
                        let mut data = Vec::with_capacity(meta.len() as usize);
                        tokio::fs::File::open(path)
                            .await?
                            .take(MAX_IMAGE as u64 + 1)
                            .read_to_end(&mut data)
                            .await?;
                        Ok(Content::Clip(Clip {
                            items: vec![Item::new(PNG, data)],
                        }))
                    })
                    .await?;
                return Ok(json!({"delivered": delivered}));
            }
            Request::ReadImage { revision } => {
                // An explicit request keeps binary content out of the regular status poll.
                let latest = self.state().latest.clone().context("no image")?;
                ensure!(
                    revision == format!("{}/{}", latest.origin, latest.clock),
                    "image superseded"
                );
                let Content::Clip(clip) = &latest.content else {
                    anyhow::bail!("expected image")
                };
                return Ok(Value::String(
                    BASE64_STANDARD.encode(clip.get(PNG).context("expected PNG")?),
                ));
            }
            Request::Inbox => {
                let dir = self.0.config.dir.join("inbox");
                return tokio::task::spawn_blocking(move || transfer::inbox(&dir)).await?;
            }
            Request::SendFile { path } => {
                let delivered = self.publish(Content::File(path), false).await?;
                return Ok(json!({"delivered": delivered}));
            }
            Request::Read => {
                let s = self.state();
                return Ok(match s.latest.as_deref() {
                    Some(Change {
                        origin,
                        clock,
                        content: Content::Clip(clip),
                    }) => {
                        json!({"origin":origin, "clock":clock, "text":clip.plain(),
                        "html":clip.get(HTML).and_then(|data| std::str::from_utf8(data).ok()), "mime":clip.items[0].mime})
                    }
                    Some(Change {
                        origin,
                        clock,
                        content: Content::File(path),
                    }) => json!({"origin":origin, "clock":clock, "file":path}),
                    None => Value::Null,
                });
            }
            Request::History => {
                return Ok(serde_json::to_value(
                    self.running_state()?.store()?.history()?,
                )?);
            }
            Request::ClearHistory => self.running_state()?.store()?.clear()?,
            Request::Stop => self.begin_shutdown(),
        }
        Ok(json!({"ok":true}))
    }

    fn commit(&self, s: &mut State, change: Change, apply: bool) -> Result<()> {
        ensure!(
            change.clock > 0 && change.clock < MAX_CLOCK,
            "invalid logical clock"
        );
        let text = match &change.content {
            Content::Clip(clip) if self.0.config.history => {
                clip.plain().filter(|t| t.len() <= 16384)
            }
            _ => None,
        };
        let clock = change.clock.max(s.clock);
        s.store()?.record(clock, now(), &change.origin, text)?;
        s.clock = clock;
        // Tell neighbors how to order their next event without forwarding the content.
        self.0.hints.send_replace(clock);
        s.winner = (change.clock, change.origin.clone());
        let change = Arc::new(change);
        s.latest = Some(change.clone());
        if apply {
            self.0.changed.send_replace(Some(change));
        }
        Ok(())
    }
}
