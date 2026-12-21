//! Hoshino engine library: the same core is used by the Windows app
//! (`hoshino-engine.exe`, JSON lines on stdin/stdout) and embedded into
//! Hoshino Mobile on iOS (`libhoshino_engine.a` + C FFI, see `ffi.rs`).

pub mod ffi;
pub mod handlers;
pub mod ipa;
pub mod localinstall;
pub mod logging;
pub mod mock;
pub mod ondevice;
pub mod pairing;
pub mod proto;
pub mod state;

use std::io::BufRead;
use std::path::PathBuf;
use std::sync::Arc;

use serde_json::json;

pub fn default_data_dir() -> PathBuf {
    if let Ok(dir) = std::env::var("HOSHINO_ENGINE_DATA_DIR") {
        if !dir.trim().is_empty() {
            return PathBuf::from(dir);
        }
    }
    if let Ok(appdata) = std::env::var("APPDATA") {
        return PathBuf::from(appdata).join("HoshinoSideload").join("engine");
    }
    PathBuf::from("hoshino-engine-data")
}

/// Install the crypto provider + tracing hooks. Safe to call more than once.
pub fn init_runtime() {
    #[allow(deprecated)]
    let _ = rustls::crypto::ring::default_provider().install_default();
    let _ = isideload::init();
    logging::init();
}

/// PC entry point: JSON-lines protocol over stdin/stdout.
pub fn run_stdio() {
    let args: Vec<String> = std::env::args().collect();

    if args.iter().any(|a| a == "--version") {
        println!("hoshino-engine {}", env!("CARGO_PKG_VERSION"));
        return;
    }

    let mock = args.iter().any(|a| a == "--mock")
        || std::env::var("HOSHINO_ENGINE_MOCK").ok().as_deref() == Some("1");

    init_runtime();

    let data_dir = default_data_dir();
    let _ = std::fs::create_dir_all(&data_dir);

    let rt = tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("failed to start tokio runtime");

    let engine = Arc::new(state::Engine::new(data_dir, mock));

    proto::emit(json!({
        "event": "ready",
        "version": env!("CARGO_PKG_VERSION"),
        "mock": mock,
        "pid": std::process::id(),
    }));

    let stdin = std::io::stdin();
    let mut reader = std::io::BufReader::new(stdin.lock());
    let mut line = String::new();

    loop {
        line.clear();
        match reader.read_line(&mut line) {
            Ok(0) => break, // UI closed the pipe
            Ok(_) => {}
            Err(_) => break,
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            continue;
        }
        let req: proto::Request = match serde_json::from_str(trimmed) {
            Ok(r) => r,
            Err(e) => {
                proto::emit_log("error", &format!("Yêu cầu không hợp lệ: {e}"));
                continue;
            }
        };
        let engine = engine.clone();
        rt.spawn(async move {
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
    }

    // stdin closed: let in-flight tasks finish briefly, then exit.
    rt.shutdown_timeout(std::time::Duration::from_millis(300));
}
