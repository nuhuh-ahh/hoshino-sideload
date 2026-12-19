//! Pairing file generation (lockdown + RPPairing for iOS 17.4+) and automatic
//! placement into apps' Documents folders through House Arrest / AFC.
//! Logic mirrors iloader's pairing.rs (MIT, nab138).

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use idevice::afc::opcode::AfcFopenMode;
use idevice::house_arrest::HouseArrestClient;
use idevice::installation_proxy::InstallationProxyClient;
use idevice::lockdown::LockdownClient;
use crate::ondevice::DeviceProvider;
use idevice::remote_pairing::{RemotePairingLockdownService, RpPairingFile};
use idevice::usbmuxd::UsbmuxdConnection;
use idevice::IdeviceService;
use serde_json::{json, Value};

use crate::handlers::provider_for;
use crate::proto::{self, EErr};
use crate::state::Engine;

pub struct PairingApp {
    pub name: &'static str,
    /// Lower-case substrings matched against the installed bundle id.
    pub hints: &'static [&'static str],
    /// Semicolon-separated paths relative to the app's Documents folder.
    pub paths: &'static str,
}

pub const PAIRING_APPS: &[PairingApp] = &[
    PairingApp {
        name: "SideStore",
        hints: &["com.sidestore.sidestore"],
        paths: "ALTPairingFile.mobiledevicepairing;PairingFile_RemoteRP.plist;PairingFile_Lockdown.plist",
    },
    PairingApp {
        name: "LiveContainer",
        hints: &["com.kdt.livecontainer"],
        paths: "SideStore/Documents/ALTPairingFile.mobiledevicepairing",
    },
    PairingApp {
        name: "StikDebug",
        hints: &["com.stik.stikdebug"],
        paths: "pairingFile.plist",
    },
    PairingApp {
        name: "StikStore",
        hints: &["app.stik.store"],
        paths: "pairingFile.plist",
    },
    PairingApp {
        name: "Feather",
        hints: &["com.feather"],
        paths: "pairingFile.plist",
    },
    PairingApp {
        name: "Protokolle",
        hints: &["protokolle"],
        paths: "pairingFile.plist",
    },
    PairingApp {
        name: "Hoshino Mobile",
        hints: &["com.hoshino.mobile"],
        paths: "PairingFile.plist;ALTPairingFile.mobiledevicepairing",
    },
];

pub fn parse_ios_version(v: &str) -> (u32, u32) {
    let mut parts = v.split('.');
    let major = parts
        .next()
        .map(|s| s.chars().take_while(|c| c.is_ascii_digit()).collect::<String>())
        .and_then(|s| s.parse::<u32>().ok())
        .unwrap_or(0);
    let minor = parts
        .next()
        .map(|s| s.chars().take_while(|c| c.is_ascii_digit()).collect::<String>())
        .and_then(|s| s.parse::<u32>().ok())
        .unwrap_or(0);
    (major, minor)
}

pub fn match_pairing_app(bundle_id: &str, name: &str) -> Option<&'static PairingApp> {
    let lower = bundle_id.to_lowercase();
    PAIRING_APPS.iter().find(|app| {
        app.hints.iter().any(|h| lower.contains(h)) || app.name.eq_ignore_ascii_case(name)
    })
}

