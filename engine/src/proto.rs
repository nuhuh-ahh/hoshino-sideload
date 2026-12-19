use serde::Deserialize;
use serde_json::{json, Value};

#[derive(Deserialize, Debug)]
pub struct Request {
    pub id: u64,
    pub method: String,
    #[serde(default)]
    pub params: Value,
}

/// Error sent back to the UI. `kind` lets the UI pick Vietnamese suggestions.
#[derive(Debug, Clone)]
pub struct EErr {
    pub kind: &'static str,
    pub message: String,
}

impl EErr {
    pub fn new(kind: &'static str, message: impl Into<String>) -> Self {
        Self {
            kind,
            message: message.into(),
        }
    }
    pub fn misc(message: impl Into<String>) -> Self {
        Self::new("misc", message)
    }
}

use std::ffi::{c_char, CString};
use std::sync::OnceLock;

/// Optional callback installed by the embedded (iOS) build. When set, every
/// JSON line is handed to this function instead of stdout.
static SINK: OnceLock<unsafe extern "C" fn(*const c_char)> = OnceLock::new();

/// Install the embedded event sink (call before emitting anything).
pub fn set_sink(cb: unsafe extern "C" fn(*const c_char)) {
    let _ = SINK.set(cb);
}

/// Write one JSON line to stdout - or to the embedded sink when installed.
pub fn emit(value: Value) {
    if let Ok(s) = serde_json::to_string(&value) {
        if let Some(cb) = SINK.get() {
            if let Ok(c) = CString::new(s.as_str()) {
                unsafe { cb(c.as_ptr()) };
                return;
            }
        }
        use std::io::Write;
        let stdout = std::io::stdout();
        let mut lock = stdout.lock();
        let _ = writeln!(lock, "{s}");
        let _ = lock.flush();
    }
}

pub fn emit_log(level: &str, message: &str) {
    emit(json!({ "event": "log", "level": level, "message": message }));
}

pub fn emit_progress(op: &str, phase: &str, value: f32) {
    emit(json!({ "event": "progress", "op": op, "phase": phase, "value": value }));
}

pub fn respond_ok(id: u64, result: Value) {
    emit(json!({ "id": id, "ok": true, "result": result }));
}

pub fn respond_err(id: u64, err: &EErr) {
    emit(json!({ "id": id, "ok": false, "error": err.message, "kind": err.kind }));
}

/// rootcause renders a tree with `● "message"` lines and `├ path:line` location lines.
/// Flatten it into a readable "A → B → C" chain for the UI.
pub fn format_report(report: &rootcause::Report) -> String {
    let dbg = format!("{:?}", report);
    let mut parts: Vec<String> = Vec::new();
    for raw in dbg.lines() {
        let line = raw.trim();
        let rest = if let Some(r) = line.strip_prefix('●') {
            r.trim()
        } else if let Some(r) = line.strip_prefix('├') {
            r.trim()
        } else if let Some(r) = line.strip_prefix('╰') {
            r.trim()
        } else {
            continue;
        };
        if rest.is_empty() {
            continue;
        }
        // Location lines look like "C:\...\file.rs:123" or "/.../file.rs:123"
        // (note: the path may contain spaces, so test the trailing ":line" instead).
        let has_line_suffix = rest
            .rsplit(':')
            .next()
            .map(|s| !s.is_empty() && s.chars().all(|c| c.is_ascii_digit()))
            .unwrap_or(false);
        let looks_like_path = has_line_suffix
            && (rest.starts_with('/')
                || (rest.len() > 3 && rest.as_bytes().get(1) == Some(&b':')));
        if looks_like_path {
            continue;
        }
        let msg = if rest.starts_with('"') {
            match rest[1..].find('"') {
                Some(i) => rest[1..1 + i].to_string(),
                None => rest.trim_matches('"').to_string(),
            }
        } else {
            rest.to_string()
        };
        if msg.is_empty() || parts.last().map(|p| p == &msg).unwrap_or(false) {
            continue;
        }
        parts.push(msg);
    }
    if parts.is_empty() {
        let disp = format!("{}", report);
        return if disp.trim().is_empty() {
            dbg.trim().to_string()
        } else {
            disp.trim().to_string()
        };
    }
    parts.join(" → ")
}

/// Map an isideload/rootcause error to a kind the UI understands.
pub fn classify(report: rootcause::Report) -> EErr {
    let message = format_report(&report);
    let lower = message.to_lowercase();
    let kind = if lower.contains("usbmuxd") || lower.contains("os error 10061") || lower.contains("connection refused") {
        "usbmuxd"
    } else if lower.contains("not enough available app ids") {
        "app_ids_limit"
    } else if lower.contains("maximum number of certificates") || lower.contains("max certs") || lower.contains("max_certs") {
        "certs_limit"
    } else if lower.contains("anisette") {
        "anisette"
    } else if lower.contains("pairing") || lower.contains("invalidhostid") || lower.contains("escrow") || lower.contains("not trusted") {
        "trust"
    } else if lower.contains("password") || lower.contains("authentication") || lower.contains("gsa") || lower.contains("auth") || lower.contains("incorrect") {
        "auth"
    } else if lower.contains("no device") || lower.contains("device not found") {
        "no_device"
    } else {
        "misc"
    };
    EErr { kind, message }
}
