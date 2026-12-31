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
source += part(dot, "fn extract_raw_message_text(", "#[derive(Debug, Clone)]\npub struct DotSendResult").replace(", Serialize, Deserialize","")
source += part(dot, "#[derive(Debug, Default, PartialEq, Eq)]\npub struct RoomReplySnapshot", "fn sanitize_dot_multipart_filename")
source += part(dot, "fn confirmed_dot_user_id(", "async fn send_and_receive_via_messaging_room(")
source += part(direct, "async fn read_ios_cookie_with_retry", "\n}")+"\n}\n"
source += '''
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
      (true,Err("Profile paused"),1),(false,Ok(""),1),(true,Ok("valid"),1),(true,Err("timed out"),2)] {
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
  assert_eq!(n,3);
}
'''
with TemporaryDirectory() as root:
    d=Path(root)
    (d/"src").mkdir()
    (d/"src/lib.rs").write_text(source)
    (d/"Cargo.toml").write_text("""[package]
name="ios-reads"
version="0.1.0"
edition="2021"
[dependencies]
serde_json="1"
tokio={version="1",features=["rt","time"]}
""")
    run(["cargo","test","--offline","--lib"],cwd=d,check=True)