fn split_paths(paths: &'static str) -> Vec<&'static str> {
    paths
        .split(';')
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .collect()
}

async fn list_user_apps(provider: &DeviceProvider) -> Result<Vec<(String, String)>, EErr> {
    let mut client = InstallationProxyClient::connect(provider)
        .await
        .map_err(|e| EErr::new("device_coms", e.to_string()))?;
    let apps = client
        .get_apps(Some("User"), None)
        .await
        .map_err(|e| EErr::new("device_coms", e.to_string()))?;
    let mut out = Vec::new();
    for (bundle_id, val) in apps {
        let Some(d) = val.as_dictionary() else { continue };
        let get = |k: &str| {
            d.get(k)
                .and_then(|v| v.as_string())
                .map(|s| s.to_string())
        };
        let name = get("CFBundleDisplayName")
            .or_else(|| get("CFBundleName"))
            .unwrap_or_else(|| bundle_id.clone());
        out.push((bundle_id, name));
    }
    Ok(out)
}

async fn device_ios_version(provider: &DeviceProvider) -> String {
    let Ok(mut lc) = LockdownClient::connect(provider).await else {
        return String::new();
    };
    lc.get_value(Some("ProductVersion"), None)
        .await
        .ok()
        .and_then(|v| v.as_string().map(|s| s.to_string()))
        .unwrap_or_default()
}

async fn host_label(engine: &Engine, udid: &str) -> String {
    let path = engine.data_dir.join(format!("host_label_{udid}"));
    if let Ok(s) = std::fs::read_to_string(&path) {
        let t = s.trim().to_string();
        if !t.is_empty() {
            return t;
        }
    }
    let nanos = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos() as u32)
        .unwrap_or(0);
    let mixed = std::process::id()
        .wrapping_mul(2654435761)
        .wrapping_add(nanos.wrapping_mul(2246822519));
    let label = format!("hoshino-{:06x}", mixed & 0xffffff);
    let _ = std::fs::create_dir_all(&engine.data_dir);
    let _ = std::fs::write(&path, &label);
    label
}

/// Build the pairing file bytes: lockdown pairing record (+ merged RPPairing on iOS 17.4+).
pub async fn generate_pairing_bytes(
    engine: &Engine,
    udid: &str,
) -> Result<(Vec<u8>, bool, String), EErr> {
    let mut usbmuxd = UsbmuxdConnection::default()
        .await
        .map_err(|e| EErr::new("usbmuxd", format!("Không kết nối được usbmuxd: {e}")))?;
    let provider = provider_for(udid).await?;
    let ios = device_ios_version(&provider).await;

    // 1. Lockdown pairing record + session (also enables Wi-Fi debugging like iloader).
    let mut pairing_file = usbmuxd.get_pair_record(udid).await.map_err(|e| {
        EErr::new(
            "trust",
            format!("Không lấy được pairing record — hãy mở khoá iPhone và bấm \"Tin cậy\" trên máy tính. ({e})"),
        )
    })?;
    pairing_file.udid = Some(udid.to_string());
    let mut lc = LockdownClient::connect(&provider)
        .await
        .map_err(|e| EErr::new("device_coms", e.to_string()))?;
    lc.start_session(&pairing_file).await.map_err(|e| {
        EErr::new(
            "trust",
            format!("Không mở được lockdown session (thiết bị chưa tin cậy?): {e}"),
        )
    })?;
    let is_tv = lc
        .get_value(Some("ProductType"), None)
        .await
        .ok()
        .and_then(|v| v.as_string().map(|s| s.to_string()))
        .map(|p| p.starts_with("AppleTV"))
        .unwrap_or(false);
    if !is_tv {
        if let Err(e) = lc
            .set_value(
                "EnableWifiDebugging",
                true.into(),
                Some("com.apple.mobile.wireless_lockdown"),
            )
            .await
        {
            proto::emit_log("warn", &format!("Không bật được Wi-Fi debugging: {e}"));
        }
    }
    let lockdown_bytes = pairing_file
        .serialize()
        .map_err(|e| EErr::new("misc", format!("Không serialize được pairing file: {e}")))?;
    let lockdown_plist =
        plist::Value::from_reader_xml(std::io::Cursor::new(&lockdown_bytes))
            .map_err(|e| EErr::new("misc", format!("Pairing plist không hợp lệ: {e}")))?;

    let (major, minor) = parse_ios_version(&ios);
    if ios.is_empty() || (major, minor) < (17, 4) {
        let dict = lockdown_plist.as_dictionary().cloned().unwrap_or_default();
        let mut buf = Vec::new();
        plist::to_writer_xml(&mut buf, &plist::Value::Dictionary(dict))
            .map_err(|e| EErr::new("misc", e.to_string()))?;
        return Ok((buf, false, ios));
    }

    // 2. RPPairing (iOS 17.4+), cached per device in the engine data dir.
    let cache_path = engine.data_dir.join(format!("rppairing_{udid}.plist"));
    let rp_bytes = match std::fs::read(&cache_path) {
        Ok(b) if plist::Value::from_reader_xml(std::io::Cursor::new(&b)).is_ok() => b,
        _ => {
            let label = host_label(engine, udid).await;
            proto::emit_log("info", &format!("Đang tạo RPPairing (host {label})…"));
            let bytes = tokio::time::timeout(Duration::from_secs(30), async {
                let service = RemotePairingLockdownService::connect(&provider)
                    .await
                    .map_err(|e| EErr::new("trust", format!("Không kết nối được remote pairing: {e}")))?;
                let mut client = service
                    .into_client(&label)
                    .map_err(|e| EErr::new("trust", format!("Remote pairing: {e}")))?;
                let mut rp = RpPairingFile::generate(&label);
                client
                    .connect(&mut rp, async || "000000".to_string())
                    .await
                    .map_err(|e| EErr::new("trust", format!("RPPairing thất bại: {e}")))?;
                Ok::<Vec<u8>, EErr>(rp.to_bytes())
            })
            .await
            .map_err(|_| EErr::new("timeout", "Hết thời gian tạo RPPairing (30 giây). Hãy thử lại."))??;
            let _ = std::fs::create_dir_all(&engine.data_dir);
            let _ = std::fs::write(&cache_path, &bytes);
            bytes
        }
    };
    let rp_plist = plist::Value::from_reader_xml(std::io::Cursor::new(&rp_bytes))
        .map_err(|e| EErr::new("misc", format!("RPPairing không hợp lệ: {e}")))?;
    let mut merged = lockdown_plist.as_dictionary().cloned().unwrap_or_default();
    if let Some(d) = rp_plist.as_dictionary() {
        for (k, v) in d {
            merged.insert(k.clone(), v.clone());
        }
    }
    let mut buf = Vec::new();
    plist::to_writer_xml(&mut buf, &plist::Value::Dictionary(merged))
        .map_err(|e| EErr::new("misc", e.to_string()))?;
    Ok((buf, true, ios))
}

