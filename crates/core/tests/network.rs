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
    wait(a, |s| s["trusted"][0]["online"] == true).await?;
    wait(b, |s| s["trusted"][0]["online"] == true).await?;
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

    let id = b.id();
    b.close().await;
    drop(b);
    wait(&a, |s| s["trusted"][0]["online"] == false).await?;
    let b = Engine::start(config("b")).await?;
    assert_eq!(b.id(), id);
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
