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
    engine.request(serde_json::from_value(command)?).await
}