async fn write_to_app(
    provider: &DeviceProvider,
    bundle_id: &str,
    files: &[(String, Vec<u8>)],
) -> Result<(), EErr> {
    let house = HouseArrestClient::connect(provider)
        .await
        .map_err(|e| EErr::new("house_arrest", format!("Không kết nối được House Arrest: {e}")))?;
    let mut afc = house.vend_documents(bundle_id).await.map_err(|e| {
        EErr::new(
            "house_arrest",
            format!("Không truy cập được Documents của {bundle_id} (hãy mở ứng dụng trên iPhone ít nhất một lần): {e}"),
        )
    })?;
    for (path, bytes) in files {
        if let Some((p, _)) = path.rsplit_once('/') {
            // AFC mk_dir is not recursive: create each level in order.
            let mut acc = String::from("/Documents");
            for part in p.split('/').filter(|s| !s.is_empty()) {
                acc.push('/');
                acc.push_str(part);
                let _ = afc.mk_dir(acc.clone()).await;
            }
        }
        let full = format!("/Documents/{path}");
        let mut fh = afc
            .open(full.clone(), AfcFopenMode::Wr)
            .await
            .map_err(|e| EErr::new("house_arrest", format!("Không mở được {full}: {e}")))?;
        fh.write_entire(bytes)
            .await
            .map_err(|e| EErr::new("house_arrest", format!("Không ghi được {full}: {e}")))?;
        fh.close()
            .await
            .map_err(|e| EErr::new("house_arrest", e.to_string()))?;
    }
    Ok(())
}

async fn check_placed(provider: &DeviceProvider, bundle_id: &str, paths: &[&str]) -> Option<bool> {
    let house = HouseArrestClient::connect(provider).await.ok()?;
    let mut afc = house.vend_documents(bundle_id).await.ok()?;
    let first = paths.first().copied().unwrap_or("pairingFile.plist");
    Some(afc.get_file_info(format!("/Documents/{first}")).await.is_ok())
}

