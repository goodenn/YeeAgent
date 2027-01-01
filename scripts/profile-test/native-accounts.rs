//! Test harness for native-accounts.py. No WebView, network, real store or account.
extern crate self as tauri;
use serde_json::{json, Value};
use std::{collections::HashSet, sync::{Arc, OnceLock}, time::Duration};
use std::sync::atomic::{AtomicUsize, AtomicBool, Ordering::SeqCst};
use tokio::sync::{mpsc, watch, Mutex};

type QuotaDetail = Value;
type CueAgentProfile = Value;
include!("model.rs");
mod native_accounts;

trait Emitter {
  fn emit_to(&self, window: &str, event: &str, target: &notifications::NotificationClickTarget) -> Result<(), ()>;
}
mod notifications {
  use super::*;
  use std::{collections::HashMap, sync::atomic::{AtomicI32, Ordering}};
  include!("routes.rs");

  mod session_manager { pub use super::NotificationClickTarget; }
  mod platform { pub mod mobile { pub mod native_accounts {
    use super::super::super::AppHandle;
    pub async fn reveal_manager_for_notification(app: &AppHandle) -> Result<(), ()> {
      app.0.send("reveal".into()).unwrap();
      Ok(())
    }
  }}}
  struct AppHandle(mpsc::UnboundedSender<String>);
  impl crate::Emitter for AppHandle {
    fn emit_to(&self, window: &str, event: &str, target: &NotificationClickTarget) -> Result<(), ()> {
      assert_eq!((window, event), ("manager", "notification-open-target"));
      self.0.send(target.kind.clone()).unwrap();
      Ok(())
    }
  }
  impl AppHandle {
    fn path(&self) -> &Self { self }
    fn app_cache_dir(&self) -> Result<std::path::PathBuf, ()> { Ok("fixture-cache".into()) }
  }
  struct SessionManager {
    inner: Mutex<State>, notification_seq: AtomicI32,
    notification_targets: std::sync::Mutex<HashMap<i32, NotificationClickTarget>>,
  }
  struct State { store: Routes }
  struct Group { id: String }
  struct Agent(AccountKey);
  impl Agent { fn account_key(&self) -> AccountKey { self.0.clone() } }
  struct Chat { provider_id: Option<ProviderId>, account_uuid: String }
  struct Routes { accounts: Vec<AccountKey>, group_chats: Vec<Group>, external_agents: Vec<Agent>, cue_direct_chats: Vec<Chat> }
  fn base_account_key(key: &AccountKey) -> AccountKey { key.clone() }

  #[test]
  fn cold_routes_only_restore_existing_targets_once() {
    let account = AccountKey { provider_id: ProviderId::dot(), uuid: KEY.into() };
    let manager = SessionManager {
      inner: Mutex::new(State { store: Routes { accounts: vec![account],
        group_chats: vec![Group { id: ID.into() }], external_agents: vec![], cue_direct_chats: vec![] } }),
      notification_seq: AtomicI32::new(100), notification_targets: Default::default(),
    };
    let direct = |id: &str| NotificationClickTarget { kind: "direct".into(), provider_id: Some("dot".into()),
      account_uuid: Some(id.into()), group_id: None };
    let group = NotificationClickTarget { kind: "group".into(), group_id: Some(ID.into()),
      provider_id: None, account_uuid: None };
    let routes = HashMap::from([(101, direct(KEY)), (102, group), (103, direct("removed"))]);
    let app = AppHandle(mpsc::unbounded_channel().0);
    SessionManager::save_notification_routes(&app, &routes).unwrap();
    let saved = std::fs::read_to_string("fixture-cache/notification-routes.json").unwrap();
    assert!(!saved.contains(KEY) && !saved.contains(ID) && !saved.contains("removed"));
    manager.restore_notification_routes(&app);
    assert!(manager.notification_seq.load(SeqCst) > 103);
    assert_eq!(manager.take_notification_target(101).unwrap().account_uuid.as_deref(), Some(KEY));
    assert_eq!(manager.take_notification_target(102).unwrap().group_id.as_deref(), Some(ID));
    assert!(manager.take_notification_target(101).is_none());
    assert!(manager.take_notification_target(103).is_none());
  }

  #[test]
  fn notification_reveals_first_then_waits_for_manager() {
    tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap().block_on(async {
      let (send, pending) = mpsc::unbounded_channel();
      let (painted, ready) = watch::channel(false);
      let (out, mut log) = mpsc::unbounded_channel();
      let task = tokio::spawn(deliver_manager_notifications(AppHandle(out), pending, ready));
      for kind in ["direct", "group"] {
        send.send(Some(NotificationClickTarget { kind: kind.into(), provider_id: None,
          account_uuid: None, group_id: None })).unwrap();
      }
      drop(send);
      assert_eq!(log.recv().await.as_deref(), Some("reveal"));
      assert!(log.try_recv().is_err());
      painted.send_replace(true);
      task.await.unwrap();
      for expected in ["direct", "reveal", "group"] {
        assert_eq!(log.try_recv().unwrap(), expected);
      }
    });
  }
}

