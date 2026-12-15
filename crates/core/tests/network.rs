use anyhow::{Result, bail};
use cliport_core::{Config, Engine, Request::*};
use serde_json::Value;
use std::time::Duration;
use tokio::time::sleep;

async fn wait(app: &Engine, ready: impl Fn(&Value) -> bool) -> Result<Value> {
    for _ in 0..400 {
        let status = app.request(Status).await?;
        if ready(&status) {
            return Ok(status);
        }
        sleep(Duration::from_millis(40)).await;
    }
    bail!("condition timed out: {}", app.request(Status).await?)
}

async fn code(a: &Engine, b: &Engine) -> Result<String> {
    a.request(Pair {
        id: b.id(),
        address: Some(([127, 0, 0, 1], b.port()).into()),
    })
    .await?;
    let first = wait(a, |s| s["pending"][0]["id"] == b.id()).await?;
    let second = wait(b, |s| s["pending"][0]["id"] == a.id()).await?;
    assert_eq!(first["pending"][0]["code"], second["pending"][0]["code"]);
    Ok(first["pending"][0]["code"].as_str().unwrap().into())
}

async fn online(a: &Engine, b: &Engine) -> Result<()> {
    for (local, remote) in [(a, b), (b, a)] {
        wait(local, |s| {
            s["trusted"]
                .as_array()
                .unwrap()
                .iter()
                .any(|p| p["id"] == remote.id() && p["online"] == true)
        })
        .await?;
    }
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn pairing_sync_reconnect_and_revocation() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let config = |name: &str| Config {
        name: name.into(),
        dir: tmp.path().join(name),
        mdns: false,
        receive_files: true,
        history: name == "b",
        ..Config::default()
    };
    let a = Engine::start(config("a")).await?;
    let b = Engine::start(config("b")).await?;
    let rejected = code(&a, &b).await?;
    b.request(Reject { id: a.id() }).await?;
    wait(&a, |s| s["pending"] == serde_json::json!([])).await?;
    assert!(
        a.request(Approve {
            id: b.id(),
            code: rejected
        })
        .await
        .is_err()
    );

    let pin = code(&a, &b).await?;
    assert!(
        a.request(Approve {
            id: b.id(),
            code: "wrong".into()
        })
        .await
        .is_err()
    );
    a.request(Approve {
        id: b.id(),
        code: pin.clone(),
    })
    .await?;
    assert_eq!(
        a.request(Send {
            text: "before".into()
        })
        .await?["delivered"],
        0
    );
    assert!(b.request(Read).await?.is_null());
    b.request(Approve {
        id: a.id(),
        code: pin,
    })
    .await?;
    online(&a, &b).await?;
    for (local, other) in [(&a, &b), (&b, &a)] {
        let status = local.request(Status).await?;
        let route: std::net::SocketAddr = status["trusted"][0]["address"]
            .as_str()
            .expect("a direct pairing must retain a route without mDNS")
            .parse()?;
        let field = if route.is_ipv4() { "port" } else { "port6" };
        assert_eq!(other.request(Status).await?[field], route.port());
    }
    assert!(b.request(Read).await?.is_null());
    assert_eq!(
        a.request(Send {
            text: "你好 🍵".into()
        })
        .await?["delivered"],
        1
    );
    assert_eq!(b.request(Read).await?["text"], "你好 🍵");
    assert_eq!(b.request(Status).await?["sent"], 0);
    assert_eq!(
        b.request(Send {
            text: "reply".into()
        })
        .await?["delivered"],
        1
    );
    assert_eq!(a.request(Read).await?["text"], "reply");
    assert!(
        a.request(Send {
            text: "123456".into()
        })
        .await
        .is_err()
    );
    assert_eq!(a.request(History).await?, serde_json::json!([]));
    assert_eq!(b.request(History).await?.as_array().unwrap().len(), 2);
    b.request(ClearHistory).await?;
    b.request(Pause { paused: true }).await?;
    assert_eq!(
        a.request(Send {
            text: "paused".into()
        })
        .await?["delivered"],
        0
    );
    b.request(Pause { paused: false }).await?;
    assert_eq!(b.request(Read).await?["text"], "reply");

    let path = tmp.path().join("transfer.bin");
    let bytes: Vec<u8> = (0..(3 * 1024 * 1024 + 3)).map(|i| i as u8).collect();
    std::fs::write(&path, &bytes)?;
    assert_eq!(a.request(SendFile { path }).await?["delivered"], 1);
    let saved = b.request(Read).await?;
    assert_eq!(std::fs::read(saved["file"].as_str().unwrap())?, bytes);
    let inbox = b.request(Inbox).await?;
    assert_eq!(inbox[0]["name"], "transfer.bin");
    assert_eq!(inbox[0]["size"], bytes.len());
    assert_eq!(inbox[0]["path"], saved["file"]);

    let id = b.id();
    b.request(Pause { paused: true }).await?;
    b.close().await;
    drop(b);
    wait(&a, |s| s["trusted"][0]["online"] == false).await?;
    let b = Engine::start(config("b")).await?;
    assert_eq!(b.id(), id);
    assert!(b.paused(), "pause must survive restarts");
    b.request(Pause { paused: false }).await?;
    online(&a, &b).await?;
    assert!(b.request(Read).await?.is_null());
    b.request(Send {
        text: "reconnected".into(),
    })
    .await?;
    assert_eq!(a.request(Read).await?["text"], "reconnected");
    a.request(Revoke { id: b.id() }).await?;
    wait(&b, |s| s["trusted"][0]["online"] == false).await?;
    assert_eq!(
        b.request(Send {
            text: "after".into()
        })
        .await?["delivered"],
        0
    );
    assert_eq!(a.request(Read).await?["text"], "reconnected");
    assert_eq!(a.request(Status).await?["trusted"], serde_json::json!([]));
    a.close().await;
    b.close().await;
    Ok(())
}