fn udid_from(params: &Value) -> Result<String, EErr> {
    let udid = params
        .get("udid")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if udid.is_empty() {
        return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
    }
    Ok(udid)
}

pub async fn status(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = udid_from(&params)?;
    let provider = provider_for(&udid).await?;
    let ios = device_ios_version(&provider).await;
    let apps = list_user_apps(&provider).await?;
    let mut items = Vec::new();
    for (bundle_id, name) in &apps {
        if let Some(pa) = match_pairing_app(bundle_id, name) {
            let paths = split_paths(pa.paths);
            let placed = check_placed(&provider, bundle_id, &paths).await;
            items.push(json!({
                "name": pa.name,
                "bundleId": bundle_id,
                "paths": pa.paths,
                "placed": placed,
                "isMobile": pa.name == "Hoshino Mobile",
            }));
        }
    }
    let (major, minor) = parse_ios_version(&ios);
    let cache_path = engine.data_dir.join(format!("rppairing_{udid}.plist"));
    Ok(json!({
        "udid": udid,
        "iosVersion": ios,
        "supportsRppairing": !ios.is_empty() && (major, minor) >= (17, 4),
        "cachedRppairing": cache_path.exists(),
        "apps": items,
    }))
}

pub async fn generate(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = udid_from(&params)?;
    let (bytes, has_rp, ios) = generate_pairing_bytes(engine, &udid).await?;
    let _ = std::fs::create_dir_all(&engine.data_dir);
    let path = engine.data_dir.join(format!("pairing_{udid}.plist"));
    std::fs::write(&path, &bytes).map_err(|e| EErr::new("filesystem", e.to_string()))?;
    proto::emit_log(
        "info",
        &format!(
            "Đã tạo pairing file: {} bytes, iOS {ios}{}",
            bytes.len(),
            if has_rp { ", có RPPairing" } else { "" }
        ),
    );
    Ok(json!({
        "size": bytes.len(),
        "hasRppairing": has_rp,
        "iosVersion": ios,
        "path": path.to_string_lossy(),
    }))
}

pub async fn place(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = udid_from(&params)?;
    let only: Option<Vec<String>> = params.get("bundleIds").and_then(|v| v.as_array()).map(|a| {
        a.iter()
            .filter_map(|x| x.as_str().map(|s| s.to_string()))
            .collect()
    });
    let (bytes, has_rp, ios) = generate_pairing_bytes(engine, &udid).await?;
    let provider = provider_for(&udid).await?;
    let apps = list_user_apps(&provider).await?;

    let mut targets: Vec<(String, &'static str, &'static str)> = Vec::new();
    for (bundle_id, name) in apps {
        if let Some(pa) = match_pairing_app(&bundle_id, &name) {
            if let Some(filter) = &only {
                if !filter.contains(&bundle_id) {
                    continue;
                }
            }
            targets.push((bundle_id, pa.name, pa.paths));
        }
    }
    if targets.is_empty() {
        return Ok(json!({
            "placed": [],
            "size": bytes.len(),
            "hasRppairing": has_rp,
            "iosVersion": ios,
            "message": "Không tìm thấy ứng dụng nào cần pairing file trên thiết bị.",
        }));
    }

    let mut results = Vec::new();
    for (bundle_id, name, paths) in &targets {
        let files: Vec<(String, Vec<u8>)> = split_paths(paths)
            .into_iter()
            .map(|p| (p.to_string(), bytes.clone()))
            .collect();
        match write_to_app(&provider, bundle_id, &files).await {
            Ok(()) => {
                proto::emit_log(
                    "info",
                    &format!("Đã đặt pairing file cho {name} ({bundle_id})"),
                );
                results.push(json!({ "bundleId": bundle_id, "name": name, "ok": true }));
            }
            Err(e) => {
                proto::emit_log(
                    "warn",
                    &format!("Không đặt được pairing cho {name}: {}", e.message),
                );
                results.push(json!({ "bundleId": bundle_id, "name": name, "ok": false, "error": e.message }));
            }
        }
    }
    Ok(json!({
        "placed": results,
        "size": bytes.len(),
        "hasRppairing": has_rp,
        "iosVersion": ios,
    }))
}

