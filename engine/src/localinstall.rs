//! Resilient on-device installer (iPhone).
//!
//! `isideload::sideload::install::install_app` uploads the signed `.app`
//! through AFC in 1 MB writes on a single connection. That is fine over USB,
//! but the on-device transport is a loopback WireGuard tunnel: a dropped packet
//! burst or a rekey mid-upload kills the connection and the whole install
//! fails with a TLS socket error.
//!
//! This module does the same job with recovery built in:
//!   * a unique staging directory per install (`PublicStaging/hoshino-<ts>`),
//!   * smaller AFC writes (128 KB) with a timeout on every operation,
//!   * **byte-level resume**: the device's own file size (`stFileInfo`) is the
//!     source of truth, so after a dropped connection we reopen the partial
//!     file in read/write mode, seek to the confirmed offset and keep going —
//!     even a single huge binary makes forward progress on every attempt,
//!   * reconnects with growing back-off until the transfer completes (stops
//!     early when several attempts in a row make no progress),
//!   * a final size check of every uploaded file before installing,
//!   * retries the installation_proxy step and reports its percentage,
//!   * clear, actionable errors for out-of-space / permission problems,
//!   * progress + throughput lines (`proto::emit_log`) for the UI status bar.

use std::collections::{HashMap, HashSet};
use std::future::Future;
use std::io::SeekFrom;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use idevice::IdeviceError;
use idevice::IdeviceService;
use idevice::afc::AfcClient;
use idevice::afc::errors::AfcError;
use idevice::afc::opcode::AfcFopenMode;
use idevice::installation_proxy::InstallationProxyClient;
use tokio::io::AsyncSeekExt;

use crate::ondevice::DeviceProvider;
use crate::proto::{self, EErr};

/// Size of a single AFC write packet. Smaller than the 1 MB used over USB so
/// each burst is short and a failure only costs one round-trip.
const CHUNK: usize = 128 * 1024;
/// Hard cap on reconnect attempts for the whole upload.
const MAX_ATTEMPTS: usize = 40;
/// Give up when this many attempts in a row transfer no new byte.
const MAX_STALLED: usize = 6;
const INSTALL_ATTEMPTS: usize = 4;
const OP_TIMEOUT: Duration = Duration::from_secs(25);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(12);
const INSTALL_TIMEOUT: Duration = Duration::from_secs(300);
/// Minimum interval between "Đang truyền IPA: x/y MB" status lines.
const LOG_INTERVAL: Duration = Duration::from_millis(1500);

enum OpError {
    /// Connection-level problem: drop the AFC connection, reconnect, resume.
    Transient(String),
    /// Retrying cannot help (out of space, permission denied, local I/O…).
    Fatal(EErr),
}

fn is_transient(e: &IdeviceError) -> bool {
    matches!(
        e,
        IdeviceError::Socket(_)
            | IdeviceError::Rustls(_)
            | IdeviceError::Timeout
            | IdeviceError::NoEstablishedConnection
    )
}

/// Maps a device error to either a retryable disconnect or a final message.
fn classify(e: &IdeviceError, what: &str) -> OpError {
    match e {
        IdeviceError::Afc(AfcError::NoSpaceLeft) => OpError::Fatal(EErr::new(
            "device_coms",
            format!(
                "{what}: iPhone đã hết dung lượng trống. Hãy xoá bớt ứng dụng/dữ liệu rồi thử lại. ({e})"
            ),
        )),
        IdeviceError::Afc(AfcError::PermDenied) => OpError::Fatal(EErr::new(
            "device_coms",
            format!(
                "{what}: iPhone từ chối quyền ghi vào PublicStaging (PermDenied). Hãy mở khoá máy rồi thử lại. ({e})"
            ),
        )),
        _ if is_transient(e) => OpError::Transient(format!("{what}: {e}")),
        _ => OpError::Fatal(EErr::new("device_coms", format!("{what}: {e}"))),
    }
}

/// Awaits an AFC operation with a timeout and classifies its error.
async fn run_op<F, T>(fut: F, what: &str) -> Result<T, OpError>
where
    F: Future<Output = Result<T, IdeviceError>>,
{
    match tokio::time::timeout(OP_TIMEOUT, fut).await {
        Ok(Ok(v)) => Ok(v),
        Ok(Err(e)) => Err(classify(&e, what)),
        Err(_) => Err(OpError::Transient(format!("{what}: hết thời gian chờ"))),
    }
}

