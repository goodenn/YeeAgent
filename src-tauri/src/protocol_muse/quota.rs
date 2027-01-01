//! Muse subscription responses are independent of the preceding login check.
use crate::storage::{AccountRecord, QuotaDetail};
use serde_json::Value;
use std::time::{SystemTime, UNIX_EPOCH};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Failure {
  Timeout,
  RateLimited,
  Unavailable,
  InvalidResponse,
  ActionExpired,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MuseAccountStatus {
  Updated(String, Option<u8>, QuotaDetail),
  Empty,
  Failed(Failure),
}

pub(super) fn check_status(status: u16, action_missing: bool) -> Result<(), Failure> {
  match status {
    200 => Ok(()),
    408 => Err(Failure::Timeout),
    429 => Err(Failure::RateLimited),
    404 if action_missing => Err(Failure::ActionExpired),
    _ => Err(Failure::Unavailable),
  }
}

// Only quoted script sources on the exact Muse origin. Never turn a substring
// of an external URL into a local path or forward a query/fragment to a GET.
pub(super) fn script_paths(html: &str) -> Vec<&str> {
  let mut paths = Vec::new();
  for tag in html.split('<').skip(1) {
    let Some((tag, _)) = tag.split_once('>') else { continue };
    let Some((name, mut attrs)) = tag.split_once(char::is_whitespace) else { continue };
    if !name.eq_ignore_ascii_case("script") { continue; }
    while let Some(start) = attrs.find(['"', '\'']) {
      let before = attrs[..start].trim_end();
      let quote = attrs.as_bytes()[start] as char;
      let Some((src, rest)) = attrs[start + 1..].split_once(quote) else { break };
      attrs = rest;
      let attr = before.strip_suffix('=').and_then(|s| s.split_whitespace().last());
      if !attr.is_some_and(|s| s.eq_ignore_ascii_case("src")) { continue; }
      let src = src.split(['?', '#']).next().unwrap_or_default();
      let path = src.strip_prefix(super::MUSE_ORIGIN).unwrap_or(src);
      let Some(file) = path.strip_prefix("/_next/static/") else { break };
      if file.ends_with(".js") && file.split('/').all(|segment| {
        !matches!(segment, "" | "." | "..") && segment.bytes().all(|b| {
          b.is_ascii_alphanumeric() || b"-_.()[]@~".contains(&b)
        })
      }) && !paths.contains(&path) {
        paths.push(path);
        if paths.len() == 12 { return paths; }
      }
      break;
    }
  }
  paths
}

// Only explicit absence in the action result is authoritative. An empty body,
// unknown payload, error envelope or unrelated null in an RSC tree is not.
pub(super) fn parse(body: &str) -> MuseAccountStatus {
  use MuseAccountStatus::*;
  for line in body.lines() {
    let line = line.trim();
    let data = match line.split_once(':') {
      Some((id, data)) if !id.is_empty() && id.bytes().all(|b| b.is_ascii_hexdigit()) => data,
      _ => line,
    };
    if data.starts_with("E{") { return Failed(Failure::InvalidResponse); }
    let Ok(value) = serde_json::from_str::<Value>(data) else { continue };
    if is_error(&value) { return Failed(Failure::InvalidResponse); }
    if let Some(found) = find_muse_sub_in_value(&value, 0) { return found; }
    let result = value.get("data").unwrap_or(&value);
    if !is_error(result) && result.get("subscription") == Some(&Value::Null)
      && result.as_object().is_some_and(|obj| obj.keys().all(|k| matches!(k.as_str(), "subscription" | "ok" | "success" | "error")))
    {
      return Empty;
    }
  }
  Failed(Failure::InvalidResponse)
}

fn is_error(value: &Value) -> bool {
  ["error", "errors"].iter().any(|k| value.get(*k).is_some_and(|v| !v.is_null()))
    || ["ok", "success"].iter().any(|k| value.get(*k) == Some(&Value::Bool(false)))
    || value.get("status").and_then(Value::as_u64).is_some_and(|code| code >= 400)
}

// Runtime only. Never infer a quota timestamp from login, file mtime or a sync attempt.
#[derive(Default)]
pub(crate) struct History {
  auth_epoch: u64,
  last_success_ms: Option<u64>,
  pub(crate) hint: Option<String>,
}

impl History {
  pub(crate) fn notice(&self) -> String {
    match &self.hint {
      Some(hint) => format!("Muse 状态已同步，{hint}"),
      None => "已同步 Muse 轻量协议状态与额度".into(),
    }
  }

  pub(crate) fn hint_for(&self, account: &AccountRecord) -> Option<&str> {
    if self.auth_epoch != account.auth_updated_at_ms { return None; }
    self.hint.as_deref()
  }

  // Return whether the persisted quota fields changed, separately from the UI hint.
  pub(crate) fn apply(&mut self, account: &mut AccountRecord, status: MuseAccountStatus, now: u64) -> bool {
    if self.auth_epoch != account.auth_updated_at_ms {
      self.auth_epoch = account.auth_updated_at_ms;
      self.last_success_ms = None;
    }
    let (text, percent, detail) = match status {
      MuseAccountStatus::Updated(text, percent, detail) => {
        self.hint = None;
        (Some(text), percent, Some(detail))
      }
      MuseAccountStatus::Empty => {
        self.hint = Some("暂无额度记录".into());
        (None, None, None)
      }
      MuseAccountStatus::Failed(reason) => {
        let issue = match reason {
          Failure::RateLimited => "额度刷新触发限流（429）",
          Failure::Timeout => "额度刷新超时",
          _ => "额度刷新失败",
        };
        let cached = account.quota_detail.is_some() || account.quota_percent.is_some()
          || account.quota_text.as_deref().is_some_and(|s| !s.trim().is_empty() && s != "正在同步额度…");
        self.hint = Some(if cached {
          let time = self.last_success_ms.map(|ms| ms.to_string()).unwrap_or_else(|| "未知".into());
          format!("{issue}，显示上次记录（最近成功：{time}）")
        } else {
          format!("{issue}，额度未知")
        });
        return false;
      }
    };
    self.last_success_ms = Some(now);
    if account.quota_text == text && account.quota_percent == percent && account.quota_detail == detail {
      return false;
    }
    account.quota_text = text;
    account.quota_percent = percent;
    account.quota_detail = detail;
    true
  }
}

fn format_muse_reset_epoch(raw_ts: f64) -> Option<String> {
  if raw_ts <= 1_000_000_000.0 {
    return None;
  }
  let secs = if raw_ts > 100_000_000_000.0 {
    (raw_ts / 1000.0).round() as i64
  } else {
    raw_ts.round() as i64
  };
  let now_secs = SystemTime::now()
    .duration_since(UNIX_EPOCH)
    .map(|d| d.as_secs() as i64)
    .unwrap_or(0);
  let diff = secs - now_secs;
  if diff <= 60 {
    return Some("即将重置".to_string());
  }
  let mins = (diff + 59) / 60;
  if mins < 60 {
    return Some(format!("约 {mins} 分钟后重置"));
  }
  let hours = mins / 60;
  if hours < 24 {
    return Some(format!("约 {hours} 小时后重置"));
  }
  let days = (hours + 11) / 24;
  Some(format!("约 {days} 天后重置"))
}

fn map_muse_subscription_value(s: &Value) -> Option<MuseAccountStatus> {
  let u = s.get("usage")?.as_object()?;
  if is_error(s.get("usage")?) { return None; }
  let sub_type = s
    .get("subscriptionType")
    .or_else(|| s.get("subscription_type"))
    .and_then(|v| v.as_str())
    .unwrap_or("");
  let tier_name = s
    .get("tier")
    .and_then(|t| t.get("name"))
    .and_then(|v| v.as_str())
    .map(str::trim)
    .filter(|t| !t.is_empty());
  let plan_label = s
    .get("usageRowLabel")
    .or_else(|| s.get("usage_row_label"))
    .and_then(|v| v.as_str())
    .map(str::trim)
    .filter(|t| !t.is_empty())
    .or(tier_name)
    .unwrap_or(match sub_type {
      "PAID" => "订阅版",
      "COMPLIMENTARY" => "赠送版",
      "FREE" => "免费版",
      _ => "基础额度",
    })
    .to_string();

  let state_str = u.get("state").and_then(|v| v.as_str()).unwrap_or("");
  let q_status = u
    .get("quotaStatus")
    .or_else(|| u.get("quota_status"))
    .and_then(|v| v.as_str())
    .unwrap_or("");
  let percent = u.get("percentUsed").or_else(|| u.get("percent_used"));
  let raw_pct = percent.and_then(Value::as_f64);
  if percent.is_some_and(|v| !v.is_null()) && raw_pct.is_none() { return None; }
  if raw_pct.is_none() && state_str != "UNLIMITED"
    && !matches!(q_status, "NORMAL" | "LOW" | "DEPLETED") {
    return None;
  }
  let plan_used_percent = if state_str != "UNLIMITED" {
    if let Some(p) = raw_pct.filter(|p| p.is_finite()) {
      Some(p.round().clamp(0.0, 100.0) as u8)
    } else if q_status == "DEPLETED" {
      Some(100)
    } else {
      None
    }
  } else {
    None
  };

  let raw_val = s
    .get("usageRowValueLabel")
    .or_else(|| s.get("usage_row_value_label"))
    .and_then(|v| v.as_str())
    .map(str::trim)
    .filter(|t| !t.is_empty())
    .map(ToString::to_string);
  let plan_value = raw_val.unwrap_or_else(|| {
    if state_str == "UNLIMITED" {
      "无限额度".to_string()
    } else if let Some(up) = plan_used_percent {
      format!("已使用 {up}%")
    } else if q_status == "DEPLETED" {
      "已用尽".to_string()
    } else if q_status == "LOW" {
      "额度偏低".to_string()
    } else {
      "额度充足".to_string()
    }
  });

  let mut plan_subtext = s
    .get("statusSubtitle")
    .or_else(|| s.get("status_subtitle"))
    .or_else(|| s.get("usageRowFooter"))
    .or_else(|| s.get("usage_row_footer"))
    .and_then(|v| v.as_str())
    .map(str::trim)
    .filter(|t| !t.is_empty())
    .map(ToString::to_string);
  if plan_subtext.is_none() {
    if let Some(ts) = u
      .get("resetsAt")
      .or_else(|| u.get("resets_at"))
      .and_then(|v| v.as_f64())
    {
      plan_subtext = format_muse_reset_epoch(ts);
    }
  }

  let topup_val = s
    .get("topupRowValueLabel")
    .or_else(|| s.get("topup_row_value_label"))
    .and_then(|v| v.as_str())
    .map(str::trim)
    .filter(|t| !t.is_empty())
    .map(ToString::to_string);
  let topup_bal = s
    .get("topupBalance")
    .or_else(|| s.get("topup_balance"))
    .and_then(|v| v.as_f64());
  let topup_tot = s
    .get("topupTotal")
    .or_else(|| s.get("topup_total"))
    .and_then(|v| v.as_f64());

  let (extra_label, extra_value, extra_subtext, extra_used_percent) =
    if topup_val.is_some() || topup_tot.is_some_and(|t| t > 0.0) {
      let label = s
        .get("topupRowLabel")
        .or_else(|| s.get("topup_row_label"))
        .and_then(|v| v.as_str())
        .map(str::trim)
        .filter(|t| !t.is_empty())
        .unwrap_or("额外的使用额度")
        .to_string();
      let used_pct = topup_tot
        .filter(|t| *t > 0.0)
        .zip(topup_bal)
        .map(|(t, b)| (((t - b) / t) * 100.0).round().clamp(0.0, 100.0) as u8);
      let val = topup_val.or_else(|| used_pct.map(|p| format!("已使用 {p}%")));
      (Some(label), val, Some("从不过期".to_string()), used_pct)
    } else {
      (None, None, None, None)
    };

  let rem_pct = plan_used_percent.map(|p| 100u8.saturating_sub(p));
  let detail = QuotaDetail {
    plan_label,
    plan_value: plan_value.clone(),
    plan_subtext,
    plan_used_percent,
    extra_label,
    extra_value,
    extra_subtext,
    extra_used_percent,
  };
  Some(MuseAccountStatus::Updated(plan_value, rem_pct, detail))
}

fn find_muse_sub_in_value(val: &Value, depth: u8) -> Option<MuseAccountStatus> {
  if depth > 4 || is_error(val) {
    return None;
  }
  if let Some(found) = map_muse_subscription_value(val) {
    return Some(found);
  }
  match val {
    Value::Object(map) => {
      for child in map.values() {
        if let Some(found) = find_muse_sub_in_value(child, depth + 1) {
          return Some(found);
        }
      }
    }
    Value::Array(arr) => {
      for child in arr {
        if let Some(found) = find_muse_sub_in_value(child, depth + 1) {
          return Some(found);
        }
      }
    }
    _ => {}
  }
  None
}