struct SessionManager { inner: Mutex<InnerState>, native_install_retry: tokio::sync::Notify }
struct InnerState {
  native_account_changes: watch::Sender<u64>,
  native_write_failed: bool,
  storage: Storage,
  store: Store,
  paused_profiles: HashSet<AccountKey>,
  active_slot: Option<Slot>,
}
struct Storage(Option<String>);
impl Storage { fn error(&self) -> Option<&str> { self.0.as_deref() } }
struct Store { accounts: Vec<AccountRecord> }
struct Slot { committed: bool, account_key: AccountKey }

mod ipc {
  pub enum InvokeResponseBody { Json(String), Raw }
  #[derive(Clone)]
  pub struct Channel<T>(pub std::sync::Arc<dyn Fn(InvokeResponseBody) -> Result<(), ()> + Send + Sync>, std::marker::PhantomData<T>);
  impl<T> Channel<T> {
    pub fn new(f: impl Fn(InvokeResponseBody) -> Result<(), ()> + Send + Sync + 'static) -> Self {
      Self(std::sync::Arc::new(f), std::marker::PhantomData)
    }
  }
}

#[derive(Clone)]
struct AppHandle {
  installed: Arc<OnceLock<(String, ipc::Channel<Value>)>>,
  attempts: Arc<AtomicUsize>,
  stall: Arc<AtomicBool>,
  frames: mpsc::UnboundedSender<Value>,
}
mod platform { pub mod mobile { pub mod native_accounts {
  use crate::*;
  pub async fn install(app: &AppHandle, cap: &str, channel: ipc::Channel<Value>) -> Result<(), ()> {
    let attempt = app.attempts.fetch_add(1, SeqCst);
    if attempt == 0 {
      app.installed.set((cap.to_owned(), channel)).map_err(|_| ())?;
      return std::future::pending().await; // installed, but ack lost
    }
    let (original, original_ch) = app.installed.get().unwrap();
    assert_eq!(original, cap);
    assert!(Arc::ptr_eq(&original_ch.0, &channel.0));
    if attempt == 1 { Err(()) } else { Ok(()) }
  }
  pub async fn deliver(app: &AppHandle, cap: &str, frame: impl Serialize) -> Result<(), ()> {
    assert_eq!(cap, app.installed.get().unwrap().0);
    if app.stall.load(SeqCst) { return std::future::pending().await; }
    app.frames.send(json!(frame)).unwrap();
    Ok(())
  }
}}}

const ID: &str = "10000000-0000-4000-8000-000000000001";
const KEY: &str = "abcdef00-0000-4000-8000-000000000002";

async fn receive(rx: &mut mpsc::UnboundedReceiver<Value>) -> Value {
  tokio::time::timeout(Duration::from_secs(2), rx.recv()).await.unwrap().unwrap()
}

