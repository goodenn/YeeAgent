//! A single read-only subscription. Never pass a ManagerSnapshot to the plugin.
use super::{normalize_uuid, AccountKey, AuthState, InnerState, ProviderId, SessionManager};
use crate::platform::mobile::native_accounts as transport;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tauri::{ipc::{Channel, InvokeResponseBody}, AppHandle};
use tokio::{task::JoinHandle, time::{timeout, timeout_at, Instant}};
use uuid::Uuid;

const DELIVERY_TIMEOUT: Duration = Duration::from_secs(10);
const HEARTBEAT: Duration = Duration::from_secs(25);

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "camelCase")]
enum Operation {
  Subscribe,
  Cancel,
  Close,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Request {
  version: u8,
  capability: String,
  generation: u64,
  request_id: String,
  kind: Operation,
}

#[derive(Serialize, PartialEq)]
#[serde(rename_all = "camelCase")]
struct Summary {
  provider_id: String,
  uuid: String,
  auth_state: AuthState,
  paused: bool,
  active: bool,
}

impl InnerState {
  pub(super) fn invalidate_native_accounts(&self) {
    self.native_account_changes.send_modify(|version| *version += 1);
  }

  // AccountStorage::error() records open failures, not errors returned by save().
  pub(super) fn record_native_write(&mut self, failed: bool) {
    if self.native_write_failed != failed {
      self.native_write_failed = failed;
      self.invalidate_native_accounts();
    }
  }
}

// Do not copy alias, URLs, errors or any other free-form text from the store.
fn project(state: &InnerState) -> Result<Vec<Summary>, &'static str> {
  if state.native_write_failed || state.storage.error().is_some() {
    return Err("storage");
  }
  state.store.accounts.iter().map(|record| {
    let provider = &record.provider_id;
    if ProviderId::parse(provider.as_str()).as_ref() != Some(provider) {
      return Err("invalidData");
    }
    let key = AccountKey {
      provider_id: provider.clone(),
      uuid: normalize_uuid(&record.uuid).ok_or("invalidData")?,
    };
    Ok(Summary {
      provider_id: provider.as_str().to_owned(),
      uuid: key.uuid.clone(),
      auth_state: record.auth_state,
      paused: state.paused_profiles.contains(&key),
      active: state.active_slot.as_ref().is_some_and(|s| s.committed && s.account_key == key),
    })
  }).collect()
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct Frame<'a> {
  version: u8,
  generation: u64,
  request_id: &'a str,
  state_version: u64,
  kind: &'static str,
  accounts: &'a [Summary],
  #[serde(skip_serializing_if = "Option::is_none")]
  error: Option<&'static str>,
}

struct Connection {
  app: AppHandle,
  generation: u64,
  request_id: String,
  worker: Option<JoinHandle<()>>,
}

impl Connection {
  fn accept(&mut self, request: &Request) -> bool {
    // A cancel that overtakes subscribe is also a tombstone. Never resurrect it.
    if request.generation < self.generation || (request.generation == self.generation
      && (request.request_id != self.request_id || request.kind == Operation::Subscribe)) {
      return false;
    }
    self.generation = request.generation;
    self.request_id.clone_from(&request.request_id);
    if let Some(worker) = self.worker.take() {
      worker.abort();
    }
    true
  }
}

impl Drop for Connection {
  fn drop(&mut self) {
    if let Some(worker) = self.worker.take() {
      worker.abort();
    }
  }
}

impl SessionManager {
  pub(crate) async fn install_native_accounts(self: Arc<Self>, app: AppHandle) {
    let connection = Arc::new(Mutex::new(Some(Connection {
      app: app.clone(), generation: 0, request_id: String::new(), worker: None,
    })));
    let gate = Arc::clone(&connection);
    let capability = Uuid::new_v4().to_string();
    let expected = capability.clone();
    let mgr = Arc::downgrade(&self);
    // Swift can send on the main thread, outside any Tokio context.
    let runtime = tokio::runtime::Handle::current();
    let channel = Channel::new(move |body| {
      let InvokeResponseBody::Json(raw) = body else { return Ok(()) };
      let Ok(request) = serde_json::from_str::<Request>(&raw) else { return Ok(()) };
      if request.version != 1 || request.capability != expected || request.generation == 0
        || normalize_uuid(&request.request_id).as_ref() != Some(&request.request_id) {
        return Ok(());
      }
      let Ok(mut guard) = gate.lock() else { return Ok(()) };
      let Some(session) = guard.as_mut() else { return Ok(()) };
      if !session.accept(&request) { return Ok(()); }
      match request.kind {
        Operation::Subscribe => {
          if let Some(manager) = mgr.upgrade() {
            session.worker = Some(runtime.spawn(manager.publish_accounts(session.app.clone(), request)));
          }
        }
        Operation::Cancel => (),
        Operation::Close => {
          *guard = None;
          if let Some(manager) = mgr.upgrade() { manager.native_install_retry.notify_one(); }
        }
      }
      Ok(())
    });
    // Retry the same registration after a lost acknowledgement. Never allocate
    // a second authority/channel or invalidate a late but successful install.
    let mut first_failure = true;
    loop {
      if !connection.lock().is_ok_and(|gate| gate.is_some()) { return; }
      let install = transport::install(&app, &capability, channel.clone());
      if matches!(timeout(DELIVERY_TIMEOUT, install).await, Ok(Ok(()))) { return; }
      eprintln!("native accounts: installation failed");
      if first_failure {
        first_failure = false;
        tokio::time::sleep(Duration::from_secs(1)).await;
      } else {
        self.native_install_retry.notified().await;
      }
    }
  }

  async fn publish_accounts(self: Arc<Self>, app: AppHandle, request: Request) {
    let mut changes = self.inner.lock().await.native_account_changes.subscribe();
    let mut previous = None;
    let mut deadline = Instant::now() + HEARTBEAT;
    loop {
      // Subscribe first; read version and projection under one lock. Coalesce
      // invalidations while Swift acknowledges delivery, not the initial reply.
      let (state_version, result) = {
        let state = self.inner.lock().await;
        let version = *changes.borrow_and_update();
        (version, project(&state))
      };
      let error = result.as_ref().err().copied();
      let accounts = result.unwrap_or_default();
      // A lost delivery can also lose its error response. Renew a bounded lease
      // on idle streams so Swift can release a dead subscription independently.
      let changed = error.is_some() || previous.as_ref() != Some(&accounts);
      if changed || Instant::now() >= deadline {
        let kind = if error.is_some() {
          "failed"
        } else if previous.is_none() {
          "initial"
        } else if changed {
          "changed"
        } else {
          "heartbeat"
        };
        let frame = Frame {
          version: 1, generation: request.generation, request_id: &request.request_id,
          state_version, kind, accounts: if changed { &accounts } else { &[] }, error,
        };
        let delivery = transport::deliver(&app, &request.capability, frame);
        if !matches!(timeout(DELIVERY_TIMEOUT, delivery).await, Ok(Ok(()))) || error.is_some() {
          return;
        }
        previous = Some(accounts);
        deadline = Instant::now() + HEARTBEAT;
      }
      if matches!(timeout_at(deadline, changes.changed()).await, Ok(Err(_))) { return; }
    }
  }
}
