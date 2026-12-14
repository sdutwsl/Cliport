//! Loopback control for a detached daemon. Both sides prove knowledge of a
//! per-run key before the client sends any clipboard data. No HTTP listener.
use super::{Engine, Request};
use anyhow::{Context, Result, ensure};
use serde_json::{Value, json};
use std::{net::Ipv4Addr, path::Path, sync::Arc, time::Duration};
use tokio::{
    io::{AsyncReadExt, AsyncWriteExt},
    net::{TcpListener, TcpStream},
    sync::Semaphore,
    time::timeout,
};

// Allow a 12 MiB PNG plus base64 and the JSON envelope in a response.
const MAX_JSON: usize = 17 * 1024 * 1024;
const AUTH: Duration = Duration::from_secs(3);
const RESPONSE: Duration = Duration::from_secs(330);

async fn packet(socket: &mut TcpStream) -> Result<Vec<u8>> {
    let n = socket.read_u32().await? as usize;
    ensure!(n <= MAX_JSON, "control packet too large");
    let mut bytes = vec![0; n];
    socket.read_exact(&mut bytes).await?;
    Ok(bytes)
}

async fn send(socket: &mut TcpStream, bytes: Vec<u8>) -> Result<()> {
    ensure!(bytes.len() <= MAX_JSON, "control packet too large");
    socket.write_u32(bytes.len() as u32).await?;
    socket.write_all(&bytes).await?;
    Ok(())
}

async fn authenticate(socket: &mut TcpStream, key: &[u8; 32], server: bool) -> Result<()> {
    let nonce = getrandom::u64()?.to_be_bytes();
    socket.write_all(&nonce).await?;
    let mut theirs = [0; 8];
    socket.read_exact(&mut theirs).await?;
    let proof = |role: bool, first: [u8; 8], second: [u8; 8]| {
        let mut h = blake3::Hasher::new_keyed(key);
        h.update(&[role as u8])
            .update(&first)
            .update(&second)
            .finalize()
    };
    socket
        .write_all(proof(server, nonce, theirs).as_bytes())
        .await?;
    let mut received = [0; 32];
    socket.read_exact(&mut received).await?;
    ensure!(
        proof(!server, theirs, nonce) == received,
        "local authentication failed"
    );
    Ok(())
}

async fn serve_one(engine: Engine, mut socket: TcpStream, key: [u8; 32]) -> Result<()> {
    let command = timeout(AUTH, async {
        authenticate(&mut socket, &key, true).await?;
        Ok::<Request, anyhow::Error>(serde_json::from_slice(&packet(&mut socket).await?)?)
    })
    .await??;
    let stopping = matches!(command, Request::Stop);
    let reply = if stopping {
        json!({"result":{"ok":true}})
    } else {
        match engine.request(command).await {
            Ok(value) => json!({"result":value}),
            Err(err) => json!({"error":err.to_string()}),
        }
    };
    send(&mut socket, serde_json::to_vec(&reply)?).await?;
    socket.shutdown().await?;
    if stopping {
        engine.request(Request::Stop).await?;
    }
    Ok(())
}

pub async fn serve(engine: Engine) -> Result<()> {
    let socket = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
    let mut key = [0u8; 32];
    getrandom::fill(&mut key)?;
    let dir = &engine.0.config.dir;
    let path = dir.join("control");
    let mut info = tempfile::NamedTempFile::new_in(dir)?;
    std::io::Write::write_all(
        &mut info,
        format!("{} {}", socket.local_addr()?.port(), hex::encode(key)).as_bytes(),
    )?;
    info.persist(&path)?;
    let sessions = Arc::new(Semaphore::new(24));
    loop {
        tokio::select! {
            _ = engine.stopped() => break,
            next = socket.accept() => {
                let (stream,_) = next?;
                let Ok(permit) = sessions.clone().try_acquire_owned() else { continue; };
                let app = engine.clone();
                tokio::spawn(async move {
                    let _permit = permit;
                    let _ = timeout(RESPONSE, serve_one(app,stream,key)).await;
                });
            }
        }
    }
    let _ = std::fs::remove_file(path);
    Ok(())
}

pub async fn call(dir: &Path, command: &Request) -> Result<Value> {
    let info = std::fs::read_to_string(dir.join("control"))
        .context("daemon unavailable. Start cliport daemon")?;
    let (port, key) = info.split_once(' ').context("invalid control file")?;
    let mut secret = [0; 32];
    hex::decode_to_slice(key, &mut secret)?;
    let mut stream = TcpStream::connect((Ipv4Addr::LOCALHOST, port.parse::<u16>()?)).await?;
    timeout(AUTH, authenticate(&mut stream, &secret, false)).await??;
    send(&mut stream, serde_json::to_vec(command)?).await?;
    let response: Value = serde_json::from_slice(&timeout(RESPONSE, packet(&mut stream)).await??)?;
    if let Some(error) = response["error"].as_str() {
        anyhow::bail!("{error}");
    }
    response
        .get("result")
        .cloned()
        .context("missing control response")
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn sockets() -> Result<(TcpStream, TcpStream)> {
        let listener = TcpListener::bind((Ipv4Addr::LOCALHOST, 0)).await?;
        let (client, (server, _)) = tokio::try_join!(
            TcpStream::connect(listener.local_addr()?),
            listener.accept()
        )?;
        Ok((client, server))
    }

    #[tokio::test]
    async fn both_sides_verify_the_daemon_key_and_opposite_roles() -> Result<()> {
        for (other, server_role, valid) in [
            ([1; 32], true, true),
            ([2; 32], true, false),
            ([1; 32], false, false),
        ] {
            let (mut client, mut server) = sockets().await?;
            let (a, b) = tokio::join!(
                authenticate(&mut client, &[1; 32], false),
                authenticate(&mut server, &other, server_role)
            );
            assert_eq!(a.is_ok(), valid);
            assert_eq!(b.is_ok(), valid);
        }
        Ok(())
    }

    #[tokio::test]
    async fn oversized_control_frame_rejected_before_reading_body() -> Result<()> {
        let (mut client, mut server) = sockets().await?;
        client.write_u32((MAX_JSON + 1) as u32).await?;
        assert!(timeout(AUTH, packet(&mut server)).await?.is_err());
        Ok(())
    }
}
