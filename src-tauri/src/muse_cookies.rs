// The shared provider interface carries a String. Keep path metadata through
// that boundary, not in a global cookie jar. NUL makes accidental use of the
// snapshot as an HTTP header invalid. Only the request builder flattens it.
const PREFIX: &str = "\0muse:";

pub(crate) fn snapshot(mut rows: Vec<(String, String, String)>) -> Result<String, String> {
  rows.retain(|(path, name, value)| path.starts_with('/') && !name.is_empty() && !value.is_empty()
    && !name.contains([';', '=', '\r', '\n']) && !value.contains([';', '\r', '\n']));
  if rows.is_empty() { return Ok(String::new()); }
  rows.sort_by(|a, b| b.0.len().cmp(&a.0.len()).then_with(|| a.cmp(b)));
  serde_json::to_string(&rows).map(|data| format!("{PREFIX}{data}"))
    .map_err(|_| "Muse 登录资料编码失败".to_string())
}

pub(crate) fn for_path(snapshot: &str, request: &str) -> String {
  let request = request.split(['?', '#']).next().unwrap_or_default();
  let Some(raw) = snapshot.strip_prefix(PREFIX) else { return String::new(); };
  let Ok(rows) = serde_json::from_str::<Vec<(String, String, String)>>(raw) else { return String::new(); };
  rows.into_iter().filter(|(path, _, _)| {
    request == path || (request.starts_with(path.as_str()) &&
      (path.ends_with('/') || request.as_bytes().get(path.len()) == Some(&b'/')))
  }).map(|(_, name, value)| format!("{name}={value}")).collect::<Vec<_>>().join("; ")
}
