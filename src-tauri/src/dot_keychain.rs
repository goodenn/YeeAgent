//! iOS only. Keep tokens out of the app's files and never fall back to an
//! obsolete credential when the Keychain is locked or inaccessible.
use super::{oauth_credentials_path, DotOAuthCredentials};
use security_framework::passwords::{delete_generic_password, get_generic_password, set_generic_password};
use std::{fs, io::ErrorKind, path::Path, sync::Mutex};
use uuid::Uuid;

const SERVICE: &str = "com.yeenexus.yeeagent.dot.oauth";
const NOT_FOUND: i32 = -25300; // errSecItemNotFound
// Serializes only local migration/rotation/deletion, never network operations.
static ACCESS: Mutex<()> = Mutex::new(());

fn account(dir: &Path) -> Result<String, String> {
  dir.file_name().and_then(|s| s.to_str()).and_then(|s| Uuid::parse_str(s).ok())
    .map(|id| id.to_string()).ok_or_else(|| "Dot 账号标识无效".to_string())
}

fn remove_if_present(path: &Path) -> Result<(), String> {
  match fs::remove_file(path) {
    Ok(()) => Ok(()),
    Err(e) if e.kind() == ErrorKind::NotFound => Ok(()),
    Err(_) => Err("无法清理旧版 Dot 授权资料".into()),
  }
}

fn read_secret(id: &str) -> Result<Vec<u8>, String> {
  get_generic_password(SERVICE, id).map_err(|e| format!("无法读取 Dot 钥匙串，请解锁或重新授权 ({})", e.code()))
}

fn decode(bytes: &[u8]) -> Result<DotOAuthCredentials, String> {
  serde_json::from_slice::<DotOAuthCredentials>(bytes).ok()
    .filter(|v| !v.access_token.trim().is_empty()).ok_or_else(|| "Dot 授权资料无效".into())
}

fn write_verified(dir: &Path, id: &str, creds: &DotOAuthCredentials) -> Result<(), String> {
  if creds.access_token.trim().is_empty() { return Err("Dot 授权资料为空".into()); }
  fs::create_dir_all(dir).map_err(|_| "无法创建 Dot 账号目录")?;
  let bytes = serde_json::to_vec(creds).map_err(|_| "Dot 授权资料编码失败")?;
  set_generic_password(SERVICE, id, &bytes).map_err(|e| format!("无法写入 Dot 钥匙串 ({})", e.code()))?;
  if read_secret(id)? != bytes { return Err("Dot 钥匙串写入校验失败".into()); }
  // Keychain items may outlive an installation. Only use this profile's item
  // once this installation has successfully stored and verified it.
  fs::write(dir.join("dot_keychain"), b"1").map_err(|_| "无法保存 Dot 迁移标记")?;
  remove_if_present(&oauth_credentials_path(dir))
}

pub(super) fn load(dir: &Path) -> Result<Option<DotOAuthCredentials>, String> {
  let _lock = ACCESS.lock().unwrap_or_else(|e| e.into_inner());
  let id = account(dir)?;
  let legacy = oauth_credentials_path(dir);
  if dir.join("dot_keychain").try_exists().map_err(|_| "无法检查 Dot 账号资料")? {
    let creds = decode(&read_secret(&id)?)?;
    remove_if_present(&legacy)?;
    return Ok(Some(creds));
  }
  let raw = match fs::read(&legacy) {
    Ok(bytes) => bytes,
    Err(e) if e.kind() == ErrorKind::NotFound => return Ok(None),
    Err(_) => return Err("无法读取旧版 Dot 账号资料".into()),
  };
  let creds = decode(&raw)?;
  write_verified(dir, &id, &creds)?;
  Ok(Some(creds))
}

pub(super) fn save(dir: &Path, creds: &DotOAuthCredentials, previous: Option<&DotOAuthCredentials>) -> Result<(), String> {
  let _lock = ACCESS.lock().unwrap_or_else(|e| e.into_inner());
  let id = account(dir)?;
  if let Some(previous) = previous {
    // A refresh completing after logout or a new login must not revive the old session.
    if !dir.join("dot_keychain").is_file() || decode(&read_secret(&id)?)?.access_token != previous.access_token {
      return Err("Dot 登录状态已改变，请重新检查账号".into());
    }
  }
  write_verified(dir, &id, creds)
}

pub(super) fn clear(dir: &Path) -> Result<(), String> {
  let _lock = ACCESS.lock().unwrap_or_else(|e| e.into_inner());
  let id = account(dir)?;
  remove_if_present(&oauth_credentials_path(dir))?;
  match delete_generic_password(SERVICE, &id) {
    Ok(()) => (),
    Err(e) if e.code() == NOT_FOUND => (),
    Err(e) => return Err(format!("无法清除 Dot 钥匙串 ({})", e.code())),
  }
  remove_if_present(&dir.join("dot_keychain"))
}
