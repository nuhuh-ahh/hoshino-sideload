//! Deterministic fake backend used for UI tests (`hoshino-engine --mock`).
//! Mirrors the real protocol without touching usbmuxd or Apple's servers.

use std::collections::HashSet;
use std::sync::{Mutex, OnceLock};
use std::time::Duration;

use base64::Engine as _;
use base64::prelude::*;
use isideload::auth::apple_account::TwoFactorCallbackResponse as TfaResponse;
use serde_json::{json, Value};

use crate::ipa::IpaMeta;
use crate::proto::{self, EErr};
use crate::state::{self, Engine};

struct MockState {
    logged_in: bool,
    email: String,
    installed: HashSet<String>,
    /// The max-certs prompt is only triggered once per process, like the real
    /// service: after revoking a certificate the limit is no longer reached.
    max_certs_done: bool,
    team: String,
}

const MOCK_TEAMS: &[(&str, &str)] = &[
    ("ABCDE12345", "Aikiyo Fuuka (Personal Team)"),
    ("HOSHINO999", "Hoshino Studio"),
];

fn teams_json() -> Value {
    json!(MOCK_TEAMS
        .iter()
        .map(|(id, name)| json!({ "teamId": id, "name": name, "type": "Free", "status": "active" }))
        .collect::<Vec<_>>())
}

fn team_name(id: &str) -> &'static str {
    MOCK_TEAMS
        .iter()
        .find(|(tid, _)| *tid == id)
        .map(|(_, n)| *n)
        .unwrap_or("Aikiyo Fuuka (Personal Team)")
}

fn ms() -> &'static Mutex<MockState> {
    static S: OnceLock<Mutex<MockState>> = OnceLock::new();
    S.get_or_init(|| {
        Mutex::new(MockState {
            logged_in: false,
            email: String::new(),
            installed: [
                "com.example.demo.ABCDE12345".to_string(),
                "com.SideStore.SideStore.ABCDE12345".to_string(),
                "com.kdt.livecontainer.ABCDE12345".to_string(),
                "com.hoshino.mobile.ABCDE12345".to_string(),
            ]
            .into_iter()
            .collect(),
            max_certs_done: false,
            team: "ABCDE12345".to_string(),
        })
    })
}

fn fake_meta(path: &str) -> IpaMeta {
    let p = std::path::Path::new(path);
    let stem = p
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Demo")
        .to_string();
    let slug: String = stem
        .chars()
        .map(|c| if c.is_ascii_alphanumeric() { c.to_ascii_lowercase() } else { '-' })
        .collect();
    let slug = if slug.is_empty() { "app".to_string() } else { slug };
    let size = std::fs::metadata(p).map(|m| m.len()).unwrap_or(0);
    IpaMeta {
        bundle_id: format!("com.example.{slug}"),
        name: stem,
        version: "1.0.0".to_string(),
        build: "1".to_string(),
        min_os: Some("15.0".to_string()),
        size_bytes: size,
        icon_base64: None,
    }
}