async fn pair(a: &Engine, b: &Engine) -> Result<()> {
    let pin = code(a, b).await?;
    a.request(Approve {
        id: b.id(),
        code: pin.clone(),
    })
    .await?;
    b.request(Approve {
        id: a.id(),
        code: pin,
    })
    .await?;
    online(a, b).await
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn close_releases_the_profile_even_while_old_handles_exist() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let config = Config {
        dir: tmp.path().join("restart"),
        mdns: false,
        history: true,
        ..Config::default()
    };
    let old = Engine::start(config.clone()).await?;
    let id = old.id();
    assert!(Engine::start(config.clone()).await.is_err());
    old.request(Send {
        text: "keep this entry".into(),
    })
    .await?;
    old.request(Pause { paused: true }).await?;
    // A network task or mobile UI callback can still hold a clone at stop.
    let stale = old.clone();
    old.close().await;
    let current = Engine::start(config.clone()).await?;
    assert_eq!(current.id(), id);
    assert!(current.paused());
    assert!(current.request(Read).await?.is_null());
    assert!(stale.request(ClearHistory).await.is_err());
    assert!(stale.request(Pause { paused: false }).await.is_err());
    assert!(stale.request(Read).await.is_err());
    stale.close().await;
    assert!(Engine::start(config.clone()).await.is_err());
    assert_eq!(
        current.request(History).await?[0]["text"],
        "keep this entry"
    );
    current.request(Pause { paused: false }).await?;
    current.close().await;
    let reopened = Engine::start(config).await?;
    assert!(!reopened.paused());
    reopened.close().await;
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 3)]
async fn mesh_orders_independent_edits_without_leaking_to_unpaired_peers() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    let start = |name: &str| {
        Engine::start(Config {
            name: name.into(),
            dir: tmp.path().join(name),
            mdns: false,
            ..Config::default()
        })
    };
    let a = start("a").await?;
    let b = start("b").await?;
    let c = start("c").await?;
    pair(&a, &b).await?;
    pair(&c, &b).await?;
    for n in 0..8 {
        let ack = c
            .request(Send {
                text: format!("only between C and B {n}"),
            })
            .await?;
        assert_eq!(ack["delivered"], 1);
    }
    // C and A have not authorized one another. Only ordering hints may cross B.
    sleep(Duration::from_millis(250)).await;
    assert!(a.request(Read).await?.is_null());
    assert_eq!(b.request(Status).await?["sent"], 0);
    let ack = a
        .request(Send {
            text: "from A".into(),
        })
        .await?;
    assert_eq!(ack["delivered"], 1);
    assert_eq!(b.request(Read).await?["text"], "from A");
    assert_eq!(c.request(Read).await?["text"], "only between C and B 7");

    pair(&a, &c).await?;
    for n in 0..5 {
        let (first, second) = tokio::join!(
            a.request(Send {
                text: format!("concurrent A {n}")
            }),
            c.request(Send {
                text: format!("concurrent C {n}")
            }),
        );
        first?;
        second?;
        let winner = a.request(Read).await?;
        assert_eq!(winner, b.request(Read).await?);
        assert_eq!(winner, c.request(Read).await?);
        assert!(winner["text"].as_str().unwrap().ends_with(&n.to_string()));
    }
    tokio::join!(a.close(), b.close(), c.close());
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn rich_clipboard_is_opt_in_on_text_only_peers() -> Result<()> {
    use base64::{Engine as _, prelude::BASE64_STANDARD};
    let tmp = tempfile::tempdir()?;
    let start = |name: &str, text_only: bool| {
        Engine::start(Config {
            name: name.into(),
            dir: tmp.path().join(name),
            mdns: false,
            text_only,
            ..Config::default()
        })
    };
    let a = start("sender", false).await?;
    let b = start("rich", false).await?;
    let c = start("text", true).await?;
    pair(&a, &b).await?;
    pair(&a, &c).await?;
    let html = || SendHtml {
        text: "example".into(),
        html: "<i>example</i>".into(),
    };
    assert!(c.request(html()).await.is_err());
    assert_eq!(a.request(html()).await?["delivered"], 2);
    assert_eq!(b.request(Read).await?["html"], "<i>example</i>");
    assert_eq!(c.request(Read).await?["text"], "example");
    assert!(c.request(Read).await?["html"].is_null());
    let image =
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../apps/flutter/assets/mark.png");
    assert_eq!(
        a.request(SendImage {
            path: image.clone()
        })
        .await?["delivered"],
        1
    );
    assert_eq!(b.request(Read).await?["mime"], "image/png");
    let revision = b.request(Status).await?["revision"]
        .as_str()
        .unwrap()
        .to_owned();
    let reply = b
        .request(ReadImage {
            revision: revision.clone(),
        })
        .await?;
    assert_eq!(
        BASE64_STANDARD.decode(reply.as_str().unwrap())?,
        std::fs::read(image)?
    );
    assert_eq!(c.request(Read).await?["text"], "example");
    a.request(Send {
        text: "newer".into(),
    })
    .await?;
    assert!(b.request(ReadImage { revision }).await.is_err());
    tokio::join!(a.close(), b.close(), c.close());
    Ok(())
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn queued_work_cannot_cross_a_pairing_pause_or_newer_edit() -> Result<()> {
    use cliport_core::Content;
    let tmp = tempfile::tempdir()?;
    let start = |name: &str| {
        Engine::start(Config {
            dir: tmp.path().join(name),
            mdns: false,
            receive_files: true,
            ..Config::default()
        })
    };
    let a = start("a").await?;
    let b = start("b").await?;
    let c = start("c").await?;
    pair(&a, &b).await?;
    let file = tmp.path().join("queued.txt");
    std::fs::write(&file, "visible only to b")?;
    // Delay polling the future deterministically instead of racing disk reads.
    let queue = || a.publish(Content::File(file.clone()), false);
    let earlier = queue();
    pair(&a, &c).await?;
    assert_eq!(earlier.await?, 1);
    assert_eq!(b.request(Inbox).await?.as_array().unwrap().len(), 1);
    assert!(c.request(Read).await?.is_null());
    let interrupted = queue();
    a.request(Pause { paused: true }).await?;
    let while_paused = queue();
    a.request(Pause { paused: false }).await?;
    assert!(interrupted.await.is_err());
    assert!(while_paused.await.is_err());
    let stale = queue();
    a.request(Send {
        text: "newer text".into(),
    })
    .await?;
    assert!(stale.await.is_err());
    for app in [&a, &b, &c] {
        assert_eq!(app.request(Read).await?["text"], "newer text");
    }
    assert_eq!(b.request(Inbox).await?.as_array().unwrap().len(), 1);
    assert_eq!(c.request(Inbox).await?, serde_json::json!([]));
    tokio::join!(a.close(), b.close(), c.close());
    Ok(())
}

#[tokio::test]
async fn default_network_scope_and_relay_url_constraints() -> Result<()> {
    let tmp = tempfile::tempdir()?;
    for (index, url) in [
        "http://relay.example.org/",
        "https://user@relay.example.org/",
        "https://relay.example.org/redirect",
        "https://relay.example.org/?key=example",
        "https://relay.example.org/#fragment",
    ]
    .iter()
    .enumerate()
    {
        let config = Config {
            dir: tmp.path().join(format!("invalid-{index}")),
            mdns: false,
            relay: Some(url.to_string()),
            ..Config::default()
        };
        assert!(Engine::start(config).await.is_err());
    }
    let app = Engine::start(Config {
        dir: tmp.path().join("local"),
        mdns: false,
        ..Config::default()
    })
    .await?;
    assert!(app.request(Status).await?["relay"].is_null());
    assert_eq!(app.request(Status).await?["relay_connected"], false);
    let id = iroh::SecretKey::generate().public().to_string();
    for addr in ["203.0.113.1:1234", "[2001:db8::10]:1234", "127.0.0.1:0"] {
        assert!(
            app.request(Pair {
                id: id.clone(),
                address: Some(addr.parse()?)
            })
            .await
            .is_err()
        );
    }
    app.close().await;
    Ok(())
}
