use anyhow::{Context, Result};
use cliport_core::{Engine, Request};
use serde_json::{Value, json};
use std::sync::OnceLock;
use tokio::{runtime::Runtime, sync::Mutex};

static RUNTIME: OnceLock<Runtime> = OnceLock::new();
static ENGINE: Mutex<Option<Engine>> = Mutex::const_new(None);

/// FRB executes this on a worker. The OHOS wrapper dispatches via napi_async_work.
pub fn invoke(payload: String) -> String {
    let rt = RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .expect("Tokio runtime")
    });
    match rt.block_on(dispatch(payload)) {
        Ok(value) => json!({"result":value}).to_string(),
        Err(err) => json!({"error":err.to_string()}).to_string(),
    }
}

async fn dispatch(payload: String) -> Result<Value> {
    let command: Value = serde_json::from_str(&payload)?;
    let mut slot = ENGINE.lock().await;
    if command["op"] == "start" {
        if slot.is_none() {
            *slot = Some(Engine::start(serde_json::from_value(command["config"].clone())?).await?);
        }
        return slot.as_ref().unwrap().request(Request::Status).await;
    }
    if command["op"] == "stop" {
        if let Some(engine) = slot.take() {
            engine.close().await;
        }
        return Ok(json!({"ok":true}));
    }
    let engine = slot.as_ref().context("engine not started")?.clone();
    drop(slot);
    if command["op"] == "network_changed" {
        engine.network_changed().await;
        return Ok(json!({"ok":true}));
    }
    if command["op"] == "wait_for_change" {
        // Subscribe before reading so a delivery during the handoff from the
        // UI to the system service is never lost. Never hold ENGINE while idle.
        let mut changes = engine.subscribe();
        let mut connections = engine.subscribe_connections();
        let online = command["online"].as_u64();
        let status = engine.request(Request::Status).await?;
        let unchanged = online.is_none_or(|n| n == *connections.borrow() as u64);
        if unchanged
            && status["revision"] == command["revision"]
            && status["paused"] == command["paused"]
        {
            tokio::select! {
                _ = changes.changed() => {}
                _ = connections.changed(), if online.is_some() => {}
                _ = engine.stopped() => {}
                _ = tokio::time::sleep(std::time::Duration::from_secs(20)) => {}
            }
            return engine.request(Request::Status).await;
        }
        return Ok(status);
    }
    engine.request(serde_json::from_value(command)?).await
}
