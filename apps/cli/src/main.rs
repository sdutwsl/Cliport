use anyhow::{Context, Result, ensure};
use clap::{Parser, Subcommand};
use cliport_core::{Config, Engine, Request, ipc};
use directories::ProjectDirs;
use std::{io::Read, net::SocketAddr, path::PathBuf, sync::Arc};
use tokio::sync::Notify;
use tracing_subscriber::EnvFilter;

#[derive(Parser)]
#[command(
    version,
    about = "Pair devices and sync clipboard content over encrypted QUIC"
)]
struct Cli {
    /// Independent profile directory (must be private).
    #[arg(long, global = true, env = "CLIPORT_DATA_DIR")]
    data_dir: Option<PathBuf>,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Keep the native clipboard and authenticated local control server running.
    Daemon {
        /// Recover from unexpected exits. A normal stop is always final.
        #[arg(long)]
        supervise: bool,
        #[arg(long, env = "CLIPORT_NAME")]
        name: Option<String>,
        /// UDP port, zero picks an available port.
        #[arg(long, default_value_t = 0)]
        port: u16,
        /// In-memory clipboard, useful over SSH or for tests.
        #[arg(long)]
        headless: bool,
        #[arg(long)]
        no_mdns: bool,
        /// Optional shared Iroh relay URL. Public discovery is never enabled.
        #[arg(long, env = "CLIPORT_RELAY")]
        relay: Option<String>,
        /// Persist up to 50 recent non-sensitive text items.
        #[arg(long)]
        history: bool,
        /// Accept files in the profile inbox.
        #[arg(long, conflicts_with = "text_only")]
        receive_files: bool,
        /// Automatically share a single file copied in the file manager.
        #[arg(long, conflicts_with = "text_only")]
        share_files: bool,
        #[arg(long)]
        text_only: bool,
    },
    /// Show this identity, discovery results, trust and pending verification codes.
    Status,
    /// Request pairing by full key. Both devices must then approve the displayed code.
    Pair {
        id: String,
        #[arg(long)]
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
    Pause,
    Resume,
    /// Read text from stdin, copy locally and send to connected peers.
    Send,
    /// Copy a PNG and send it to the image clipboard on connected peers.
    SendImage {
        path: PathBuf,
    },
    /// List the 100 most recent verified files in the private inbox.
    Inbox,
    /// Stream a single file to connected peers who opted in.
    SendFile {
        path: PathBuf,
    },
    /// Print the latest sync event, if any. Does not inspect existing OS clipboard data.
    Read,
    History,
    ClearHistory,
    Stop,
    /// Read one local JSON command from stdin (used by the Flutter client).
    #[command(hide = true)]
    Rpc,
}

fn input(limit: usize) -> Result<String> {
    let mut text = String::new();
    std::io::stdin()
        .take((limit + 1) as u64)
        .read_to_string(&mut text)?;
    ensure!(text.len() <= limit, "input too large");
    Ok(text)
}

/// Wait on the child rather than polling its status. Only retry an instance
/// which actually opened its own control socket. In particular, launching a
/// second UI cannot leave a second supervisor waiting to take over the profile.
fn supervise(dir: &std::path::Path) -> Result<()> {
    use std::time::{Duration, Instant};
    let mut command = std::process::Command::new(std::env::current_exe()?);
    command.args(
        std::env::args_os()
            .skip(1)
            .filter(|arg| arg != "--supervise"),
    );
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        command.creation_flags(0x08000000); // CREATE_NO_WINDOW
    }
    let control = dir.join("control");
    let mut failures = 0;
    loop {
        let previous = std::fs::read(&control).ok();
        let started = Instant::now();
        let status = command.status()?;
        if status.success() {
            return Ok(());
        }
        if started.elapsed() >= Duration::from_secs(60) {
            failures = 0;
        }
        let current = std::fs::read(&control).ok();
        ensure!(
            current.is_some() && current != previous && failures < 4,
            "daemon exited ({status})"
        );
        let delay = 1 << failures;
        tracing::warn!(%status, delay, "daemon exited unexpectedly, restarting");
        std::thread::sleep(Duration::from_secs(delay));
        if std::fs::read(&control).ok() != current {
            return Ok(());
        }
        failures += 1;
    }
}

#[tokio::main(worker_threads = 3)]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .with_env_filter(
            EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| EnvFilter::new("cliport=info,cliport_core=info")),
        )
        .init();
    let cli = Cli::parse();
    let dir = cli
        .data_dir
        .or_else(|| {
            ProjectDirs::from("dev", "sdutwsl", "Cliport").map(|p| p.data_local_dir().to_owned())
        })
        .context("cannot locate data directory")?;
    let request = match cli.command {
        Command::Daemon {
            supervise: restart,
            name,
            port,
            headless,
            no_mdns,
            relay,
            history,
            receive_files,
            share_files,
            text_only,
        } => {
            if restart {
                return supervise(&dir);
            }
            let name = name
                .or_else(|| std::env::var("HOSTNAME").ok())
                .or_else(|| std::env::var("COMPUTERNAME").ok())
                .unwrap_or_else(|| format!("Cliport · {}", std::env::consts::OS));
            let engine = Engine::start(Config {
                dir,
                name,
                port,
                mdns: !no_mdns,
                relay,
                history,
                receive_files,
                share_files,
                text_only,
                headless,
                ..Config::default()
            })
            .await?;
            let ready = Arc::new(Notify::new());
            // A client may pair and copy as soon as the control socket opens.
            // Establish the native baseline first so that copy is not lost.
            let control = async {
                if !headless {
                    ready.notified().await;
                }
                tracing::info!(id=%engine.id(),port=engine.port(),"Cliport started");
                ipc::serve(engine.clone()).await
            };
            let result = tokio::select! {
                r = control => r,
                r = cliport_desktop::run(engine.clone(),share_files,text_only,ready.clone()), if !headless => r,
                r = tokio::signal::ctrl_c() => r.map_err(Into::into),
            };
            engine.close().await;
            return result;
        }
        Command::Status => Request::Status,
        Command::Pair { id, address } => Request::Pair { id, address },
        Command::Approve { id, code } => Request::Approve { id, code },
        Command::Reject { id } => Request::Reject { id },
        Command::Revoke { id } => Request::Revoke { id },
        Command::Pause => Request::Pause { paused: true },
        Command::Resume => Request::Pause { paused: false },
        Command::Send => Request::Send {
            text: input(cliport_protocol::MAX_TEXT)?,
        },
        Command::Inbox => Request::Inbox,
        Command::SendImage { path } => Request::SendImage {
            path: std::path::absolute(path)?,
        },
        Command::SendFile { path } => Request::SendFile {
            path: std::path::absolute(path)?,
        },
        Command::Read => Request::Read,
        Command::History => Request::History,
        Command::ClearHistory => Request::ClearHistory,
        Command::Stop => Request::Stop,
        Command::Rpc => serde_json::from_str(&input(8 * 1024 * 1024)?)?,
    };
    println!(
        "{}",
        serde_json::to_string_pretty(&ipc::call(&dir, &request).await?)?
    );
    Ok(())
}