fn sleep_ms(ms: u64) -> tokio::time::Sleep {
    tokio::time::sleep(Duration::from_millis(ms))
}

fn backoff_ms(attempt: usize) -> u64 {
    (300 * attempt as u64).min(2500)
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
        let meta = std::fs::symlink_metadata(&path).map_err(|e| {
            EErr::new("filesystem", format!("Không đọc được {}: {e}", path.display()))
        })?;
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

/// Upload bookkeeping shared across reconnects. `uploaded` counts every byte
/// the device has confirmed (completed files + partial progress of the file
/// currently in flight), so progress never jumps backwards unless the device
/// itself lost data.
struct UploadState {
    total: u64,
    uploaded: u64,
    done: HashSet<String>,
    /// Bytes confirmed on the device for files that are not complete yet.
    partial: HashMap<String, u64>,
    started: Instant,
    last_log: Instant,
}

impl UploadState {
    fn pct(&self) -> u32 {
        ((self.uploaded as f64 / self.total.max(1) as f64) * 70.0).min(70.0) as u32
    }

    fn set_partial(&mut self, rel: &str, bytes: u64) {
        let prev = self.partial.insert(rel.to_string(), bytes).unwrap_or(0);
        self.uploaded = self.uploaded.saturating_sub(prev) + bytes;
    }

    fn complete_file(&mut self, rel: &str, size: u64) {
        let prev = self.partial.remove(rel).unwrap_or(0);
        self.uploaded = self.uploaded.saturating_sub(prev) + size;
        self.done.insert(rel.to_string());
    }

    /// Marks a previously "done" file as incomplete, with `from` bytes on the
    /// device that are known to be good.
    fn reopen_file(&mut self, rel: &str, size: u64, from: u64) {
        if self.done.remove(rel) {
            self.uploaded = self.uploaded.saturating_sub(size);
        }
        let prev = self.partial.remove(rel).unwrap_or(0);
        self.uploaded = self.uploaded.saturating_sub(prev);
        if from > 0 {
            self.partial.insert(rel.to_string(), from);
            self.uploaded += from;
        }
    }

    fn all_done(&self, entries: &[Entry]) -> bool {
        entries
            .iter()
            .filter(|e| !e.dir)
            .all(|e| self.done.contains(&e.rel))
    }

    /// Reports progress and emits a throttled throughput log line.
    fn tick(&mut self, progress: &(dyn Fn(u32) + Send + Sync)) {
        progress(self.pct());
        if self.last_log.elapsed() >= LOG_INTERVAL {
            let secs = self.started.elapsed().as_secs_f64().max(0.001);
            let mb = self.uploaded as f64 / 1_048_576.0;
            let total_mb = self.total.max(1) as f64 / 1_048_576.0;
            proto::emit_log(
                "info",
                &format!(
                    "Đang truyền IPA: {:.1}/{:.1} MB ({}%) · {:.1} MB/s",
                    mb,
                    total_mb,
                    (mb / total_mb * 100.0).min(100.0) as u32,
                    mb / secs
                ),
            );
            self.last_log = Instant::now();
        }
    }
}

/// Creates a directory on the device; an already existing directory is fine.
async fn ensure_dir(afc: &mut AfcClient, path: &str) -> Result<(), OpError> {
    match tokio::time::timeout(OP_TIMEOUT, afc.mk_dir(path.to_string())).await {
        Ok(Ok(())) => Ok(()),
        Ok(Err(IdeviceError::Afc(AfcError::ObjectExists))) => Ok(()),
        Ok(Err(e)) => Err(classify(&e, "tạo thư mục trên iPhone")),
        Err(_) => Err(OpError::Transient("tạo thư mục trên iPhone: hết thời gian chờ".into())),
    }
}

/// Size of a file on the device, straight from AFC's raw `stFileInfo`.
/// `Ok(None)` means the file does not exist (or has no size attribute).
async fn device_file_size(afc: &mut AfcClient, path: &str) -> Result<Option<u64>, OpError> {
    match tokio::time::timeout(OP_TIMEOUT, afc.get_file_info_raw(path.to_string())).await {
        Ok(Ok(map)) => Ok(map.get("st_size").and_then(|s| s.parse::<u64>().ok())),
        Ok(Err(IdeviceError::Afc(_))) => Ok(None),
        Ok(Err(e)) => Err(classify(&e, "kiểm tra tệp trên iPhone")),
        Err(_) => Err(OpError::Transient("kiểm tra tệp trên iPhone: hết thời gian chờ".into())),
    }
}

/// Uploads one file to `path` on the device, resuming at the byte offset the
/// device already has when possible. On a connection error the bytes written
/// so far stay recorded in `state.partial`; the next pass asks the device for
/// the real file size and continues from there.
async fn write_entry_file(
    afc: &mut AfcClient,
    entry: &Entry,
    path: &str,
    state: &mut UploadState,
    progress: &(dyn Fn(u32) + Send + Sync),
) -> Result<(), OpError> {
    let data = std::fs::read(&entry.local).map_err(|e| {
        OpError::Fatal(EErr::new(
            "filesystem",
            format!("Không đọc được {}: {e}", entry.local.display()),
        ))
    })?;
    let size = data.len() as u64;
    let mut want = state.partial.get(&entry.rel).copied().unwrap_or(0).min(size);

    // The device's own file size is authoritative: it may be behind our
    // bookkeeping (lost tail) or ahead of it (a write we timed out on did
    // land after all).
    if want > 0 {
        match device_file_size(afc, path).await? {
            Some(dev) if dev == size => {
                state.complete_file(&entry.rel, size);
                state.tick(progress);
                return Ok(());
            }
            // Behind (lost tail): continue from there. Ahead or missing:
            // start over so the file is truncated to its real length.
            Some(dev) if dev < size => want = dev,
            _ => want = 0,
        }
    }

    loop {
        let mode = if want > 0 { AfcFopenMode::Rw } else { AfcFopenMode::WrOnly };
        let mut fh = match run_op(afc.open(path.to_string(), mode), "mở tệp trên iPhone").await {
            Ok(fh) => fh,
            Err(OpError::Transient(m)) => return Err(OpError::Transient(m)),
            Err(OpError::Fatal(e)) => {
                if want > 0 {
                    // Resuming was refused: rewrite this file from scratch.
                    proto::emit_log(
                        "warn",
                        &format!("Không mở tiếp được {} ({}), truyền lại từ đầu.", entry.rel, e.message),
                    );
                    want = 0;
                    state.set_partial(&entry.rel, 0);
                    continue;
                }
                return Err(OpError::Fatal(e));
            }
        };

        let start = if want > 0 {
            match tokio::time::timeout(OP_TIMEOUT, fh.seek(SeekFrom::Start(want))).await {
                Ok(Ok(pos)) => pos.min(want),
                Ok(Err(e)) => {
                    proto::emit_log(
                        "warn",
                        &format!("Không tua được tệp {} ({e}), truyền lại từ đầu.", entry.rel),
                    );
                    drop(fh);
                    want = 0;
                    state.set_partial(&entry.rel, 0);
                    continue;
                }
                Err(_) => {
                    drop(fh);
                    return Err(OpError::Transient(
                        "tìm vị trí ghi trên tệp: hết thời gian chờ".into(),
                    ));
                }
            }
        } else {
            0
        };

        let mut written = start;
        state.set_partial(&entry.rel, written);
        state.tick(progress);

        let mut write_err: Option<OpError> = None;
        for chunk in data[written as usize..].chunks(CHUNK) {
            match tokio::time::timeout(OP_TIMEOUT, fh.write_entire(chunk)).await {
                Ok(Ok(())) => {
                    written += chunk.len() as u64;
                    state.set_partial(&entry.rel, written);
                    state.tick(progress);
                }
                Ok(Err(e)) => {
                    write_err = Some(classify(&e, &format!("ghi {}", entry.rel)));
                    break;
                }
                Err(_) => {
                    write_err = Some(OpError::Transient(format!(
                        "ghi {}: hết thời gian chờ",
                        entry.rel
                    )));
                    break;
                }
            }
        }
        if let Some(err) = write_err {
            // `fh` is dropped with the broken connection; the next pass asks
            // the device how much of this file actually arrived.
            return Err(err);
        }

        match run_op(fh.close(), "đóng tệp trên iPhone").await {
            Ok(()) => {
                state.complete_file(&entry.rel, size);
                state.tick(progress);
            }
            Err(OpError::Transient(m)) => return Err(OpError::Transient(m)),
            Err(OpError::Fatal(e)) => {
                // All bytes were acknowledged; let the verification pass
                // decide whether the file is really intact.
                proto::emit_log(
                    "warn",
                    &format!("Đóng tệp {} lỗi ({}), sẽ kiểm tra lại.", entry.rel, e.message),
                );
                state.complete_file(&entry.rel, size);
            }
        }
        return Ok(());
    }
}

/// One connection's worth of work: create dirs, upload every file that is not
/// complete yet (resuming at the device's confirmed size), then verify sizes.
/// Returns `Ok(())` either when everything is uploaded or when the connection
/// is still healthy but some file turned out short (caller loops again).
async fn upload_pass(
    afc: &mut AfcClient,
    entries: &[Entry],
    staging_root: &str,
    staging_app: &str,
    state: &mut UploadState,
    progress: &(dyn Fn(u32) + Send + Sync),
) -> Result<(), OpError> {
    ensure_dir(afc, staging_root).await?;
    ensure_dir(afc, staging_app).await?;

    for entry in entries {
        if state.done.contains(&entry.rel) {
            continue;
        }
        let path = format!("{staging_root}/{}", entry.rel);
        if entry.dir {
            ensure_dir(afc, &path).await?;
            state.done.insert(entry.rel.clone());
            continue;
        }
        write_entry_file(afc, entry, &path, state, progress).await?;
    }

    // Verification pass: every completed file must have the exact local size.
    for entry in entries.iter().filter(|e| !e.dir) {
        if !state.done.contains(&entry.rel) {
            continue;
        }
        let path = format!("{staging_root}/{}", entry.rel);
        match device_file_size(afc, &path).await? {
            Some(dev) if dev == entry.size => {}
            other => {
                let dev = match other {
                    Some(d) if d < entry.size => d,
                    _ => 0,
                };
                proto::emit_log(
                    "warn",
                    &format!(
                        "Tệp {} trên iPhone chưa đủ ({}/{} byte), truyền bù…",
                        entry.rel, dev, entry.size
                    ),
                );
                state.reopen_file(&entry.rel, entry.size, dev);
            }
        }
    }
    Ok(())
}

/// Removes a staging directory, reusing the live connection when there is one.
async fn cleanup_staging(client: Option<AfcClient>, provider: &DeviceProvider, staging_root: &str) {
    let mut c = match client {
        Some(c) => c,
        None => match tokio::time::timeout(CONNECT_TIMEOUT, AfcClient::connect(provider)).await {
            Ok(Ok(c)) => c,
            _ => return,
        },
    };
    let _ = tokio::time::timeout(OP_TIMEOUT, c.remove_all(staging_root.to_string())).await;
}

/// Deletes staging folders left behind by earlier failed installs.
async fn purge_old_staging(afc: &mut AfcClient, keep: &str) {
    let names = match tokio::time::timeout(OP_TIMEOUT, afc.list_dir("PublicStaging")).await {
        Ok(Ok(v)) => v,
        _ => return,
    };
    for name in names {
        if !name.starts_with("hoshino-") || name == keep {
            continue;
        }
        let path = format!("PublicStaging/{name}");
        let _ = tokio::time::timeout(OP_TIMEOUT, afc.remove_all(path)).await;
    }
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
    let staging_name = format!("hoshino-{ts}");
    let staging_root = format!("PublicStaging/{staging_name}");
    let staging_app = format!("{staging_root}/{app_dir}");

    let mut entries: Vec<Entry> = Vec::new();
    let total = collect(signed_dir, &app_dir, &mut entries)?.max(1);
    let file_count = entries.iter().filter(|e| !e.dir).count();
    proto::emit_log(
        "info",
        &format!(
            "Chuẩn bị truyền {} tệp ({:.1} MB) qua AFC (tự nối lại & truyền tiếp nếu đứt)…",
            file_count,
            total as f64 / 1_048_576.0
        ),
    );

    let mut state = UploadState {
        total,
        uploaded: 0,
        done: HashSet::new(),
        partial: HashMap::new(),
        started: Instant::now(),
        last_log: Instant::now() - Duration::from_secs(10),
    };

    let mut client: Option<AfcClient> = None;
    let mut attempts = 0usize;
    let mut stalled = 0usize;
    let mut last_error = String::new();
    let mut preflight_done = false;
    let mut success = false;

    while !state.all_done(&entries) {
        if attempts >= MAX_ATTEMPTS || stalled >= MAX_STALLED {
            break;
        }
        attempts += 1;
        let before = state.uploaded;

        if client.is_none() {
            match tokio::time::timeout(CONNECT_TIMEOUT, AfcClient::connect(provider)).await {
                Ok(Ok(mut c)) => {
                    if !preflight_done {
                        preflight_done = true;
                        purge_old_staging(&mut c, &staging_name).await;
                        match tokio::time::timeout(OP_TIMEOUT, c.get_device_info_raw()).await {
                            Ok(Ok(map)) => {
                                let free = map
                                    .get("FSFreeBytes")
                                    .and_then(|s| s.parse::<u64>().ok());
                                let cap = map
                                    .get("FSTotalBytes")
                                    .and_then(|s| s.parse::<u64>().ok());
                                if let Some(free) = free {
                                    proto::emit_log(
                                        "info",
                                        &format!(
                                            "iPhone còn trống {:.1} MB{}",
                                            free as f64 / 1_048_576.0,
                                            cap.map(|c| {
                                                format!(" / {:.1} MB", c as f64 / 1_048_576.0)
                                            })
                                            .unwrap_or_default()
                                        ),
                                    );
                                    if free < total {
                                        drop(c);
                                        return Err(EErr::new(
                                            "device_coms",
                                            format!(
                                                "iPhone chỉ còn {:.1} MB trống nhưng cần {:.1} MB để cài. Hãy xoá bớt dữ liệu/ứng dụng rồi thử lại.",
                                                free as f64 / 1_048_576.0,
                                                total as f64 / 1_048_576.0
                                            ),
                                        ));
                                    }
                                    if free < total + 64 * 1024 * 1024 {
                                        proto::emit_log(
                                            "warn",
                                            "Dung lượng trống trên iPhone khá thấp, quá trình cài có thể thất bại.",
                                        );
                                    }
                                }
                            }
                            Ok(Err(e)) => proto::emit_log(
                                "warn",
                                &format!("Không đọc được dung lượng iPhone: {e}"),
                            ),
                            Err(_) => {}
                        }
                    }
                    client = Some(c);
                    proto::emit_log("info", &format!("Đã kết nối AFC (lần {attempts})."));
                }
                Ok(Err(e)) => {
                    last_error = format!("AFC: {e}");
                    proto::emit_log(
                        "warn",
                        &format!("Chưa kết nối được AFC (lần {attempts}): {e}"),
                    );
                    if state.uploaded > before {
                        stalled = 0;
                    } else {
                        stalled += 1;
                    }
                    sleep_ms(backoff_ms(attempts)).await;
                    continue;
                }
                Err(_) => {
                    last_error = "Hết thời gian chờ kết nối AFC".to_string();
                    proto::emit_log(
                        "warn",
                        &format!("Hết thời gian chờ kết nối AFC (lần {attempts})"),
                    );
                    if state.uploaded > before {
                        stalled = 0;
                    } else {
                        stalled += 1;
                    }
                    sleep_ms(backoff_ms(attempts)).await;
                    continue;
                }
            }
        }

        let outcome = {
            let afc = client.as_mut().expect("afc client");
            upload_pass(afc, &entries, &staging_root, &staging_app, &mut state, progress).await
        };
        match outcome {
            Ok(()) => {
                if state.all_done(&entries) {
                    success = true;
                    break;
                }
                // Some files came up short in the verification pass: keep
                // going on the same (still healthy) connection.
                if state.uploaded > before {
                    stalled = 0;
                } else {
                    stalled += 1;
                }
            }
            Err(OpError::Fatal(e)) => {
                cleanup_staging(client.take(), provider, &staging_root).await;
                return Err(e);
            }
            Err(OpError::Transient(msg)) => {
                last_error = msg.clone();
                let after = state.uploaded;
                if after > before {
                    stalled = 0;
                } else {
                    stalled += 1;
                }
                proto::emit_log(
                    "warn",
                    &format!(
                        "Truyền AFC bị ngắt ({msg}) tại {:.1}/{:.1} MB — kết nối lại và truyền tiếp (lần {attempts})…",
                        after as f64 / 1_048_576.0,
                        total as f64 / 1_048_576.0
                    ),
                );
                // Drop the broken connection; the next attempt reconnects and
                // resumes from the device's confirmed file size.
                client = None;
                sleep_ms(backoff_ms(attempts)).await;
            }
        }
    }

    if !success {
        cleanup_staging(client.take(), provider, &staging_root).await;
        return Err(EErr::new(
            "device_coms",
            format!(
                "Truyền IPA sang iPhone thất bại (đã truyền {:.1}/{:.1} MB sau {attempts} lần thử): {}",
                state.uploaded as f64 / 1_048_576.0,
                total as f64 / 1_048_576.0,
                if last_error.is_empty() {
                    "lỗi không rõ".to_string()
                } else {
                    last_error
                }
            ),
        ));
    }

    // Free the AFC connection before talking to installation_proxy.
    drop(client.take());
    let secs = state.started.elapsed().as_secs_f64().max(0.001);
    let mb = state.uploaded as f64 / 1_048_576.0;
    proto::emit_log(
        "info",
        &format!(
            "Đã truyền xong {:.1} MB trong {:.1} s ({:.1} MB/s), bắt đầu cài đặt…",
            mb,
            secs,
            mb / secs
        ),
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
                let last_bucket = AtomicU32::new(0);
                let progress_ref = progress;
                let res = tokio::time::timeout(
                    INSTALL_TIMEOUT,
                    ipc.install_with_callback(
                        staging_app.clone(),
                        Some(options.clone()),
                        |(pct, _)| {
                            let pct = pct.min(100) as u32;
                            let v = 70 + (pct * 30) / 100;
                            progress_ref(v.min(99));
                            let prev = last_bucket.swap(pct / 10, Ordering::Relaxed);
                            if pct > 0 && pct / 10 != prev {
                                proto::emit_log("info", &format!("iPhone đang cài đặt… {pct}%"));
                            }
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
                            &format!(
                                "installation_proxy bị ngắt ({e}), thử lại (lần {})…",
                                attempt + 1
                            ),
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
    cleanup_staging(None, provider, &staging_root).await;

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

#[cfg(test)]
mod tests {
    use super::*;

    fn entries(spec: &[(&str, u64)]) -> Vec<Entry> {
        spec.iter()
            .map(|(rel, size)| Entry {
                local: PathBuf::from(rel),
                rel: rel.to_string(),
                dir: false,
                size: *size,
            })
            .collect()
    }

    fn fresh_state(total: u64) -> UploadState {
        UploadState {
            total,
            uploaded: 0,
            done: HashSet::new(),
            partial: HashMap::new(),
            started: Instant::now(),
            last_log: Instant::now(),
        }
    }

    #[test]
    fn progress_accounting_survives_restarts() {
        let es = entries(&[("a", 1000), ("b", 3000)]);
        let mut s = fresh_state(4000);
        s.set_partial("a", 400);
        assert_eq!(s.uploaded, 400);
        s.set_partial("a", 1000);
        assert_eq!(s.uploaded, 1000);
        s.complete_file("a", 1000);
        assert_eq!(s.uploaded, 1000);
        assert!(s.done.contains("a"));
        s.set_partial("b", 1500);
        assert_eq!(s.uploaded, 2500);
        // Device lost part of b -> resume from 900.
        s.set_partial("b", 900);
        assert_eq!(s.uploaded, 1900);
        // Verification says a is short -> re-upload the tail from 600.
        s.reopen_file("a", 1000, 600);
        assert!(!s.done.contains("a"));
        assert_eq!(s.uploaded, 900 + 600);
        // Restart b from scratch.
        s.reopen_file("b", 3000, 0);
        assert_eq!(s.uploaded, 600);
        assert!(!s.all_done(&es));
        s.complete_file("a", 1000);
        s.complete_file("b", 3000);
        assert_eq!(s.uploaded, 4000);
        assert!(s.all_done(&es));
        assert_eq!(s.pct(), 70);
    }

    #[test]
    fn collect_orders_dirs_before_children() {
        let dir = std::env::temp_dir().join(format!("hoshino-collect-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(dir.join("App.app/Frameworks/X.framework")).unwrap();
        std::fs::write(dir.join("App.app/Info.plist"), b"plist").unwrap();
        std::fs::write(dir.join("App.app/Frameworks/X.framework/X"), b"12345").unwrap();
        let mut out = Vec::new();
        let total = collect(&dir.join("App.app"), "App.app", &mut out).unwrap();
        let rels: Vec<&str> = out.iter().map(|e| e.rel.as_str()).collect();
        assert_eq!(
            rels,
            vec![
                "App.app/Frameworks",
                "App.app/Frameworks/X.framework",
                "App.app/Frameworks/X.framework/X",
                "App.app/Info.plist"
            ]
        );
        assert_eq!(total, 10);
        let _ = std::fs::remove_dir_all(&dir);
    }
}
