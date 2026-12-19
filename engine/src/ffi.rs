//! C ABI for the embedded iOS build.
//!
//! Swift calls `hoshino_core_init(dataDir, sink)` once, then sends requests with
//! `hoshino_core_call(json)`. Everything the engine emits (responses and
//! events: ready/log/progress/two_factor/max_certs) arrives at `sink` as one
//! JSON line per call, exactly like the PC's stdout protocol.

use std::ffi::{c_char, c_int, CStr};
use std::path::PathBuf;
use std::sync::{Arc, OnceLock};

use serde_json::json;

use crate::state::Engine;
use crate::{handlers, mock, proto};

struct FfiState {
    rt: tokio::runtime::Runtime,
    engine: Arc<Engine>,
}

static STATE: OnceLock<FfiState> = OnceLock::new();
static VERSION: &[u8] = concat!(env!("CARGO_PKG_VERSION"), "\0").as_bytes();

/// Engine version as a static C string.
#[unsafe(no_mangle)]
pub extern "C" fn hoshino_core_version() -> *const c_char {
    VERSION.as_ptr() as *const c_char
}

/// Initialise the embedded engine.
///
/// * `data_dir` - writable directory (app Documents/hoshino-core) for anisette
///   state, certificates and temporary files.
/// * `sink` - callback receiving every emitted JSON line.
///
/// Returns 0 on success (also when already initialised).
///
/// # Safety
/// `data_dir` must be a valid NUL-terminated UTF-8 string; `sink` must stay
/// valid for the lifetime of the process.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hoshino_core_init(
    data_dir: *const c_char,
    sink: Option<unsafe extern "C" fn(*const c_char)>,
) -> c_int {
    if STATE.get().is_some() {
        return 0;
    }
    if data_dir.is_null() {
        return -1;
    }
    let dir = match unsafe { CStr::from_ptr(data_dir) }.to_str() {
        Ok(s) => s.to_string(),
        Err(_) => return -2,
    };
    if let Some(cb) = sink {
        proto::set_sink(cb);
    }
    crate::init_runtime();
    let path = PathBuf::from(dir);
    let _ = std::fs::create_dir_all(&path);
    let rt = match tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
    {
        Ok(r) => r,
        Err(_) => return -3,
    };
    let engine = Arc::new(Engine::new(path, false));
    if STATE.set(FfiState { rt, engine }).is_err() {
        return 0;
    }
    proto::emit(json!({
        "event": "ready",
        "version": env!("CARGO_PKG_VERSION"),
        "mock": false,
        "embedded": true,
    }));
    0
}

/// Queue one request (`{"id":1,"method":"...","params":{...}}`).
///
/// Returns 0 when queued, negative on invalid input. The matching response
/// (`{"id":1,"ok":true,"result":...}`) and all events are delivered through the
/// sink callback from a background thread.
///
/// # Safety
/// `req_json` must be a valid NUL-terminated UTF-8 string for the duration of the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn hoshino_core_call(req_json: *const c_char) -> c_int {
    let Some(state) = STATE.get() else {
        return -1;
    };
    if req_json.is_null() {
        return -2;
    }
    let text = match unsafe { CStr::from_ptr(req_json) }.to_str() {
        Ok(s) => s,
        Err(_) => return -3,
    };
    let req: proto::Request = match serde_json::from_str(text) {
        Ok(r) => r,
        Err(e) => {
            proto::emit_log("error", &format!("Yêu cầu không hợp lệ: {e}"));
            return -4;
        }
    };
    let engine = state.engine.clone();
    state.rt.spawn(async move {
        let id = req.id;
        let result = if engine.mock {
            mock::handle(&engine, &req.method, req.params).await
        } else {
            handlers::handle(&engine, &req.method, req.params).await
        };
        match result {
            Ok(value) => proto::respond_ok(id, value),
            Err(err) => proto::respond_err(id, &err),
        }
    });
    0
}
