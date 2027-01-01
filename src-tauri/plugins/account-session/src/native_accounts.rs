//! Rust-originated iOS calls only. No WebView commands.
use super::MobileSessionBridge;
use serde::Serialize;
use serde_json::{json, Value};
use tauri::{ipc::Channel, AppHandle, Manager};

pub async fn install(app: &AppHandle, capability: &str, channel: Channel<Value>) -> Result<(), ()> {
  let bridge = app.state::<MobileSessionBridge<tauri::Wry>>();
  bridge.0.run_mobile_plugin_async::<Value>(
    "installNativeAccounts",
    json!({ "version": 1, "capability": capability, "channel": channel }),
  ).await.map(|_| ()).map_err(|_| ())
}

pub async fn deliver(app: &AppHandle, capability: &str, frame: impl Serialize) -> Result<(), ()> {
  let bridge = app.state::<MobileSessionBridge<tauri::Wry>>();
  bridge.0.run_mobile_plugin_async::<Value>(
    "deliverNativeAccounts",
    json!({ "capability": capability, "frame": frame }),
  ).await.map(|_| ()).map_err(|_| ())
}

// Do not send account identifiers, conversation IDs or message bodies to the host.
pub async fn reveal_manager_for_notification(app: &AppHandle) -> Result<(), ()> {
  let bridge = app.state::<MobileSessionBridge<tauri::Wry>>();
  bridge.0.run_mobile_plugin_async::<Value>("revealManagerForNotification", json!({}))
    .await.map(|_| ()).map_err(|_| ())
}
