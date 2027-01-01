// Only called for the existing, redirect-disabled /api/auth/check response.
// Do not traverse arbitrary JSON, RSC text, messages, shares or contacts.
use serde_json::Value;
use crate::storage::normalize_account_email;

pub(crate) fn confirmed(body: &str) -> Option<String> {
  if body.len() > 1_048_576 { return None; }
  let root: Value = serde_json::from_str(body).ok()?;
  if !root["error"].is_null() || root["ok"] == false || root["authenticated"] == false ||
      !(root["ok"] == true || root["authenticated"] == true) { return None; }
  let mut found: Option<String> = None;
  for base in [&root, &root["data"]] {
    for path in ["", "/user", "/account", "/profile", "/viewer", "/me", "/currentUser",
                 "/current_user", "/session/user", "/viewer/account", "/viewer/profile", "/user/profile"] {
      let Some(obj) = base.pointer(path).and_then(Value::as_object) else { continue };
      for key in ["email","userEmail","user_email","primaryEmail","primary_email","emailAddress",
                  "email_address","login_email","loginEmail","account_email","accountEmail",
                  "verified_email","verifiedEmail"] {
        let Some(raw) = obj.get(key).and_then(Value::as_str) else { continue };
        let email = normalize_account_email(raw)?.to_lowercase();
        if found.as_ref().is_some_and(|prior| prior != &email) { return None; }
        found = Some(email);
      }
    }
  }
  found
}

// Never rewrite an existing binding or a user-supplied label.
pub(crate) fn backfill(alias: &mut String, auto: &mut bool, known: &mut Option<String>,
                       observed: Option<String>) -> bool {
  if let (Some(old), Some(new)) = (known.as_ref(), observed.as_ref()) {
    if !old.eq_ignore_ascii_case(new) { return false; }
  }
  let mut changed = false;
  if known.is_none() && observed.is_some() { *known = observed; changed = true; }
  if *auto {
    if let Some(address) = known.as_deref().and_then(normalize_account_email) {
      *alias = address;
      *auto = false;
      changed = true;
    }
  }
  changed
}

#[cfg(test)]
mod tests {
  use super::*;
  #[test]
  fn identity_requires_unambiguous_auth() {
    for bad in [
      r#"{"ok":true,"messages":[{"email":"a@x.org"}],"contacts":[{"email":"a@x.org"}],"share":{"email":"a@x.org"}}"#,
      r#"{"authenticated":false,"ok":true,"email":"a@x.org"}"#,
      r#"{"email":"a@x.org"}"#,
      r#"{"ok":true,"error":"busy","email":"a@x.org"}"#,
      r#"{"ok":true,"email":"a@x.org","user":{"email":"b@x.org"}}"#
    ] { assert_eq!(confirmed(bad), None); }
    let result = confirmed(r#"{"authenticated":true,"data":{"viewer":{"account":{"email_address":"A@x.org"}}}}"#);
    assert_eq!(result.as_deref(),Some("a@x.org"));
    let mut known = None;
    let mut alias = "≈ b@x.org".to_string();
    let mut auto = true;
    assert!(!backfill(&mut alias,&mut auto,&mut known,None));
    assert!(backfill(&mut alias,&mut auto,&mut known,result));
    assert_eq!(alias,"a@x.org");
    assert!(!auto);
    assert!(!backfill(&mut alias,&mut auto,&mut known,Some("b@x.org".into())));
    assert_eq!(known.as_deref(),Some("a@x.org"));
    let mut note = "personal".to_string();
    let mut unbound = None;
    assert!(backfill(&mut note,&mut auto,&mut unbound,known.clone()));
    assert_eq!(note,"personal");
    auto = true;
    assert!(backfill(&mut note,&mut auto,&mut known,None));
    assert_eq!(note,"a@x.org");
  }
}
