//! Resilient on-device installer (iPhone).
//!
//! `isideload::sideload::install::install_app` uploads the signed `.app`
//! through AFC in 1 MB writes on a single connection. That is fine over USB,
//! but the on-device transport is a loopback WireGuard tunnel: a dropped packet
//! burst or a rekey mid-upload kills the connection and the whole install
//! fails with a TLS socket error.
//!
//! This module does the same job with recovery built in:
//!   * a unique staging directory per attempt (`PublicStaging/hoshino-<ts>`),
//!   * smaller AFC writes (256 KB) with a timeout on every operation,
//!   * reconnects and resumes file-by-file when the connection drops,
//!   * retries the installation_proxy step.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use idevice::IdeviceError;
use idevice::IdeviceService;
use idevice::afc::AfcClient;
use idevice::afc::opcode::AfcFopenMode;
use idevice::installation_proxy::InstallationProxyClient;

use crate::ondevice::DeviceProvider;
use crate::proto::{self, EErr};

/// Size of a single AFC write. Smaller than the 1 MB used over USB so each
/// burst is short and a failure only costs one chunk round-trip.
const CHUNK: usize = 256 * 1024;
const UPLOAD_ATTEMPTS: usize = 6;
const INSTALL_ATTEMPTS: usize = 3;
const OP_TIMEOUT: Duration = Duration::from_secs(40);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(20);
const INSTALL_TIMEOUT: Duration = Duration::from_secs(300);

fn is_transient(e: &IdeviceError) -> bool {
    matches!(
        e,
        IdeviceError::Socket(_)
            | IdeviceError::Rustls(_)
            | IdeviceError::Timeout
            | IdeviceError::NoEstablishedConnection
    )
}

struct Entry {
    local: PathBuf,
    /// Path relative to the staging directory (using '/').
    rel: String,
    dir: bool,
    size: u64,
}

fn collect(dir: &Path, rel_prefix: &str, out: &mut Vec<Entry>) -> Result<u64, EErr> {
    let mut total = 0u64;
    let rd = std::fs::read_dir(dir)
        .map_err(|e| EErr::new("filesystem", format!("Không đọc được {}: {e}", dir.display())))?;
    let mut children: Vec<PathBuf> = Vec::new();
    for item in rd {
        let item = item.map_err(|e| EErr::new("filesystem", format!("Lỗi đọc thư mục: {e}")))?;
        children.push(item.path());
    }
    children.sort();
    for path in children {
        let name = path
            .file_name()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        if name.is_empty() || name == "." || name == ".." {
            continue;
        }
        let rel = format!("{rel_prefix}/{name}");
        let meta = std::fs::symlink_metadata(&path)
            .map_err(|e| EErr::new("filesystem", format!("Không đọc được {}: {e}", path.display())))?;
        if meta.is_dir() {
            out.push(Entry { local: path.clone(), rel: rel.clone(), dir: true, size: 0 });
            total += collect(&path, &rel, out)?;
        } else if meta.is_file() {
            out.push(Entry { local: path, rel, dir: false, size: meta.len() });
            total += meta.len();
        }
    }
    Ok(total)
}

fn sleep_ms(ms: u64) -> tokio::time::Sleep {
    tokio::time::sleep(Duration::from_millis(ms))
}