#[test]
fn native_subscription() {
  tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap().block_on(async {
    let (frames, mut rx) = mpsc::unbounded_channel();
    tokio::time::pause();
    let app = AppHandle {
      installed: Arc::default(), frames, attempts: Arc::default(), stall: Arc::default(),
    };
    let changes = watch::channel(1).0;
    let record = serde_json::from_value(json!({
      "providerId":"dot", "uuid":KEY.to_uppercase(), "createdAtMs":1, "alias":"Cookie: private",
      "proxyUrl":"http://user:secret@invalid", "avatarUrl":"https://invalid/?token=secret",
      "accountEmail":"private@invalid", "quotaText":"Bearer private", "authState":"logged_out"
    })).unwrap();
    let mgr = Arc::new(SessionManager { native_install_retry: Default::default(), inner: Mutex::new(InnerState {
      native_write_failed: false,
      native_account_changes: changes.clone(), storage: Storage(None), store: Store { accounts: vec![record] },
      paused_profiles: HashSet::new(), active_slot: None,
    }) });
    let installing = tokio::spawn(mgr.clone().install_native_accounts(app.clone()));
    tokio::time::sleep(Duration::from_secs(12)).await;
    assert_eq!(app.attempts.load(SeqCst), 2);
    mgr.native_install_retry.notify_one();
    installing.await.unwrap();
    assert_eq!(app.attempts.load(SeqCst), 3);
    let (cap, channel) = app.installed.get().unwrap();
    let send = |v: Value| (channel.0)(ipc::InvokeResponseBody::Json(v.to_string())).unwrap();
    let req = |kind: &str, generation: u64| json!({"version":1,"kind":kind,"capability":cap,
      "requestId":ID,"generation":generation});
    (channel.0)(ipc::InvokeResponseBody::Raw).unwrap();
    for (field, value) in [("version", json!(2)), ("capability", json!("wrong")),
      ("kind", json!("switchAccount")), ("url", json!("private")), ("requestId", json!("private"))] {
      let mut bad = req("subscribe", 99);
      bad[field] = value;
      send(bad);
    }
    send(req("cancel", 1));
    send(req("subscribe", 1));
    tokio::task::yield_now().await;
    assert_eq!(changes.receiver_count(), 0);
    assert!(rx.try_recv().is_err());
    send(req("subscribe", 2));
    let mut expected = json!({"version":1,"generation":2,"requestId":ID,"kind":"initial","stateVersion":1,
      "accounts":[{"providerId":"dot","uuid":KEY,"paused":false,"active":false,"authState":"logged_out"}]});
    assert_eq!(receive(&mut rx).await, expected);
    send(req("subscribe", 2));
    send(req("cancel", 1));
    let mut wrong_id = req("cancel", 2);
    wrong_id["requestId"] = json!(KEY);
    send(wrong_id);
    changes.send_modify(|v| *v += 1);
    tokio::task::yield_now().await;
    assert!(rx.try_recv().is_err());
    assert_eq!(changes.receiver_count(), 1);
    {
      let mut state = mgr.inner.lock().await;
      let key = AccountKey { provider_id: ProviderId::dot(), uuid: KEY.into() };
      state.paused_profiles.insert(key.clone());
      state.active_slot = Some(Slot { committed: true, account_key: key });
      state.invalidate_native_accounts();
    }
    expected["kind"] = json!("changed");
    expected["stateVersion"] = json!(3);
    expected["accounts"][0]["paused"] = json!(true);
    expected["accounts"][0]["active"] = json!(true);
    assert_eq!(receive(&mut rx).await, expected);
    tokio::time::advance(Duration::from_secs(26)).await;
    let heartbeat = receive(&mut rx).await;
    assert_eq!(heartbeat["kind"], "heartbeat");
    assert_eq!(heartbeat["accounts"], json!([]));
    assert_eq!(heartbeat["stateVersion"], 3);
    send(req("cancel", 2));
    send(req("subscribe", 2));
    tokio::task::yield_now().await;
    assert_eq!(changes.receiver_count(), 0);
    let mut state = mgr.inner.lock().await;
    send(req("subscribe", 3));
    tokio::task::yield_now().await;
    send(req("cancel", 3)); // request still waiting on the manager lock
    state.storage.0 = Some("Cookie: private".into());
    drop(state);
    send(req("subscribe", 4));
    assert_eq!(receive(&mut rx).await, json!({"version":1,"generation":4,"requestId":ID,
      "kind":"failed","stateVersion":3,"accounts":[],"error":"storage"}));
    let mut state = mgr.inner.lock().await;
    state.storage.0 = None;
    state.store.accounts[0].uuid = "https://invalid/?token=private".into();
    drop(state);
    send(req("subscribe", 5));
    let rejected = receive(&mut rx).await;
    assert_eq!(rejected["error"], "invalidData");
    assert!(!rejected.to_string().contains("private"));
    {
      let mut state = mgr.inner.lock().await;
      state.store.accounts.clear();
      state.invalidate_native_accounts();
    }
    send(req("subscribe", 6));
    assert_eq!(receive(&mut rx).await["accounts"], json!([]));
    mgr.inner.lock().await.record_native_write(false);
    assert_eq!(*changes.borrow(), 4); // ordinary saves do not duplicate snapshot invalidations
    mgr.inner.lock().await.record_native_write(true);
    assert_eq!(receive(&mut rx).await, json!({"version":1,"generation":6,"requestId":ID,
      "kind":"failed","stateVersion":5,"accounts":[],"error":"storage"}));
    mgr.inner.lock().await.record_native_write(false);
    send(req("subscribe", 7));
    assert_eq!(receive(&mut rx).await["kind"], "initial");
    app.stall.store(true, SeqCst);
    tokio::time::sleep(Duration::from_secs(37)).await;
    assert_eq!(changes.receiver_count(), 0); // stalled heartbeat delivery timed out
    app.stall.store(false, SeqCst);
    send(req("subscribe", 8));
    assert_eq!(receive(&mut rx).await["generation"], 8);
    send(req("close", 9));
    send(req("subscribe", 10));
    tokio::task::yield_now().await;
    assert!(rx.try_recv().is_err());
    assert_eq!(changes.receiver_count(), 0);
  });
}
