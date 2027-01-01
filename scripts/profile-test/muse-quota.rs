//! ios-reads.py appends production discovery, post_muse_sub_action, fetch_account_status
//! and apply_muse_quota_locked. Only transport, storage and clock are fixtures.
mod quota;
use quota::{Failure, MuseAccountStatus, MuseAccountStatus::*};
use std::{cell::{Cell, RefCell}, collections::{HashMap, VecDeque}, sync::{Mutex, OnceLock}};

const MUSE_ORIGIN: &str = "https://muse.ai";
const DEFAULT_MUSE_SUB_ACTION_ID: &str = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
static MUSE_SUB_ACTION_ID: OnceLock<Mutex<Option<String>>> = OnceLock::new();
mod url { pub struct Url; }
pub enum ProtocolOutcome<T> { Ok(T), NeedsAuth(String), FallbackWebView(String) }
async fn auth_check(_: Option<&url::Url>, cookie: &str) -> ProtocolOutcome<bool> {
  if cookie.is_empty() { ProtocolOutcome::NeedsAuth(String::new()) } else { ProtocolOutcome::Ok(true) }
}

#[derive(Clone,Copy)]
enum Reply { Http(u16, &'static str), Missing(u16), Network, Timeout, ReadTimeout, InitFailure }
thread_local! {
  static REPLIES: RefCell<VecDeque<Reply>> = RefCell::default();
  static REQUESTS: RefCell<Vec<reqwest::Request>> = RefCell::default();
  static NOW: Cell<u64> = const { Cell::new(1_800_000_000_000) };
}
fn now_ms() -> u64 { NOW.get() }
fn build_quota_client(_: Option<&url::Url>, _: u64) -> Result<reqwest::Client, ()> {
  if REPLIES.with_borrow(|q| matches!(q.front(), Some(Reply::InitFailure))) {
    REPLIES.with_borrow_mut(|q| q.pop_front());
    return Err(());
  }
  Ok(reqwest::Client)
}
fn muse_headers(snapshot: &str, path: &str) -> HashMap<&'static str, String> {
  let scoped = crate::muse_cookies::for_path(snapshot, path);
  if scoped.is_empty() { HashMap::new() } else { HashMap::from([("cookie", scoped)]) }
}
mod reqwest {
  use super::*;
  pub mod header {
    pub const ACCEPT: &str = "accept";
    pub const CONTENT_TYPE: &str = "content-type";
    pub struct HeaderName;
    impl HeaderName { pub fn from_static(s: &'static str) -> &'static str { s } }
    pub struct HeaderValue;
    impl HeaderValue {
      pub fn from_static(s: &str) -> String { s.into() }
      pub fn from_str(s: &str) -> Result<String, ()> { Ok(s.into()) }
    }
  }
  pub struct Error(bool);
  impl Error { pub fn is_timeout(&self) -> bool { self.0 } }
  pub struct Client;
  impl Client {
    pub fn post(&self, url: String) -> Request { Request { method: "POST", url, headers: HashMap::new() } }
    pub fn get(&self, url: String) -> Request { Request { method: "GET", url, headers: HashMap::new() } }
  }
  pub struct Request {
    pub method: &'static str,
    pub url: String,
    pub headers: HashMap<&'static str, String>,
  }
  impl Request {
    pub fn headers(mut self, headers: HashMap<&'static str, String>) -> Self { self.headers = headers; self }
    pub fn body(self, _: &str) -> Self { self }
    pub async fn send(self) -> Result<Response, Error> {
      REQUESTS.with_borrow_mut(|log| log.push(self));
      match REPLIES.with_borrow_mut(|q| q.pop_front()).expect("unexpected request") {
        Reply::Http(code, body) => Ok(Response(code, Some(body), false)),
        Reply::Missing(code) => Ok(Response(code, Some(""), true)),
        Reply::ReadTimeout => Ok(Response(200, None, false)),
        Reply::Timeout => Err(Error(true)),
        _ => Err(Error(false)),
      }
    }
  }
  pub struct Response(u16, Option<&'static str>, bool);
  impl Response {
    pub fn status(&self) -> &Self { self }
    pub fn as_u16(&self) -> u16 { self.0 }
    pub fn headers(&self) -> HashMap<&str, String> {
      if self.2 { HashMap::from([("x-nextjs-action-not-found", "1".into())]) } else { HashMap::new() }
    }
    pub async fn text(self) -> Result<String, Error> { self.1.map(String::from).ok_or(Error(true)) }
  }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Provider;
impl Provider { fn is_muse(&self) -> bool { true } }
#[derive(Clone, Debug, PartialEq, Eq)]
enum AuthState { Authenticated, LoggedOut }
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct AccountRecord {
  provider_id: Provider, uuid: String, auth_state: AuthState, auth_updated_at_ms: u64,
  quota_text: Option<String>, quota_percent: Option<u8>, quota_detail: Option<crate::storage::QuotaDetail>,
}
struct AccountKey { provider_id: Provider, uuid: String }
struct Store { accounts: Vec<AccountRecord> }
struct InnerState {
  store: Store, notice: Option<String>, muse_quota_history: HashMap<String, quota::History>,
}
struct Manager;
fn fixture() -> (InnerState, AccountKey) {
  let account = AccountRecord { provider_id: Provider, uuid: "a".into(),
    auth_state: AuthState::Authenticated, auth_updated_at_ms: 123,
    quota_text: None, quota_percent: None, quota_detail: None };
  (InnerState { store: Store { accounts: vec![account] }, notice: None, muse_quota_history: HashMap::new() },
   AccountKey { provider_id: Provider, uuid: "a".into() })
}
fn fetch(reply: Reply) -> MuseAccountStatus { run(&[reply]).0 }
fn run(replies: &[Reply]) -> (MuseAccountStatus, Vec<reqwest::Request>) {
  REPLIES.with_borrow_mut(|q| q.extend(replies));
  let snapshot = crate::muse_cookies::snapshot(vec![
    ("/".into(), "root".into(), "1".into()),
    ("/_next/static".into(), "bundle".into(), "1".into()),
  ]).unwrap();
  let rt = tokio::runtime::Builder::new_current_thread().build().unwrap();
  let ProtocolOutcome::Ok(status) = rt.block_on(fetch_account_status(None, &snapshot)) else {
    panic!("quota failure must not change the successful login result")
  };
  assert!(REPLIES.with_borrow(|q| q.is_empty()), "expected more requests");
  (status, REQUESTS.take())
}
const VALID: &str = "0:[\"$\",null,{}]\n1:{\"subscription\":{\"usage\":{\"percentUsed\":42.4},\"topupBalance\":30,\"topupTotal\":100}}";

#[test]
fn failures_do_not_discover_log_out_or_replace_the_last_success() {
  use Failure::*;
  use Reply::Http;
  let (mut state, key) = fixture();
  let ok = fetch(Http(200, VALID));
  assert!(Manager::apply_muse_quota_locked(&mut state, &key, ok.clone(), true).0);
  let saved = state.store.accounts[0].clone();
  assert_eq!(saved.quota_percent, Some(58));
  assert_eq!(saved.quota_detail.as_ref().unwrap().extra_used_percent, Some(70));
  assert_eq!(state.notice.as_deref(), Some("已同步 Muse 轻量协议状态与额度"));
  NOW.set(1_800_000_001_000);
  assert!(!Manager::apply_muse_quota_locked(&mut state, &key, ok.clone(), false).0);
  NOW.set(1_800_000_009_000);
  for (reply, reason) in [
    (Reply::InitFailure, Unavailable), (Reply::Network, Unavailable),
    (Reply::Timeout, Timeout), (Reply::ReadTimeout, Timeout), (Http(408, VALID), Timeout),
    (Http(429, VALID), RateLimited), (Http(500, VALID), Unavailable), (Http(503, ""), Unavailable),
    (Reply::Missing(429), RateLimited), (Reply::Missing(503), Unavailable),
    (Reply::Missing(408), Timeout), (Reply::Missing(200), InvalidResponse),
    (Http(599, ""), Unavailable), (Http(401, ""), Unavailable), (Http(404, ""), Unavailable),
    (Http(200, ""), InvalidResponse), (Http(200, "{}"), InvalidResponse),
    (Http(200, "<html>error</html>"), InvalidResponse), (Http(200, "1:E{}"), InvalidResponse),
    (Http(200, r#"{"ok":false,"subscription":null}"#), InvalidResponse),
    (Http(200, r#"{"error":"secret","usage":{"percentUsed":98}}"#), InvalidResponse),
    (Http(200, r#"{"subscription":{"usage":{"percentUsed":"bad"}}}"#), InvalidResponse),
  ] {
    let failed = fetch(reply);
    assert_eq!(failed, Failed(reason));
    assert!(!Manager::apply_muse_quota_locked(&mut state, &key, failed, true).0);
    assert_eq!(state.store.accounts[0], saved);
    let hint = state.notice.as_ref().unwrap();
    assert!(hint.contains("显示上次记录（最近成功：1800000001000）"));
    assert!(!hint.contains("状态与额度") && !hint.contains("secret"));
    if reason == RateLimited { assert!(hint.contains("限流（429）")); }
    if reason == Timeout { assert!(hint.contains("超时")); }
  }
  assert_eq!(Manager::apply_muse_quota_locked(&mut state, &key, ok, false), (false, true));
  assert!(state.notice.is_none());
  assert!(state.muse_quota_history["a"].hint_for(&saved).is_none());
}

#[test]
fn explicit_empty_is_not_a_failure_or_a_zero_balance() {
  let (mut state, key) = fixture();
  let failed = fetch(Reply::Http(429, ""));
  Manager::apply_muse_quota_locked(&mut state, &key, failed.clone(), true);
  assert!(state.notice.as_ref().unwrap().contains("额度未知"));
  state.store.accounts[0].quota_percent = Some(0);
  Manager::apply_muse_quota_locked(&mut state, &key, failed, true);
  assert!(state.notice.as_ref().unwrap().contains("最近成功：未知"));
  let empty = fetch(Reply::Http(200, r#"1:{"subscription":null}"#));
  assert_eq!(empty, Empty);
  assert!(Manager::apply_muse_quota_locked(&mut state, &key, empty, true).0);
  assert_eq!(state.notice.as_deref(), Some("Muse 状态已同步，暂无额度记录"));
  assert_eq!(state.store.accounts[0].quota_percent, None);
  state.store.accounts[0].auth_state = AuthState::LoggedOut;
  let late = fetch(Reply::Http(200, VALID));
  assert_eq!(Manager::apply_muse_quota_locked(&mut state, &key, late, true), (false, false));
  assert_eq!(state.store.accounts[0].auth_state, AuthState::LoggedOut);
}


#[test]
fn static_sources_stay_on_origin_and_inside_the_static_directory() {
  let html = r#"<script src="https://muse.ai/_next/static/chunks/main.js?v=1#x"></script>
    <script async src='/_next/static/chunks/main.js#duplicate'></script>
    <script nonce="中文" SRC = '/_next/static/other.js#part?query'></script>
    <script src="//muse.ai/_next/static/relative.js"></script>
    <script src="http://muse.ai/_next/static/http.js"></script>
    <script src="https://www.muse.ai/_next/static/sub.js"></script>
    <script src="https://muse.ai.invalid/_next/static/foreign.js"></script>
    <script src="https://muse.ai@invalid/_next/static/userinfo.js"></script>
    <script src="https://muse.ai:444/_next/static/port.js"></script>
    <script src="/redirect?dest=/_next/static/query.js"></script>
    <script data-src="/_next/static/fake.js"></script>
    <script src="/_next/staticx/boundary.js"></script>
    <script src="/_next/static/../escape.js"></script>
    <script src="/_next/static/%2e%2e/escape.js"></script>
    <script src="/_next/static/foo%2fbar.js"></script>
    <script src="/_next/static/..\escape.js"></script>
    <script src="/_next/static/not.js.map"></script>"#;
  assert_eq!(quota::script_paths(html), ["/_next/static/chunks/main.js", "/_next/static/other.js"]);
  let many: String = (0..20).map(|i| format!("<script src='/_next/static/{i}.js'></script>")).collect();
  assert_eq!(quota::script_paths(&many).len(), 12);
}

#[test]
fn discovery_and_cache_are_bounded_and_scripts_are_anonymous() {
  use Reply::{Http, Missing};
  const HTML: &str = r#"<script src="https://sub.muse.ai/_next/static/foreign.js"></script>
    <script src="/_next/static/chunks/main.js?version=1#x"></script>"#;
  const OLD: &str = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
  const NEW: &str = "cccccccccccccccccccccccccccccccc";
  const BUNDLE: &str = r#"(0,x.createServerReference)("cccccccccccccccccccccccccccccccc",x.callServer,void 0,x.findSourceMapURL,"fetchSubscriptionAction")"#;
  const SAME: &str = r#"createServerReference('bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',x,'fetchSubscriptionAction')"#;
  let js = format!("{}{}", "测试".repeat(80), BUNDLE);
  assert_eq!(extract_muse_sub_action_id_from_script(&js).as_deref(), Some(NEW));
  assert!(extract_muse_sub_action_id_from_script(&format!(r#""{NEW}","fetchSubscriptionAction""#)).is_none());
  let cache = MUSE_SUB_ACTION_ID.get_or_init(|| Mutex::new(None));
  *cache.lock().unwrap() = Some(OLD.into());
  for replies in [
    vec![Missing(404), Reply::Network],
    vec![Missing(404), Http(503, HTML)],
    vec![Missing(404), Http(200, "<html></html>")],
    vec![Missing(404), Http(200, HTML), Http(302, BUNDLE)],
    vec![Missing(404), Http(200, HTML), Http(200, "no matching reference")],
    vec![Missing(404), Http(200, HTML), Http(200, SAME)],
  ] {
    assert_eq!(run(&replies).0, Failed(Failure::ActionExpired));
    assert_eq!(cache.lock().unwrap().as_deref(), Some(OLD));
  }
  for retry in [Missing(404), Http(429, VALID), Reply::Timeout, Http(500, ""), Http(200, "{}") ] {
    let (status, _) = run(&[Missing(404), Http(200, HTML), Http(200, BUNDLE), retry]);
    assert!(matches!(status, Failed(_)));
    assert_eq!(cache.lock().unwrap().as_deref(), Some(OLD));
  }
  for body in [VALID, r#"{"subscription":null}"#] {
    *cache.lock().unwrap() = Some(OLD.into());
    let (status, log) = run(&[Missing(404), Http(200, HTML), Http(200, BUNDLE), Http(200, body)]);
    assert!(matches!(status, Updated(..) | Empty));
    assert_eq!(log.iter().map(|r| r.method).collect::<Vec<_>>(), ["POST", "GET", "GET", "POST"]);
    assert_eq!(log[0].headers["next-action"], OLD);
    assert_eq!(log[1].url, "https://muse.ai/");
    assert_eq!(log[1].headers["cookie"], "root=1");
    assert_eq!(log[2].url, "https://muse.ai/_next/static/chunks/main.js");
    assert!(!log[2].headers.contains_key("cookie"));
    assert_eq!(log[3].headers["next-action"], NEW);
    assert_eq!(log[3].headers["cookie"], "root=1");
    assert_eq!(cache.lock().unwrap().as_deref(), Some(NEW));
    let (_, next) = run(&[Http(200, VALID)]);
    assert_eq!(next[0].headers["next-action"], NEW);
  }
  *cache.lock().unwrap() = None;
}