/// Upload `signed_dir` (a `.app` bundle directory) and install it.
/// `progress` receives 0..100 (0..70 upload, 70..100 install).
pub async fn install_on_device(
    provider: &DeviceProvider,
    signed_dir: &Path,
    progress: &(dyn Fn(u32) + Send + Sync),
) -> Result<(), EErr> {
    let app_dir = signed_dir
        .file_name()
        .map(|s| s.to_string_lossy().to_string())
        .filter(|s| !s.is_empty())
        .ok_or_else(|| EErr::new("filesystem", "Đường dẫn ứng dụng đã ký không hợp lệ."))?;

    let ts = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_millis())
        .unwrap_or(0);
    let staging_root = format!("PublicStaging/hoshino-{ts}");
    let staging_app = format!("{staging_root}/{app_dir}");

    let mut entries: Vec<Entry> = Vec::new();
    let total = collect(signed_dir, &app_dir, &mut entries)?.max(1);
    let file_count = entries.iter().filter(|e| !e.dir).count();
    proto::emit_log(
        "info",
        &format!(
            "Chuẩn bị truyền {} tệp ({:.1} MB) qua AFC…",
            file_count,
            total as f64 / 1_048_576.0
        ),
    );

    let mut done: HashSet<String> = HashSet::new();
    let mut uploaded: u64 = 0u64;
    let mut client: Option<AfcClient> = None;
    let mut last_error: Option<String> = None;
    let mut uploaded_all = false;

    for attempt in 1..=UPLOAD_ATTEMPTS {
        // (Re)connect to AFC.
        if client.is_none() {
            match tokio::time::timeout(CONNECT_TIMEOUT, AfcClient::connect(provider)).await {
                Ok(Ok(c)) => {
                    client = Some(c);
                    proto::emit_log("info", &format!("Đã kết nối AFC (lần {attempt})."));
                }
                Ok(Err(e)) => {
                    last_error = Some(format!("AFC: {e}"));
                    proto::emit_log(
                        "warn",
                        &format!("Chưa kết nối được AFC (lần {attempt}): {e}"),
                    );
                    sleep_ms(600 * attempt as u64).await;
                    continue;
                }
                Err(_) => {
                    last_error = Some("Hết thời gian chờ kết nối AFC".to_string());
                    sleep_ms(600 * attempt as u64).await;
                    continue;
                }
            }
        }
        let afc = client.as_mut().expect("afc client");

        // Staging root (may already exist after a reconnect).
        let _ = tokio::time::timeout(OP_TIMEOUT, afc.mk_dir(staging_root.clone())).await;
        let _ = tokio::time::timeout(OP_TIMEOUT, afc.mk_dir(staging_app.clone())).await;

        let mut failed: Option<String> = None;
        for entry in &entries {
            if done.contains(&entry.rel) {
                continue;
            }
            if entry.dir {
                let path = format!("{staging_root}/{}", entry.rel);
                match tokio::time::timeout(OP_TIMEOUT, afc.mk_dir(path)).await {
                    Ok(Ok(())) | Ok(Err(_)) => {
                        // Existing directories are fine.
                        done.insert(entry.rel.clone());
                    }
                    Err(_) => {
                        failed = Some(format!("Hết thời gian tạo thư mục {}", entry.rel));
                        break;
                    }
                }
                continue;
            }
            let data = std::fs::read(&entry.local).map_err(|e| {
                EErr::new(
                    "filesystem",
                    format!("Không đọc được {}: {e}", entry.local.display()),
                )
            })?;
            let path = format!("{staging_root}/{}", entry.rel);
            let res: Result<(), String> = match tokio::time::timeout(
                OP_TIMEOUT,
                afc.open(path.clone(), AfcFopenMode::WrOnly),
            )
            .await
            {
                Ok(Ok(mut fh)) => {
                    let mut write_err: Option<String> = None;
                    for chunk in data.chunks(CHUNK) {
                        match tokio::time::timeout(OP_TIMEOUT, fh.write_entire(chunk)).await {
                            Ok(Ok(())) => {}
                            Ok(Err(e)) => {
                                write_err = Some(format!("ghi {}: {e}", entry.rel));
                                break;
                            }
                            Err(_) => {
                                write_err = Some(format!("ghi {}: hết thời gian chờ", entry.rel));
                                break;
                            }
                        }
                    }
                    if let Some(e) = write_err {
                        Err(e)
                    } else {
                        match tokio::time::timeout(OP_TIMEOUT, fh.close()).await {
                            Ok(Ok(())) => Ok(()),
                            Ok(Err(e)) => Err(format!("đóng {}: {e}", entry.rel)),
                            Err(_) => Err(format!("đóng {}: hết thời gian chờ", entry.rel)),
                        }
                    }
                }
                Ok(Err(e)) => Err(format!("mở {}: {e}", entry.rel)),
                Err(_) => Err(format!("mở {}: hết thời gian chờ", entry.rel)),
            };
            match res {
                Ok(()) => {
                    done.insert(entry.rel.clone());
                    uploaded += data.len() as u64;
                    let pct = ((uploaded as f64 / total as f64) * 70.0).min(70.0) as u32;
                    progress(pct);
                }
                Err(msg) => {
                    failed = Some(msg);
                    break;
                }
            }
        }

        match failed {
            None => {
                uploaded_all = true;
                last_error = None;
                break;
            }
            Some(msg) => {
                proto::emit_log(
                    "warn",
                    &format!(
                        "Truyền AFC bị ngắt ({}), kết nối lại và thử tiếp…",
                        msg
                    ),
                );
                last_error = Some(msg);
                // Drop the broken connection and reconnect on the next attempt.
                client = None;
                uploaded = entries
                    .iter()
                    .filter(|e| !e.dir && done.contains(&e.rel))
                    .map(|e| e.size)
                    .sum();
                let pct = ((uploaded as f64 / total as f64) * 70.0).min(70.0) as u32;
                progress(pct);
                sleep_ms(500 * attempt as u64).await;
            }
        }
    }

    if !uploaded_all {
        // Best-effort cleanup, then report.
        if let Ok(Ok(mut afc)) =
            tokio::time::timeout(CONNECT_TIMEOUT, AfcClient::connect(provider)).await
        {
            let _ = tokio::time::timeout(OP_TIMEOUT, afc.remove_all(staging_root.clone())).await;
        }
        return Err(EErr::new(
            "device_coms",
            format!(
                "Truyền IPA sang iPhone thất bại sau {UPLOAD_ATTEMPTS} lần thử: {}",
                last_error.unwrap_or_else(|| "lỗi không rõ".to_string())
            ),
        ));
    }

    // Free the AFC connection before talking to installation_proxy.
    drop(client);
    proto::emit_log(
        "info",
        &format!("Đã truyền xong {:.1} MB, bắt đầu cài đặt…", uploaded as f64 / 1_048_576.0),
    );
    progress(70);

    let mut options = plist::Dictionary::new();
    options.insert(
        "PackageType".to_string(),
        plist::Value::String("Developer".to_string()),
    );
    let options = plist::Value::Dictionary(options);

    let mut inst_ok = false;
    let mut inst_error: Option<String> = None;
    for attempt in 1..=INSTALL_ATTEMPTS {
        match tokio::time::timeout(CONNECT_TIMEOUT, InstallationProxyClient::connect(provider)).await
        {
            Ok(Ok(mut ipc)) => {
                let progress_ref = progress;
                let res = tokio::time::timeout(
                    INSTALL_TIMEOUT,
                    ipc.install_with_callback(
                        staging_app.clone(),
                        Some(options.clone()),
                        |(pct, _)| {
                            let v = 70 + ((pct.min(100) as u32) * 30) / 100;
                            progress_ref(v.min(99));
                            async {}
                        },
                        (),
                    ),
                )
                .await;
                match res {
                    Ok(Ok(())) => {
                        inst_ok = true;
                        inst_error = None;
                        break;
                    }
                    Ok(Err(e)) if is_transient(&e) && attempt < INSTALL_ATTEMPTS => {
                        proto::emit_log(
                            "warn",
                            &format!("installation_proxy bị ngắt ({e}), thử lại (lần {})…", attempt + 1),
                        );
                        inst_error = Some(format!("{e}"));
                        sleep_ms(800 * attempt as u64).await;
                    }
                    Ok(Err(e)) => {
                        inst_error = Some(format!("{e}"));
                        break;
                    }
                    Err(_) => {
                        inst_error = Some("Hết thời gian chờ iPhone cài đặt".to_string());
                        if attempt < INSTALL_ATTEMPTS {
                            sleep_ms(800 * attempt as u64).await;
                        }
                    }
                }
            }
            Ok(Err(e)) if is_transient(&e) && attempt < INSTALL_ATTEMPTS => {
                proto::emit_log(
                    "warn",
                    &format!("Chưa mở được installation_proxy ({e}), thử lại…"),
                );
                inst_error = Some(format!("{e}"));
                sleep_ms(800 * attempt as u64).await;
            }
            Ok(Err(e)) => {
                inst_error = Some(format!("{e}"));
                break;
            }
            Err(_) => {
                inst_error = Some("Hết thời gian chờ kết nối installation_proxy".to_string());
                if attempt < INSTALL_ATTEMPTS {
                    sleep_ms(800 * attempt as u64).await;
                }
            }
        }
    }

    // Best-effort cleanup of the staging directory.
    if let Ok(Ok(mut afc)) =
        tokio::time::timeout(CONNECT_TIMEOUT, AfcClient::connect(provider)).await
    {
        let _ = tokio::time::timeout(OP_TIMEOUT, afc.remove_all(staging_root.clone())).await;
    }

    if inst_ok {
        progress(100);
        Ok(())
    } else {
        Err(EErr::new(
            "device_coms",
            format!(
                "iPhone không cài được ứng dụng: {}",
                inst_error.unwrap_or_else(|| "lỗi không rõ".to_string())
            ),
        ))
    }
}