/// Export the account's signing certificate as .p12 (+ password file) and place
/// both into LiveContainer's Documents folder, so LiveContainer's
/// "Import Certificate" can pick them up and sign installed apps on-device.
pub async fn livecontainer_cert(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = udid_from(&params)?;
    let password = params
        .get("password")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let exp = crate::handlers::export_cert_p12_inner(engine, password).await?;
    let provider = provider_for(&udid).await?;
    let apps = list_user_apps(&provider).await?;
    let Some((bundle_id, _)) = apps.into_iter().find(|(b, n)| {
        match_pairing_app(b, n)
            .map(|a| a.name == "LiveContainer")
            .unwrap_or(false)
    }) else {
        return Err(EErr::new(
            "not_installed",
            "Chưa thấy LiveContainer trên iPhone. Hãy cài LiveContainer (hoặc bản LiveContainer + SideStore) trước rồi thử lại.",
        ));
    };
    let bridge_url = params
        .get("url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let bridge_token = params
        .get("token")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let mut files = vec![
        ("hoshino-cert.p12".to_string(), exp.p12.clone()),
        (
            "hoshino-cert-pass.txt".to_string(),
            exp.password.clone().into_bytes(),
        ),
    ];
    let mut names = vec![
        "hoshino-cert.p12".to_string(),
        "hoshino-cert-pass.txt".to_string(),
    ];
    if !bridge_url.is_empty() && !bridge_token.is_empty() {
        let config = json!({
            "url": bridge_url,
            "token": bridge_token,
            "updatedAt": chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
        })
        .to_string();
        files.push(("hoshino-bridge.json".to_string(), config.into_bytes()));
        names.push("hoshino-bridge.json".to_string());
    }
    write_to_app(&provider, &bundle_id, &files).await?;
    proto::emit_log(
        "info",
        &format!(
            "Đã gửi chứng chỉ ký (team {}) vào LiveContainer ({bundle_id}): {}",
            exp.team_id,
            names.join(" + ")
        ),
    );
    Ok(json!({
        "bundleId": bundle_id,
        "files": names,
        "password": exp.password,
        "teamId": exp.team_id,
        "machineId": exp.machine_id,
        "serialNumber": exp.serial_number,
        "size": exp.p12.len(),
    }))
}

pub async fn export(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = udid_from(&params)?;
    let dest = params
        .get("dest")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if dest.is_empty() {
        return Err(EErr::new("filesystem", "Thiếu đường dẫn lưu pairing file."));
    }
    let (bytes, has_rp, _ios) = generate_pairing_bytes(engine, &udid).await?;
    if let Some(parent) = std::path::Path::new(&dest).parent() {
        let _ = std::fs::create_dir_all(parent);
    }
    std::fs::write(&dest, &bytes)
        .map_err(|e| EErr::new("filesystem", format!("Không ghi được pairing file: {e}")))?;
    proto::emit_log("info", &format!("Đã xuất pairing file ra {dest}"));
    Ok(json!({ "path": dest, "size": bytes.len(), "hasRppairing": has_rp }))
}

/// Push the pairing file and the bridge config into the Hoshino Mobile app.
pub async fn mobile_provision(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = udid_from(&params)?;
    let url = params
        .get("url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let token = params
        .get("token")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let provider = provider_for(&udid).await?;
    let apps = list_user_apps(&provider).await?;
    let Some((bundle_id, _)) = apps.into_iter().find(|(b, n)| {
        match_pairing_app(b, n)
            .map(|a| a.name == "Hoshino Mobile")
            .unwrap_or(false)
    }) else {
        return Err(EErr::new(
            "not_installed",
            "Ứng dụng Hoshino Mobile chưa được cài trên iPhone. Hãy cài mobile/HoshinoMobile.ipa trước (mục Cài đặt IPA).",
        ));
    };

    let (bytes, _has_rp, _ios) = generate_pairing_bytes(engine, &udid).await?;
    let config = json!({
        "url": url,
        "token": token,
        "updatedAt": chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
    })
    .to_string();
    let mut files: Vec<(String, Vec<u8>)> = vec![
        ("PairingFile.plist".to_string(), bytes.clone()),
        ("ALTPairingFile.mobiledevicepairing".to_string(), bytes),
        ("hoshino-bridge.json".to_string(), config.into_bytes()),
    ];
    // First-run provisioning for the embedded on-device engine: carry over the
    // storage dir (anisette state, signing cert/key, saved Apple session) so the
    // iPhone can sign without the PC afterwards.
    let mut carried = 0usize;
    collect_dir_files(&engine.storage_dir(), "hoshino-core/storage", &mut files, &mut carried);

    // Also carry the PC library (apps + expiry + icons), settings (anisette server,
    // source URLs) and the IPA files themselves so the on-device library is not
    // empty and refresh works without the PC.
    let mut imported = 0usize;
    if let Some(data_dir) = engine.data_dir.parent() {
        for (name, dest) in [
            ("library.json", "hoshino-core/pc-library.json"),
            ("settings.json", "hoshino-core/pc-settings.json"),
        ] {
            if let Ok(bytes) = std::fs::read(data_dir.join(name)) {
                files.push((dest.to_string(), bytes));
            }
        }
        if let Ok(lib_bytes) = std::fs::read(data_dir.join("library.json")) {
            if let Ok(lib) = serde_json::from_slice::<Value>(&lib_bytes) {
                if let Some(apps) = lib.get("apps").and_then(|v| v.as_array()) {
                    for a in apps {
                        let bundle = a
                            .get("bundleId")
                            .and_then(|v| v.as_str())
                            .unwrap_or("");
                        if bundle.is_empty() {
                            continue;
                        }
                        let safe: String = bundle
                            .chars()
                            .map(|c| {
                                if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' {
                                    c
                                } else {
                                    '_'
                                }
                            })
                            .take(80)
                            .collect();
                        let backup = data_dir.join("backups").join(format!("{safe}.ipa"));
                        let orig = a
                            .get("ipaPath")
                            .and_then(|v| v.as_str())
                            .map(PathBuf::from);
                        let src = if backup.is_file() {
                            Some(backup)
                        } else {
                            orig.filter(|p| p.is_file())
                        };
                        let Some(src) = src else { continue };
                        let size = std::fs::metadata(&src).map(|m| m.len()).unwrap_or(0);
                        if size == 0 || size > 120 * 1024 * 1024 {
                            continue;
                        }
                        if let Ok(bytes) = std::fs::read(&src) {
                            files.push((format!("hoshino-core/imported/{safe}.ipa"), bytes));
                            imported += 1;
                        }
                    }
                }
            }
        }
    }
    write_to_app(&provider, &bundle_id, &files).await?;
    proto::emit_log(
        "info",
        &format!(
            "Đã gửi pairing file + cấu hình{} vào Hoshino Mobile ({bundle_id})",
            if carried > 0 || imported > 0 {
                format!(" + {carried} tệp phiên + {imported} IPA thư viện")
            } else {
                String::new()
            }
        ),
    );
    Ok(json!({ "bundleId": bundle_id, "ok": true, "storageFiles": carried, "importedIpas": imported }))
}

/// Adds every file under `root` (recursively) to `files` as `<prefix>/<relative path>`.
fn collect_dir_files(
    root: &Path,
    prefix: &str,
    files: &mut Vec<(String, Vec<u8>)>,
    count: &mut usize,
) {
    let Ok(entries) = std::fs::read_dir(root) else { return };
    for entry in entries.flatten() {
        let path = entry.path();
        if path.is_dir() {
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else { continue };
            collect_dir_files(&path, &format!("{prefix}/{name}"), files, count);
        } else if path.is_file() {
            let Some(name) = path.file_name().and_then(|n| n.to_str()) else { continue };
            if let Ok(bytes) = std::fs::read(&path) {
                files.push((format!("{prefix}/{name}"), bytes));
                *count += 1;
            }
        }
    }
}
