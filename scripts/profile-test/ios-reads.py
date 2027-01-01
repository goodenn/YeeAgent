"""Native host tests of production Rust read logic. No network, account or real cookies."""
from pathlib import Path
from tempfile import TemporaryDirectory
from subprocess import run
dot = Path("src-tauri/src/protocol_dot.rs").read_text()
direct = Path("src-tauri/src/session_manager/direct_chat.rs").read_text()
def part(s, start, end):
    i = s.index(start)
    return s[i:s.index(end, i)]
source = """
use serde_json::{Value,json};
use std::collections::HashSet;
#[derive(Debug,Clone,PartialEq,Eq)]
pub struct GroupMediaAttachment { url:String }
fn extract_dot_item_media(_: &Value) -> Vec<GroupMediaAttachment> {vec![]}
fn extract_markdown_media_urls(_: &str,_:&mut Vec<GroupMediaAttachment>,_:&mut HashSet<String>){}
"""
source += part(dot, "fn non_empty_str(", "\n}")+"\n}\n"
source += part(dot, "fn validated_dot_room(", "async fn ensure_dot_messaging_room(")
source += part(dot, "fn extract_raw_message_text(", "#[derive(Debug, Clone)]\npub struct DotSendResult").replace(", Serialize, Deserialize","")
source += part(dot, "#[derive(Debug, Default, PartialEq, Eq)]\npub struct RoomReplySnapshot", "fn sanitize_dot_multipart_filename")
source += part(dot, "fn confirmed_dot_user_id(", "async fn send_and_receive_via_messaging_room(")
source += part(direct, "async fn read_ios_cookie_with_retry", "\n}")+"\n}\n"
muse = Path("src-tauri/src/protocol_muse.rs").read_text()
source += part(muse, "fn muse_auth_state(", "\n}")+"\n}\n"
# Compile the actual request decision, parser, cache and manager update against
# deterministic HTTP fixtures. Any unplanned request fails the test.
storage = Path("src-tauri/src/storage.rs").read_text()
source += "mod protocol_muse;\n"
# Exercise the exact iOS domain filter before the cookie snapshot loses host metadata.
source += "struct Cookie { domain: &'static str, path: String, name: String, value: String }\n"
source += "fn scoped_muse_snapshot(cookies: Vec<Cookie>) -> Result<String, String> {\n"
source += part(direct, "return crate::protocol_muse::muse_cookies::snapshot(cookies.into_iter()", ";").replace("crate::protocol_muse::muse_cookies::", "muse_cookies::") + ";\n}\n"
quota_source = Path("scripts/profile-test/muse-quota.rs").read_text()
quota_source += part(muse, "fn extract_muse_sub_action_id_from_script(", "async fn post_muse_json_with_retry(")
quota_source += "impl Manager {\n" + part(direct, "  pub(super) fn apply_muse_quota_locked(", "  async fn report_muse_quota_timeout(") + "}\n"
source += "pub mod storage { use serde::{Deserialize,Serialize};\n"
source += "#[derive(Debug,Clone,PartialEq,Eq,Default,Serialize,Deserialize)]\n#[serde(rename_all=\"camelCase\")]\n"
source += part(storage, "pub struct QuotaDetail {", "\n}") + "\n}\n"
source += part(storage, "pub fn normalize_account_email(", "\n}") + "\n}\n"
source += "pub use crate::protocol_muse::AccountRecord; }\n"
source += part(dot, "pub fn oauth_credentials_path(", "\n}")+"\n}\n"
source += "#[derive(Clone,serde::Serialize,serde::Deserialize)]\n" + part(dot, "pub struct DotOAuthCredentials {", "\n}")+"\n}\n"
source += r'''
use std::path::{Path,PathBuf};
mod muse_cookies;
mod dot_keychain;
// Substitute only the OS boundary. The real migration, verification, profile
// identity and stale-rotation guards run in a temporary Cargo workspace.
extern crate self as security_framework;
mod passwords {
  use std::{sync::Mutex,collections::HashMap,sync::LazyLock};
  static ITEMS: LazyLock<Mutex<HashMap<String,Vec<u8>>>> = LazyLock::new(Default::default);
  #[derive(Clone,Copy)] pub struct Error;
  impl Error { pub fn code(self)->i32 { -25300 } }
  pub fn set_generic_password(_: &str,id: &str,bytes: &[u8])->Result<(),Error>{
    ITEMS.lock().unwrap().insert(id.into(),bytes.into()); Ok(())
  }
  pub fn get_generic_password(_: &str,id: &str)->Result<Vec<u8>,Error>{
    let bytes=ITEMS.lock().unwrap().get(id).cloned().ok_or(Error)?;
    if bytes.windows(6).any(|s|s==b"bad-io") {return Err(Error)}
    Ok(bytes)
  }
  pub fn delete_generic_password(_: &str,id: &str)->Result<(),Error>{
    ITEMS.lock().unwrap().remove(id).map(|_|()).ok_or(Error)
  }
}
#[test]
fn dot_profile_migration() {
  let a=Path::new("10000000-0000-4000-8000-000000000001");
  let b=Path::new("10000000-0000-4000-8000-000000000002");
  std::fs::create_dir_all(a).unwrap();
  let legacy=oauth_credentials_path(a);
  let write=|token| std::fs::write(&legacy, json!({"access_token":token}).to_string()).unwrap();
  write("bad-io");
  assert!(dot_keychain::load(a).is_err() && legacy.is_file());
  write("old");
  let old=dot_keychain::load(a).unwrap().unwrap();
  assert_eq!(old.access_token,"old"); assert!(!legacy.exists());
  assert!(dot_keychain::load(b).unwrap().is_none());
  let next=DotOAuthCredentials{access_token:"new".into(),..old.clone()};
  dot_keychain::save(a,&next,Some(&old)).unwrap();
  assert!(dot_keychain::save(a,&old,Some(&old)).is_err());
  assert_eq!(dot_keychain::load(a).unwrap().unwrap().access_token,"new");
  dot_keychain::clear(a).unwrap();
  assert!(dot_keychain::save(a,&next,Some(&next)).is_err());
  assert!(dot_keychain::load(a).unwrap().is_none());
}
#[test]
fn muse_auth_responses() {
  for status in [403,429,500,503] {assert_eq!(muse_auth_state(status,r#"{"ok":false}"#),None);}
  for body in ["{}","<html>",r#"{"error":"busy","ok":false}"#] {assert_eq!(muse_auth_state(200,body),None);}
  assert_eq!(muse_auth_state(401,""),Some(false));
  assert_eq!(muse_auth_state(200,r#"{"authenticated":false}"#),Some(false));
  assert_eq!(muse_auth_state(200,r#"{"authenticated":true}"#),Some(true));
  assert_eq!(muse_auth_state(200,r#"{"ok":true}"#),Some(true));
}
#[test]
fn scoped_cookies() {
  use muse_cookies::{for_path,snapshot};
  let row = |domain, path: &str, name: &str, value: &str| Cookie {
    domain, path: path.into(), name: name.into(), value: value.into(),
  };
  let items = scoped_muse_snapshot(vec![
    row("muse.ai", "/", "a", "1"), row(".MUSE.AI", "/api", "b", "2"),
    row("www.muse.ai", "/", "sub", "3"), row("muse.ai.invalid", "/", "foreign", "4"),
    row("notmuse.ai", "/api", "suffix", "5"),
  ]).unwrap();
  assert_eq!(for_path(&items,"/api/auth/check"),"b=2; a=1");
  assert_eq!(for_path(&items,"/api"),"b=2; a=1");
  assert_eq!(for_path(&items,"/api?q=1#x"),"b=2; a=1");
  assert_eq!(for_path(&items,"/api2"),"a=1");
  assert_eq!(for_path(&items,"/api#part?x=/other"),"b=2; a=1");
  assert_eq!(for_path(&items,"/api%2Fchild"),"a=1");
  assert_eq!(for_path(&items,"/other?path=/api"),"a=1");
  let slash = snapshot(vec![("/api/".into(), "scope".into(), "1".into())]).unwrap();
  assert_eq!(for_path(&slash,"/api"),"");
  assert_eq!(for_path(&slash,"/api/child#x"),"scope=1");
  assert_eq!(for_path(&items,"/"),"a=1");
  assert_eq!(for_path("malformed","/"),"");
}
#[test]
fn dot_room_requires_matching_identity() {
  for data in [json!({"id":"p","messaging_room_id":"r"}),
               json!({"profile":{"id":"p","messaging_room_preview":{"id":"r"}}}),
               json!({"profile":{"id":"p"},"messaging_room_id":"r"})] {
    assert_eq!(validated_dot_room(&data,"p"),Some(("r".to_string(),None)));
  }
  for data in [json!({"id":"q","messaging_room_id":"r"}),
               json!({"profile":{"id":"q","messaging_room_id":"r"}}),
               json!({"profile":{"id":"p"},"id":"q","messaging_room_id":"r"}),
               json!({"profile":null,"id":"p","messaging_room_id":"r"}),
               json!({"messaging_room_id":"r"}),json!({"id":1,"messaging_room_id":"r"}),
               json!({"id":"p","messaging_room_id":"r","messaging_room_preview":{"id":"s"}}),
               json!({"id":"p","messaging_room_id":" "})] {
    assert!(validated_dot_room(&data,"p").is_none());
  }
}
#[test]
fn room_recovery() {
  let meta=DotFollowupMeta{room_id:"a".into(), sent_msg_id:None,sent_req_id:"req".into(),
    dot_member_user_ids:HashSet::new(),baseline_msg_ids:HashSet::new(),initial_remote_ids:vec![]};
  let mut rows=vec![json!({"role":"user","id":"u","idempotency_token":"req"}),
    json!({"role":"assistant","id":"a","raw_messages":[],"content":{"text":"reply"}}),
    json!({"role":"user","id":"u2","request_id":"another"}),
    json!({"role":"assistant","id":"b","content":{"text":"ignore"}})];
  assert_eq!(confirmed_dot_user_id(&rows,&meta).as_deref(),Some("u"));
  let parse=|items:&[Value]|extract_room_dot_reply_inner(items,Some("u"),"req",
    &meta.dot_member_user_ids,&meta.baseline_msg_ids,Some(false)).text;
  assert_eq!(parse(&rows),"reply");
  assert!(parse(&rows[1..]).is_empty());
  rows.push(json!({"role":"user","request_id":"req","id":"collision"}));
  assert_eq!(confirmed_dot_user_id(&rows,&meta),None);
}
#[test]
fn cookie_read_limits() {
  let rt=tokio::runtime::Builder::new_current_thread().enable_time().build().unwrap();
  for (muse,first,expected) in [(true,Ok(""),2),(true,Err("Profile not found"),2),
      (true,Err("Profile paused"),1),(true,Err("Profile changing"),2),(true,Err("Profile changed"),1),(false,Ok(""),1),(true,Ok("valid"),1),(true,Err("timed out"),2)] {
    let mut n=0;
    let res=rt.block_on(read_ios_cookie_with_retry(muse,||{
      n+=1;
      std::future::ready(if n==1 {first.map(str::to_string).map_err(str::to_string)}else{Ok("valid".to_string())})
    }));
    assert_eq!(n,expected);
    assert_eq!(res.is_ok(),expected==2 || first==Ok("valid"));
  }
  let mut n=0;
  assert!(rt.block_on(read_ios_cookie_with_retry(true,||{n+=1;std::future::ready(Ok(String::new()))})).is_err());
  assert_eq!(n,2);
}
'''
with TemporaryDirectory() as root:
    d=Path(root)
    (d/"src").mkdir()
    (d/"src/lib.rs").write_text(source+"\nmod identity;\n")
    (d/"src/identity.rs").write_bytes(Path("src-tauri/src/protocol_muse/identity.rs").read_bytes())
    (d/"src/protocol_muse.rs").write_text(quota_source)
    (d/"src/protocol_muse").mkdir()
    (d/"src/protocol_muse/quota.rs").write_bytes(Path("src-tauri/src/protocol_muse/quota.rs").read_bytes())
    for filename in ("dot_keychain.rs", "muse_cookies.rs"):
        (d/"src"/filename).write_bytes(Path("src-tauri/src", filename).read_bytes())
    (d/"Cargo.toml").write_text("""[package]
name="ios-reads"
version="0.1.0"
edition="2021"
[dependencies]
serde_json="1"
serde={version="1",features=["derive"]}
uuid="1"
tokio={version="1",features=["rt","time"]}
""")
    run(["cargo","test","--offline","--lib"],cwd=d,check=True)