fn iso_in_days(days: i64) -> String {
    let dt = chrono::Utc::now() + chrono::Duration::days(days);
    dt.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

pub async fn handle(engine: &Engine, method: &str, params: Value) -> Result<Value, EErr> {
    match method {
        "engine_info" => Ok(json!({
            "version": env!("CARGO_PKG_VERSION"),
            "mock": true,
            "dataDir": engine.data_dir.to_string_lossy(),
            "storageDir": engine.storage_dir().to_string_lossy(),
            "usbmuxdOk": true,
        })),
        "list_devices" => {
            if std::env::var("HOSHINO_MOCK_NO_DEVICE").ok().as_deref() == Some("1") {
                return Ok(json!({ "devices": [] }));
            }
            Ok(json!({
                "devices": [{
                    "udid": "00008120-001A2B3C4D5E6F7G",
                    "deviceId": 3,
                    "connectionType": "USB",
                    "name": "iPhone của Aikiyo",
                    "productType": "iPhone15,3",
                    "productVersion": "26.2",
                    "serialNumber": "F2LX9K3Q0P",
                    "battery": 82,
                    "trusted": true
                }]
            }))
        }
        "login" => mock_login(params).await,
        "two_factor_response" => crate::handlers::two_factor_response(params),
        "max_certs_response" => crate::handlers::max_certs_response(params),
        "logout" => {
            let mut s = ms().lock().unwrap();
            s.logged_in = false;
            Ok(json!({ "ok": true }))
        }
        "account_info" => {
            let s = ms().lock().unwrap();
            if s.logged_in {
                Ok(json!({
                    "loggedIn": true,
                    "email": s.email,
                    "firstName": "Aikiyo",
                    "lastName": "Fuuka",
                    "teamId": s.team,
                    "teamName": team_name(&s.team),
                    "teams": teams_json(),
                    "anisetteUrl": "https://ani3.stikstore.app",
                }))
            } else {
                Ok(json!({ "loggedIn": false }))
            }
        }
        "select_team" => {
            let team_id = params.get("teamId").and_then(|v| v.as_str()).unwrap_or("");
            if !MOCK_TEAMS.iter().any(|(id, _)| *id == team_id) {
                return Err(EErr::new("misc", format!("Không tìm thấy team {team_id} trong tài khoản.")));
            }
            ms().lock().unwrap().team = team_id.to_string();
            Ok(json!({ "teamId": team_id, "teamName": team_name(team_id) }))
        }
        "pairing_status" => {
            let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
            if udid.is_empty() {
                return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
            }
            Ok(json!({
                "udid": udid,
                "iosVersion": "26.2",
                "supportsRppairing": true,
                "cachedRppairing": false,
                "apps": [
                    { "name": "SideStore", "bundleId": "com.SideStore.SideStore.ABCDE12345", "paths": "ALTPairingFile.mobiledevicepairing;PairingFile_RemoteRP.plist;PairingFile_Lockdown.plist", "placed": false, "isMobile": false },
                    { "name": "LiveContainer", "bundleId": "com.kdt.livecontainer.ABCDE12345", "paths": "SideStore/Documents/ALTPairingFile.mobiledevicepairing", "placed": true, "isMobile": false },
                    { "name": "Hoshino Mobile", "bundleId": "com.hoshino.mobile.ABCDE12345", "paths": "PairingFile.plist;ALTPairingFile.mobiledevicepairing", "placed": true, "isMobile": true }
                ]
            }))
        }
        "pairing_generate" => {
            let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
            if udid.is_empty() {
                return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
            }
            Ok(json!({ "size": 4096, "hasRppairing": true, "iosVersion": "26.2", "path": format!("mock-pairing-{udid}.plist") }))
        }
        "pairing_place" => {
            let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
            if udid.is_empty() {
                return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
            }
            Ok(json!({
                "size": 4096,
                "hasRppairing": true,
                "iosVersion": "26.2",
                "placed": [
                    { "bundleId": "com.SideStore.SideStore.ABCDE12345", "name": "SideStore", "ok": true },
                    { "bundleId": "com.hoshino.mobile.ABCDE12345", "name": "Hoshino Mobile", "ok": true }
                ]
            }))
        }
        "pairing_export" => {
            let dest = params.get("dest").and_then(|v| v.as_str()).unwrap_or("");
            Ok(json!({ "path": dest, "size": 4096, "hasRppairing": true }))
        }
        "mobile_provision" => Ok(json!({ "bundleId": "com.hoshino.mobile.ABCDE12345", "ok": true })),
        "export_cert_p12" => {
            let s = ms().lock().unwrap();
            if !s.logged_in {
                return Err(EErr::new("not_logged_in", "Bạn chưa đăng nhập Apple ID. Hãy đăng nhập trong mục Cài đặt trước."));
            }
            let pw = params
                .get("password")
                .and_then(|v| v.as_str())
                .filter(|p| !p.is_empty())
                .map(|p| p.to_string())
                .unwrap_or_else(|| "MOCK-MACHINE-ID".to_string());
            Ok(json!({
                "p12Base64": BASE64_STANDARD.encode(b"MOCK-P12-DATA"),
                "password": pw,
                "teamId": s.team,
                "machineId": "MOCK-MACHINE-ID",
                "serialNumber": "MOCKSERIAL01",
                "size": 14
            }))
        }
        "livecontainer_cert" => {
            let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
            if udid.is_empty() {
                return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
            }
            let s = ms().lock().unwrap();
            if !s.logged_in {
                return Err(EErr::new("not_logged_in", "Bạn chưa đăng nhập Apple ID. Hãy đăng nhập trong mục Cài đặt trước."));
            }
            let pw = params
                .get("password")
                .and_then(|v| v.as_str())
                .filter(|p| !p.is_empty())
                .map(|p| p.to_string())
                .unwrap_or_else(|| "MOCK-MACHINE-ID".to_string());
            let has_bridge = params
                .get("url")
                .and_then(|v| v.as_str())
                .map(|u| !u.is_empty())
                .unwrap_or(false)
                && params
                    .get("token")
                    .and_then(|v| v.as_str())
                    .map(|t| !t.is_empty())
                    .unwrap_or(false);
            let mut files = vec!["hoshino-cert.p12", "hoshino-cert-pass.txt"];
            if has_bridge {
                files.push("hoshino-bridge.json");
            }
            Ok(json!({
                "bundleId": "com.kdt.livecontainer.ABCDE12345",
                "files": files,
                "password": pw,
                "teamId": s.team,
                "machineId": "MOCK-MACHINE-ID",
                "serialNumber": "MOCKSERIAL01",
                "size": 14
            }))
        }
        "reset_anisette" => Ok(json!({ "deleted": true })),
        "check_anisette" => {
            let url = params.get("url").and_then(|v| v.as_str()).unwrap_or("");
            tokio::time::sleep(Duration::from_millis(160)).await;
            if url.contains("bad") {
                Ok(json!({ "ok": false, "status": 0, "latencyMs": 160, "error": "mock: connection refused", "url": url }))
            } else {
                Ok(json!({
                    "ok": true,
                    "status": 200,
                    "latencyMs": 160,
                    "clientInfo": "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
                    "userAgent": "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0",
                    "url": url
                }))
            }
        }
        "inspect_ipa" => {
            let path = params.get("path").and_then(|v| v.as_str()).unwrap_or("");
            if path.is_empty() {
                return Err(EErr::new("invalid_ipa", "Thiếu đường dẫn file IPA."));
            }
            let meta = fake_meta(path);
            serde_json::to_value(meta).map_err(|e| EErr::misc(e.to_string()))
        }
        "install_ipa" => mock_install(params).await,
        "list_installed_apps" => {
            let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
            if udid.is_empty() {
                return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
            }
            let s = ms().lock().unwrap();
            let mut apps: Vec<Value> = s
                .installed
                .iter()
                .map(|b| {
                    let name = b
                        .rsplit('.')
                        .nth(1)
                        .map(|x| {
                            let mut c = x.chars();
                            match c.next() {
                                Some(f) => f.to_uppercase().collect::<String>() + c.as_str(),
                                None => "App".to_string(),
                            }
                        })
                        .unwrap_or_else(|| "App".to_string());
                    json!({ "bundleId": b, "name": name, "version": "1.0.0", "applicationType": "User" })
                })
                .collect();
            apps.sort_by(|a, b| a["name"].as_str().cmp(&b["name"].as_str()));
            Ok(json!({ "apps": apps }))
        }
        "uninstall_app" => {
            let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
            let bundle_id = params.get("bundleId").and_then(|v| v.as_str()).unwrap_or("");
            if udid.is_empty() {
                return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
            }
            let mut s = ms().lock().unwrap();
            if !s.installed.remove(bundle_id) {
                return Err(EErr::new("misc", format!("Ứng dụng {bundle_id} không có trên thiết bị.")));
            }
            Ok(json!({ "ok": true }))
        }
        "list_certs" => {
            if !ms().lock().unwrap().logged_in {
                return Err(EErr::new("not_logged_in", "Bạn chưa đăng nhập Apple ID."));
            }
            Ok(json!({
                "certs": [
                    {
                        "name": "Apple Development: Aikiyo Fuuka (X9Y8Z7W6V5)",
                        "serialNumber": "7A1B2C3D4E5F60718293A4B5C6D7E8F900112233",
                        "machineName": "Hoshino Sideload",
                        "machineId": "11111111-2222-3333-4444-555555555555",
                        "certificateId": "CERT0001",
                        "status": "Active",
                        "expirationDate": iso_in_days(350)
                    },
                    {
                        "name": "Apple Development: Aikiyo Fuuka (OLD0000001)",
                        "serialNumber": "00112233445566778899AABBCCDDEEFF00112233",
                        "machineName": "Old PC",
                        "machineId": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "certificateId": "CERT0002",
                        "status": "Active",
                        "expirationDate": iso_in_days(120)
                    }
                ]
            }))
        }
        "revoke_cert" => {
            if !ms().lock().unwrap().logged_in {
                return Err(EErr::new("not_logged_in", "Bạn chưa đăng nhập Apple ID."));
            }
            Ok(json!({ "ok": true }))
        }
        "list_app_ids" => {
            if !ms().lock().unwrap().logged_in {
                return Err(EErr::new("not_logged_in", "Bạn chưa đăng nhập Apple ID."));
            }
            Ok(json!({
                "appIds": [
                    { "appIdId": "APPID0001", "identifier": "com.example.demo.ABCDE12345", "name": "Demo App", "expirationDate": iso_in_days(5) },
                    { "appIdId": "APPID0002", "identifier": "com.example.notes.ABCDE12345", "name": "Notes", "expirationDate": iso_in_days(3) },
                    { "appIdId": "APPID0003", "identifier": "com.example.game.ABCDE12345", "name": "Game", "expirationDate": iso_in_days(1) }
                ],
                "maxQuantity": 10,
                "availableQuantity": 7
            }))
        }
        "delete_app_id" => {
            if !ms().lock().unwrap().logged_in {
                return Err(EErr::new("not_logged_in", "Bạn chưa đăng nhập Apple ID."));
            }
            Ok(json!({ "ok": true }))
        }
        other => Err(EErr::new("unknown_method", format!("Phương thức không được hỗ trợ: {other}"))),
    }
}

async fn mock_login(params: Value) -> Result<Value, EErr> {
    let email = params
        .get("email")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_lowercase();
    let password = params.get("password").and_then(|v| v.as_str()).unwrap_or("");
    if email.is_empty() || password.is_empty() {
        return Err(EErr::new("auth", "Vui lòng nhập Apple ID và mật khẩu."));
    }
    if !email.contains('@') {
        return Err(EErr::new("auth", "Apple ID phải là địa chỉ email."));
    }
    tokio::time::sleep(Duration::from_millis(350)).await;
    if password == "wrong" {
        return Err(EErr::new(
            "auth",
            "Failed to log in to Apple ID: Incorrect password (mock).",
        ));
    }

    let mut attempts = 0;
    loop {
        attempts += 1;
        if attempts > 3 {
            return Err(EErr::new("auth", "Đã huỷ xác thực 2FA."));
        }
        let params2 = json!({
            "lastError": if attempts > 1 { Some("Mã xác thực không đúng. Vui lòng thử lại.") } else { None },
            "unknown": false,
            "sms": false,
            "numbers": [{ "numberWithDialCode": "+84 ••• ••• 123", "lastTwoDigits": "23", "pushMode": "sms", "id": 1 }],
            "selectedNumberId": null
        });
        let (tx, rx) = tokio::sync::oneshot::channel();
        {
            *state::tf_tx().lock().unwrap() = Some(tx);
        }
        proto::emit(json!({ "event": "two_factor", "params": params2 }));
        let resp = match tokio::time::timeout(Duration::from_secs(120), rx).await {
            Ok(Ok(r)) => r,
            _ => return Err(EErr::new("auth", "Hết thời gian chờ mã 2FA.")),
        };
        match resp {
            TfaResponse::SubmitCode(code) => {
                if code == "123456" {
                    break;
                }
                continue;
            }
            TfaResponse::Abort => return Err(EErr::new("auth", "Đã huỷ xác thực 2FA.")),
            _ => continue,
        }
    }

    let mut s = ms().lock().unwrap();
    s.logged_in = true;
    s.email = email.clone();
    let wanted_team = params.get("teamId").and_then(|v| v.as_str()).unwrap_or("");
    if MOCK_TEAMS.iter().any(|(id, _)| *id == wanted_team) {
        s.team = wanted_team.to_string();
    }
    let team = s.team.clone();
    let anisette = params
        .get("anisetteUrl")
        .and_then(|v| v.as_str())
        .unwrap_or("https://ani3.stikstore.app");
    Ok(json!({
        "loggedIn": true,
        "email": email,
        "firstName": "Aikiyo",
        "lastName": "Fuuka",
        "teamId": team,
        "teamName": team_name(&team),
        "teams": teams_json(),
        "anisetteUrl": anisette,
    }))
}

async fn mock_install(params: Value) -> Result<Value, EErr> {
    let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
    let path = params.get("path").and_then(|v| v.as_str()).unwrap_or("");
    if udid.is_empty() {
        return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
    }
    if !ms().lock().unwrap().logged_in {
        return Err(EErr::new(
            "not_logged_in",
            "Bạn chưa đăng nhập Apple ID. Hãy đăng nhập trong mục Cài đặt trước.",
        ));
    }
    if path.is_empty() {
        return Err(EErr::new("invalid_ipa", "Thiếu đường dẫn file IPA."));
    }
    let meta = fake_meta(path);
    proto::emit_log("info", &format!("Bắt đầu cài {} ({}) [mock]", meta.name, meta.bundle_id));

    if meta.bundle_id.contains("maxcerts") && !ms().lock().unwrap().max_certs_done {
        let (tx, rx) = tokio::sync::oneshot::channel::<Option<Vec<String>>>();
        {
            *state::max_certs_tx().lock().unwrap() = Some(tx);
        }
        proto::emit(json!({ "event": "max_certs", "certs": [
            { "name": "Apple Development: Old Cert 1", "serialNumber": "AAAA1111", "machineName": "Old PC", "certificateId": "C1" },
            { "name": "Apple Development: Old Cert 2", "serialNumber": "BBBB2222", "machineName": "Other PC", "certificateId": "C2" },
            { "name": "Apple Development: Old Cert 3", "serialNumber": "CCCC3333", "machineName": "Third PC", "certificateId": "C3" }
        ]}));
        match tokio::time::timeout(Duration::from_secs(120), rx).await {
            Ok(Ok(Some(v))) if !v.is_empty() => {
                ms().lock().unwrap().max_certs_done = true;
                proto::emit_log("info", &format!("Mock: đã thu hồi {} chứng chỉ", v.len()));
            }
            _ => return Err(EErr::new("canceled", "Đã huỷ vì đạt giới hạn chứng chỉ.")),
        }
    }

    if meta.bundle_id.contains("failinstall") {
        proto::emit_progress("install", "sign", 0.3);
        tokio::time::sleep(Duration::from_millis(300)).await;
        return Err(EErr::new(
            "misc",
            "Failed to install app on device: ApplicationVerificationFailed (mock)",
        ));
    }

    for v in [0.1_f32, 0.2, 0.3, 0.4, 0.5] {
        proto::emit_progress("install", "sign", v);
        tokio::time::sleep(Duration::from_millis(110)).await;
    }
    for v in [0.55_f32, 0.65, 0.75, 0.85, 0.95] {
        proto::emit_progress("install", "upload", v);
        tokio::time::sleep(Duration::from_millis(90)).await;
    }
    proto::emit_progress("install", "installing", 0.98);
    tokio::time::sleep(Duration::from_millis(250)).await;
    proto::emit_progress("install", "done", 1.0);

    let installed_bundle = format!("{}.ABCDE12345", meta.bundle_id);
    ms().lock().unwrap().installed.insert(installed_bundle.clone());
    proto::emit_log("info", &format!("Cài đặt thành công: {} ({}) [mock]", meta.name, installed_bundle));

    Ok(json!({
        "bundleId": installed_bundle,
        "originalBundleId": meta.bundle_id,
        "name": meta.name,
        "version": meta.version,
        "expiresAt": iso_in_days(7),
        "profileName": format!("iOS Team Provisioning Profile: {}", meta.bundle_id),
        "profileUuid": "00000000-1111-2222-3333-444444444444",
        "specialApp": null,
        "iconBase64": null,
    }))
}
