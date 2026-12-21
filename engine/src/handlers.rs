use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use apple_codesign_quick::ProvisioningProfile;
use base64::Engine as _;
use base64::prelude::*;
use idevice::installation_proxy::InstallationProxyClient;
use idevice::lockdown::LockdownClient;
use idevice::provider::IdeviceProvider;
use crate::ondevice::{self, DeviceProvider};
use idevice::usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection};
use idevice::IdeviceService;
use isideload::anisette::AnisetteClientInfo;
use isideload::anisette::remote_v3::{ANISETTE_STATE_KEY, RemoteV3AnisetteProvider};
use isideload::auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse};
use isideload::dev::app_ids::AppIdsApi;
use isideload::dev::certificates::{CertificatesApi, DevelopmentCertificate};
use isideload::dev::developer_session::DeveloperSession;
use isideload::dev::devices::DevicesApi;
use isideload::dev::teams::{DeveloperTeam, TeamsApi};
use isideload::sideload::SideloaderBuilder;
use isideload::sideload::builder::{
    ExtensionsBehavior, ExtensionsBehaviorSelection, MaxCertsBehavior,
};
use isideload::sideload::cert_identity::CertificateIdentity;
use isideload::util::callbacks::{ExtensionsBehaviorCallbackBox, MaxCertsCallbackBox};
use isideload::util::device::IdeviceInfo;
use isideload::util::fs_storage::FsStorage;
use isideload::util::storage::SideloadingStorage;
use serde_json::{json, Value};

use crate::proto::{self, EErr};
use crate::state::{self, Engine, Session};

fn not_logged_in() -> EErr {
    EErr::new(
        "not_logged_in",
        "Bạn chưa đăng nhập Apple ID. Hãy đăng nhập trong mục Cài đặt trước.",
    )
}

fn device_coms(e: idevice::IdeviceError) -> EErr {
    EErr::new("device_coms", e.to_string())
}

fn date_to_iso(date: plist::Date) -> String {
    let st: std::time::SystemTime = date.into();
    let dt: chrono::DateTime<chrono::Utc> = st.into();
    dt.to_rfc3339_opts(chrono::SecondsFormat::Secs, true)
}

pub async fn handle(engine: &Arc<Engine>, method: &str, params: Value) -> Result<Value, EErr> {
    if ondevice::is_active()
        && matches!(
            method,
            "pairing_generate" | "pairing_place" | "pairing_export" | "mobile_provision" | "livecontainer_cert"
        )
    {
        return Err(EErr::new(
            "not_supported",
            "Chức năng này cần iPhone cắm vào máy tính (không chạy được ngay trên iPhone).",
        ));
    }
    match method {
        "engine_info" => engine_info(engine).await,
        "list_devices" => list_devices().await,
        "login" => login(engine.clone(), params).await,
        "two_factor_response" => two_factor_response(params),
        "max_certs_response" => max_certs_response(params),
        "logout" => logout(engine).await,
        "account_info" => account_info(engine).await,
        "reset_anisette" => reset_anisette(engine),
        "check_anisette" => check_anisette(params).await,
        "inspect_ipa" => inspect_ipa_cmd(params),
        "install_ipa" => install_ipa(engine, params).await,
        "list_installed_apps" => list_installed_apps(params).await,
        "uninstall_app" => uninstall_app(params).await,
        "list_certs" => list_certs(engine).await,
        "revoke_cert" => revoke_cert(engine, params).await,
        "list_app_ids" => list_app_ids(engine).await,
        "delete_app_id" => delete_app_id(engine, params).await,
        "select_team" => select_team(engine, params).await,
        "ondevice_init" => ondevice::init_cmd(&params),
        "ondevice_status" => Ok(ondevice::status_cmd()),
        "pairing_status" => crate::pairing::status(engine, params).await,
        "pairing_generate" => crate::pairing::generate(engine, params).await,
        "pairing_place" => crate::pairing::place(engine, params).await,
        "pairing_export" => crate::pairing::export(engine, params).await,
        "mobile_provision" => crate::pairing::mobile_provision(engine, params).await,
        "export_cert_p12" => export_cert_p12(engine, params).await,
        "livecontainer_cert" => crate::pairing::livecontainer_cert(engine, params).await,
        other => Err(EErr::new(
            "unknown_method",
            format!("Phương thức không được hỗ trợ: {other}"),
        )),
    }
}

async fn engine_info(engine: &Arc<Engine>) -> Result<Value, EErr> {
    let usbmuxd_ok = tokio::time::timeout(
        Duration::from_millis(600),
        tokio::net::TcpStream::connect(("127.0.0.1", 27015)),
    )
    .await
    .map(|r| r.is_ok())
    .unwrap_or(false);

    Ok(json!({
        "version": env!("CARGO_PKG_VERSION"),
        "mock": engine.mock,
        "onDevice": ondevice::is_active(),
        "dataDir": engine.data_dir.to_string_lossy(),
        "storageDir": engine.storage_dir().to_string_lossy(),
        "usbmuxdOk": usbmuxd_ok,
    }))
}

async fn list_devices() -> Result<Value, EErr> {
    if ondevice::is_active() {
        return list_local_device().await;
    }
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(|e| {
        EErr::new(
            "usbmuxd",
            format!(
                "Không kết nối được Apple Mobile Device Service (usbmuxd). Hãy cài iTunes hoặc Apple Devices. Chi tiết: {e}"
            ),
        )
    })?;
    let devs = usbmuxd
        .get_devices()
        .await
        .map_err(|e| EErr::new("usbmuxd", format!("Không lấy được danh sách thiết bị: {e}")))?;
    let addr =
        UsbmuxdAddr::from_env_var().map_err(|e| EErr::new("usbmuxd", format!("usbmuxd: {e}")))?;

    let mut out = Vec::new();
    for d in devs {
        let connection_type = match &d.connection_type {
            Connection::Usb => "USB",
            Connection::Network(_) => "Network",
            Connection::Unknown(_) => "Unknown",
        }
        .to_string();

        let mut item = json!({
            "udid": d.udid,
            "deviceId": d.device_id,
            "connectionType": connection_type,
            "name": "iPhone",
            "productType": "",
            "productVersion": "",
            "serialNumber": "",
            "battery": -1,
            "trusted": false,
        });

        let provider = d.to_provider(addr.clone(), "hoshino-sideload");
        let info = tokio::time::timeout(Duration::from_secs(6), async {
            let mut lockdown = LockdownClient::connect(&provider).await?;
            // A lockdown session (started with the pairing record) is required for
            // domain queries such as the battery level.
            let pairing = provider.get_pairing_file().await?;
            lockdown.start_session(&pairing).await?;
            let name = lockdown.get_value(Some("DeviceName"), None).await?;
            let version = lockdown.get_value(Some("ProductVersion"), None).await?;
            let ptype = lockdown.get_value(Some("ProductType"), None).await?;
            let serial = lockdown.get_value(Some("SerialNumber"), None).await.ok();
            let battery = lockdown
                .get_value(
                    Some("BatteryCurrentCapacity"),
                    Some("com.apple.mobile.battery"),
                )
                .await
                .ok();
            Ok::<_, idevice::IdeviceError>((name, version, ptype, serial, battery))
        })
        .await;

        match info {
            Ok(Ok((name, version, ptype, serial, battery))) => {
                item["trusted"] = json!(true);
                item["name"] = json!(name.as_string().unwrap_or("iPhone"));
                item["productVersion"] = json!(version.as_string().unwrap_or(""));
                item["productType"] = json!(ptype.as_string().unwrap_or(""));
                item["serialNumber"] =
                    json!(serial.and_then(|s| s.as_string().map(|x| x.to_string())).unwrap_or_default());
                let batt = battery.and_then(|b| {
                    b.as_unsigned_integer()
                        .or_else(|| b.as_signed_integer().map(|x| x.max(0) as u64))
                });
                item["battery"] = json!(batt.map(|b| b as i64).unwrap_or(-1));
            }
            Ok(Err(e)) => {
                proto::emit_log(
                    "warn",
                    &format!(
                        "Không đọc được thông tin thiết bị {} (có thể chưa bấm Tin cậy): {e}",
                        d.udid
                    ),
                );
            }
            Err(_) => {
                proto::emit_log(
                    "warn",
                    &format!(
                        "Hết thời gian chờ thiết bị {} — hãy mở khoá iPhone và bấm Tin cậy",
                        d.udid
                    ),
                );
            }
        }
        out.push(item);
    }

    Ok(json!({ "devices": out }))
}

/// On-device: the single device described by the saved pairing file, queried
/// through the loopback tunnel at 10.7.0.1.
async fn list_local_device() -> Result<Value, EErr> {
    let Some(state) = ondevice::local_provider("")? else {
        return Ok(json!({ "devices": [] }));
    };
    let udid = ondevice::device_udid().unwrap_or_default();
    let mut item = json!({
        "udid": udid,
        "deviceId": 420,
        "connectionType": "OnDevice",
        "name": "iPhone",
        "productType": "",
        "productVersion": "",
        "serialNumber": "",
        "battery": -1,
        "trusted": false,
    });
    let info = tokio::time::timeout(Duration::from_secs(6), async {
        let mut lockdown = LockdownClient::connect(&state).await?;
        let pairing = state.get_pairing_file().await?;
        lockdown.start_session(&pairing).await?;
        let name = lockdown.get_value(Some("DeviceName"), None).await?;
        let version = lockdown.get_value(Some("ProductVersion"), None).await?;
        let ptype = lockdown.get_value(Some("ProductType"), None).await?;
        let serial = lockdown.get_value(Some("SerialNumber"), None).await.ok();
        let battery = lockdown
            .get_value(Some("BatteryCurrentCapacity"), Some("com.apple.mobile.battery"))
            .await
            .ok();
        Ok::<_, idevice::IdeviceError>((name, version, ptype, serial, battery))
    })
    .await;
    match info {
        Ok(Ok((name, version, ptype, serial, battery))) => {
            item["trusted"] = json!(true);
            item["name"] = json!(name.as_string().unwrap_or("iPhone"));
            item["productVersion"] = json!(version.as_string().unwrap_or(""));
            item["productType"] = json!(ptype.as_string().unwrap_or(""));
            item["serialNumber"] = json!(serial
                .and_then(|s| s.as_string().map(|x| x.to_string()))
                .unwrap_or_default());
            let batt = battery.and_then(|b| {
                b.as_unsigned_integer()
                    .or_else(|| b.as_signed_integer().map(|x| x.max(0) as u64))
            });
            item["battery"] = json!(batt.map(|b| b as i64).unwrap_or(-1));
        }
        Ok(Err(e)) => {
            proto::emit_log(
                "warn",
                &format!("Không đọc được thông tin thiết bị qua tunnel (bật VPN chưa?): {e}"),
            );
        }
        Err(_) => {
            proto::emit_log(
                "warn",
                "Hết thời gian chờ thiết bị qua tunnel — kiểm tra VPN loopback đã bật chưa",
            );
        }
    }
    Ok(json!({ "devices": [item], "onDevice": true }))
}

pub(crate) async fn provider_for(udid: &str) -> Result<DeviceProvider, EErr> {
    if let Some(local) = ondevice::local_provider(udid)? {
        return Ok(local);
    }
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(|e| {
        EErr::new(
            "usbmuxd",
            format!("Không kết nối được Apple Mobile Device Service (usbmuxd): {e}"),
        )
    })?;
    let dev = usbmuxd.get_device(udid).await.map_err(|e| {
        EErr::new(
            "no_device",
            format!("Không tìm thấy thiết bị {udid}. Kiểm tra cáp USB và bấm Tin cậy. ({e})"),
        )
    })?;
    let addr = UsbmuxdAddr::from_env_var().map_err(|e| EErr::new("usbmuxd", e.to_string()))?;
    Ok(DeviceProvider::Usb(dev.to_provider(addr, "hoshino-sideload")))
}

// ---------------------------------------------------------------- login / account

fn make_storage(engine: &Engine) -> Result<Box<dyn SideloadingStorage>, EErr> {
    let dir = engine.storage_dir();
    std::fs::create_dir_all(&dir)
        .map_err(|e| EErr::new("filesystem", format!("Không tạo được thư mục lưu trữ: {e}")))?;
    Ok(Box::new(FsStorage::new(dir)))
}

async fn login(engine: Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let email = params
        .get("email")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_lowercase();
    let password = params
        .get("password")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let anisette_raw = params
        .get("anisetteUrl")
        .and_then(|v| v.as_str())
        .unwrap_or("https://ani.sidestore.io")
        .trim()
        .to_string();

    if email.is_empty() || password.is_empty() {
        return Err(EErr::new("auth", "Vui lòng nhập Apple ID và mật khẩu."));
    }
    if !email.contains('@') {
        return Err(EErr::new(
            "auth",
            "Apple ID phải là địa chỉ email (ví dụ ten@icloud.com).",
        ));
    }

    let anisette_url = if anisette_raw.starts_with("http://") || anisette_raw.starts_with("https://")
    {
        anisette_raw
    } else {
        format!("https://{anisette_raw}")
    };

    if engine.login_busy.swap(true, Ordering::SeqCst) {
        return Err(EErr::new("busy", "Đang có một phiên đăng nhập khác chạy."));
    }

    let team_id = params
        .get("teamId")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let fut = login_inner(&engine, &email, &password, &anisette_url, team_id);
    let res = match tokio::time::timeout(Duration::from_secs(240), fut).await {
        Ok(r) => r,
        Err(_) => Err(EErr::new(
            "auth",
            "Hết thời gian đăng nhập (240 giây). Kiểm tra mạng hoặc đổi máy chủ Anisette rồi thử lại.",
        )),
    };
    engine.login_busy.store(false, Ordering::SeqCst);
    res
}

// ---------------------------------------------------------------- saved Apple session (SPD)

fn session_meta_path(engine: &Engine) -> PathBuf {
    engine.storage_dir().join("session.json")
}

fn session_spd_path(engine: &Engine) -> PathBuf {
    engine.storage_dir().join("session.plist")
}

pub(crate) fn has_saved_session(engine: &Engine) -> bool {
    session_meta_path(engine).is_file() && session_spd_path(engine).is_file()
}

pub(crate) fn clear_saved_session(engine: &Engine) {
    let _ = std::fs::remove_file(session_meta_path(engine));
    let _ = std::fs::remove_file(session_spd_path(engine));
}

fn save_session_files(
    engine: &Engine,
    email: &str,
    anisette_url: &str,
    first_name: Option<&str>,
    last_name: Option<&str>,
    team_id: &str,
    spd: &plist::Dictionary,
) -> Result<(), EErr> {
    let dir = engine.storage_dir();
    std::fs::create_dir_all(&dir)
        .map_err(|e| EErr::new("filesystem", format!("Không tạo được thư mục phiên: {e}")))?;
    let meta = json!({
        "email": email,
        "anisetteUrl": anisette_url,
        "firstName": first_name,
        "lastName": last_name,
        "teamId": team_id,
        "savedAt": chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Secs, true),
    });
    std::fs::write(
        session_meta_path(engine),
        serde_json::to_vec_pretty(&meta).unwrap_or_default(),
    )
    .map_err(|e| EErr::new("filesystem", format!("Không lưu được phiên đăng nhập: {e}")))?;
    let mut buf: Vec<u8> = Vec::new();
    plist::to_writer_xml(&mut buf, &plist::Value::Dictionary(spd.clone()))
        .map_err(|e| EErr::new("filesystem", format!("Không mã hoá được phiên đăng nhập: {e}")))?;
    std::fs::write(session_spd_path(engine), buf)
        .map_err(|e| EErr::new("filesystem", format!("Không lưu được phiên đăng nhập: {e}")))?;
    Ok(())
}

/// Remembers a new team choice in the saved session so the next launch restores it.
fn update_saved_team(engine: &Engine, team_id: &str) {
    let path = session_meta_path(engine);
    let Ok(bytes) = std::fs::read(&path) else { return };
    let Ok(mut meta) = serde_json::from_slice::<Value>(&bytes) else { return };
    if let Some(obj) = meta.as_object_mut() {
        obj.insert("teamId".to_string(), json!(team_id));
        if let Ok(out) = serde_json::to_vec_pretty(&meta) {
            let _ = std::fs::write(&path, out);
        }
    }
}

fn make_anisette_provider(
    engine: &Arc<Engine>,
    anisette_url: &str,
) -> Result<RemoteV3AnisetteProvider, EErr> {
    Ok(RemoteV3AnisetteProvider::default_provider()
        .map_err(proto::classify)?
        .set_serial_number("0".to_string())
        .set_storage(make_storage(engine)?)
        .set_client_info_override(Some(AnisetteClientInfo {
            client_info:
                "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
                    .to_string(),
            user_agent: "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0".to_string(),
        }))
        .set_url(anisette_url))
}

/// Builds the developer session + sideloader from an authenticated AppleAccount,
/// picks the team, optionally persists the SPD so the next launch can restore
/// the session without the password / 2FA (like SideStore).
async fn build_session(
    engine: &Arc<Engine>,
    mut account: AppleAccount,
    email: String,
    anisette_url: String,
    preferred_team: Option<String>,
    persist: bool,
) -> Result<Session, EErr> {
    let name = account.get_name().ok();
    let spd_snapshot = account.spd.clone();
    let dev_session = DeveloperSession::from_account(&mut account)
        .await
        .map_err(proto::classify)?;

    let max_certs_callback: MaxCertsCallbackBox = Box::new(|certs: Vec<DevelopmentCertificate>| {
        Box::pin(async move {
            let arr: Vec<Value> = certs
                .iter()
                .map(|c| {
                    json!({
                        "name": c.name,
                        "serialNumber": c.serial_number,
                        "machineName": c.machine_name,
                        "certificateId": c.certificate_id,
                    })
                })
                .collect();
            let (tx, rx) = tokio::sync::oneshot::channel::<Option<Vec<String>>>();
            {
                *state::max_certs_tx().lock().unwrap() = Some(tx);
            }
            proto::emit(json!({ "event": "max_certs", "certs": arr }));
            match tokio::time::timeout(Duration::from_secs(600), rx).await {
                Ok(Ok(v)) => Ok(v),
                _ => Ok(None),
            }
        })
    });

    let mut sideloader: state::MySideloader =
        SideloaderBuilder::<MaxCertsCallbackBox, ExtensionsBehaviorCallbackBox>::new(
            dev_session,
            email.clone(),
        )
        .machine_name("Hoshino Sideload".to_string())
        .storage(make_storage(engine)?)
        .extensions_behavior(ExtensionsBehaviorSelection::Fixed(
            ExtensionsBehavior::ReuseMain,
        ))
        .max_certs_behavior(MaxCertsBehavior::Prompt(max_certs_callback))
        .build();

    let teams = sideloader
        .get_dev_session()
        .list_teams()
        .await
        .map_err(proto::classify)?;
    if teams.is_empty() {
        return Err(EErr::new(
            "auth",
            "Tài khoản Apple ID này không có team phát triển nào. Hãy dùng Apple ID thường (tài khoản miễn phí cũng được).",
        ));
    }
    let team = preferred_team
        .and_then(|id| teams.iter().find(|t| t.team_id == id).cloned())
        .unwrap_or_else(|| teams[0].clone());

    let (first_name, last_name) = match &name {
        Some((f, l)) => (Some(f.clone()), Some(l.clone())),
        None => (None, None),
    };

    if persist {
        if let Some(spd) = spd_snapshot.as_ref() {
            save_session_files(
                engine,
                &email,
                &anisette_url,
                first_name.as_deref(),
                last_name.as_deref(),
                &team.team_id,
                spd,
            )?;
        }
    }

    Ok(Session {
        sideloader,
        email,
        first_name,
        last_name,
        teams,
        team,
        anisette_url,
    })
}

/// Restores a previously saved session (no password, no 2FA). Used automatically
/// by `account_info` when the engine has no in-memory session yet.
async fn restore_session(engine: &Arc<Engine>) -> Result<Session, EErr> {
    let meta_bytes = std::fs::read(session_meta_path(engine)).map_err(|_| {
        EErr::new("not_logged_in", "Không có phiên đăng nhập đã lưu.")
    })?;
    let meta: Value = serde_json::from_slice(&meta_bytes)
        .map_err(|e| EErr::new("auth", format!("Phiên đăng nhập đã lưu bị hỏng: {e}")))?;
    let email = meta
        .get("email")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_lowercase();
    if email.is_empty() {
        return Err(EErr::new("auth", "Phiên đăng nhập đã lưu thiếu email."));
    }
    let anisette_url = meta
        .get("anisetteUrl")
        .and_then(|v| v.as_str())
        .unwrap_or("https://ani.sidestore.io")
        .to_string();
    let team_id = meta
        .get("teamId")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let spd_bytes = std::fs::read(session_spd_path(engine))
        .map_err(|e| EErr::new("auth", format!("Không đọc được phiên đăng nhập: {e}")))?;
    let spd: plist::Dictionary = plist::from_bytes(&spd_bytes)
        .map_err(|e| EErr::new("auth", format!("Phiên đăng nhập không hợp lệ: {e}")))?;

    let provider = make_anisette_provider(engine, &anisette_url)?;
    let mut account = AppleAccount::builder(&email)
        .anisette_provider(provider)
        .build()
        .await
        .map_err(proto::classify)?;
    account.spd = Some(spd);
    build_session(engine, account, email, anisette_url, team_id, false).await
}

async fn login_inner(
    engine: &Arc<Engine>,
    email: &str,
    password: &str,
    anisette_url: &str,
    team_id: Option<String>,
) -> Result<Value, EErr> {
    let provider = make_anisette_provider(engine, anisette_url)?;

    let tfa = move |params: TwoFactorCallbackParams| async move {
        // Register the reply channel BEFORE announcing the prompt, otherwise a fast
        // UI reply could arrive before the sender exists.
        let (tx, rx) = tokio::sync::oneshot::channel();
        {
            *state::tf_tx().lock().unwrap() = Some(tx);
        }
        proto::emit(json!({ "event": "two_factor", "params": params }));
        match tokio::time::timeout(Duration::from_secs(300), rx).await {
            Ok(Ok(resp)) => Ok(resp),
            _ => Ok(TwoFactorCallbackResponse::Abort),
        }
    };

    let account = AppleAccount::builder(email)
        .anisette_provider(provider)
        .login(password, tfa)
        .await
        .map_err(proto::classify)?;

    let session = build_session(
        engine,
        account,
        email.to_string(),
        anisette_url.to_string(),
        team_id,
        true,
    )
    .await?;
    let result = session_json(&session);
    proto::emit_log(
        "info",
        &format!(
            "Đăng nhập thành công: {email} — team {} ({})",
            session.team.name.clone().unwrap_or_default(),
            session.team.team_id
        ),
    );
    *engine.sideloader.lock().await = Some(session);
    Ok(result)
}

fn teams_json(teams: &[DeveloperTeam]) -> Vec<Value> {
    teams
        .iter()
        .map(|t| {
            json!({
                "teamId": t.team_id,
                "name": t.name,
                "type": t.r#type,
                "status": t.status,
            })
        })
        .collect()
}

fn session_json(s: &Session) -> Value {
    json!({
        "loggedIn": true,
        "email": s.email,
        "firstName": s.first_name,
        "lastName": s.last_name,
        "teamId": s.team.team_id,
        "teamName": s.team.name,
        "teams": teams_json(&s.teams),
        "anisetteUrl": s.anisette_url,
    })
}

async fn select_team(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let team_id = params
        .get("teamId")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;
    let team = session
        .teams
        .iter()
        .find(|t| t.team_id == team_id)
        .cloned()
        .ok_or_else(|| EErr::new("misc", format!("Không tìm thấy team {team_id} trong tài khoản.")))?;
    session.team = team.clone();
    update_saved_team(engine, &team.team_id);
    proto::emit_log(
        "info",
        &format!(
            "Đã chọn team {} ({})",
            team.name.clone().unwrap_or_default(),
            team.team_id
        ),
    );
    Ok(json!({ "teamId": team.team_id, "teamName": team.name }))
}

pub fn two_factor_response(params: Value) -> Result<Value, EErr> {
    let action = params
        .get("action")
        .and_then(|v| v.as_str())
        .unwrap_or("abort");
    let resp = match action {
        "submit_code" => TwoFactorCallbackResponse::SubmitCode(
            params
                .get("code")
                .and_then(|v| v.as_str())
                .unwrap_or("")
                .trim()
                .to_string(),
        ),
        "send_sms" => TwoFactorCallbackResponse::SendSms(
            params.get("numberId").and_then(|v| v.as_u64()).unwrap_or(1) as u32,
        ),
        "send_to_devices" => TwoFactorCallbackResponse::SendToDevices,
        "resend" => TwoFactorCallbackResponse::ResendCode,
        _ => TwoFactorCallbackResponse::Abort,
    };
    let tx = state::tf_tx().lock().unwrap().take();
    match tx {
        Some(tx) => {
            let _ = tx.send(resp);
            Ok(json!({ "sent": true }))
        }
        None => Err(EErr::new("misc", "Không có yêu cầu 2FA nào đang chờ.")),
    }
}

pub fn max_certs_response(params: Value) -> Result<Value, EErr> {
    let serials: Option<Vec<String>> = params
        .get("serials")
        .and_then(|v| v.as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|x| x.as_str().map(|s| s.to_string()))
                .collect()
        });
    let tx = state::max_certs_tx().lock().unwrap().take();
    match tx {
        Some(tx) => {
            let _ = tx.send(serials);
            Ok(json!({ "sent": true }))
        }
        None => Err(EErr::new("misc", "Không có yêu cầu thu hồi chứng chỉ nào đang chờ.")),
    }
}

/// Signing identity exported as PKCS#12 so it can be handed to LiveContainer
/// (JIT-less mode signs guest apps with the same certificate that signed the host app).
pub struct ExportedCert {
    pub p12: Vec<u8>,
    pub password: String,
    pub team_id: String,
    pub machine_id: String,
    pub serial_number: String,
}

/// Reuse (or create) the developer certificate of the logged-in account and
/// export certificate + private key as a password-protected .p12.
/// `password` defaults to the certificate's machine id (same convention SideStore uses).
pub async fn export_cert_p12_inner(
    engine: &Arc<Engine>,
    password: Option<String>,
) -> Result<ExportedCert, EErr> {
    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;
    let storage = make_storage(engine)?;
    let behavior: MaxCertsBehavior<MaxCertsCallbackBox> = MaxCertsBehavior::Error;
    let identity = CertificateIdentity::retrieve(
        "Hoshino Sideload",
        &session.email,
        session.sideloader.get_dev_session(),
        &session.team,
        storage.as_ref(),
        &behavior,
    )
    .await
    .map_err(proto::classify)?;

    let machine_id = identity.machine_id.clone();
    let serial_number = identity.get_serial_number();
    let password = password
        .filter(|p| !p.is_empty())
        .unwrap_or_else(|| {
            if machine_id.is_empty() {
                "hoshino".to_string()
            } else {
                machine_id.clone()
            }
        });
    let p12 = identity
        .as_p12(&password)
        .await
        .map_err(proto::classify)?;
    proto::emit_log(
        "info",
        &format!(
            "Đã xuất chứng chỉ ký (team {}, serial {}, {} bytes) dạng .p12",
            session.team.team_id,
            serial_number,
            p12.len()
        ),
    );
    Ok(ExportedCert {
        p12,
        password,
        team_id: session.team.team_id.clone(),
        machine_id,
        serial_number,
    })
}

async fn export_cert_p12(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let password = params
        .get("password")
        .and_then(|v| v.as_str())
        .map(|s| s.to_string());
    let exp = export_cert_p12_inner(engine, password).await?;
    Ok(json!({
        "p12Base64": BASE64_STANDARD.encode(&exp.p12),
        "password": exp.password,
        "teamId": exp.team_id,
        "machineId": exp.machine_id,
        "serialNumber": exp.serial_number,
        "size": exp.p12.len(),
    }))
}

async fn logout(engine: &Arc<Engine>) -> Result<Value, EErr> {
    *engine.sideloader.lock().await = None;
    clear_saved_session(engine);
    Ok(json!({ "ok": true }))
}

async fn account_info(engine: &Arc<Engine>) -> Result<Value, EErr> {
    let mut guard = engine.sideloader.lock().await;
    if let Some(s) = guard.as_ref() {
        return Ok(session_json(s));
    }
    // No in-memory session yet (fresh app launch): try the saved session so the
    // user stays signed in without password / 2FA.
    if has_saved_session(engine) {
        match restore_session(engine).await {
            Ok(session) => {
                let value = session_json(&session);
                proto::emit_log(
                    "info",
                    &format!(
                        "Đã khôi phục phiên đăng nhập: {} — team {} ({})",
                        session.email,
                        session.team.name.clone().unwrap_or_default(),
                        session.team.team_id
                    ),
                );
                *guard = Some(session);
                return Ok(value);
            }
            Err(e) => {
                proto::emit_log(
                    "warn",
                    &format!("Không khôi phục được phiên đăng nhập cũ: {}", e.message),
                );
            }
        }
    }
    Ok(json!({ "loggedIn": false }))
}

fn reset_anisette(engine: &Arc<Engine>) -> Result<Value, EErr> {
    let path = engine.storage_dir().join(ANISETTE_STATE_KEY);
    let deleted = match std::fs::remove_file(&path) {
        Ok(_) => true,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => false,
        Err(e) => return Err(EErr::new("filesystem", format!("Không xoá được trạng thái anisette: {e}"))),
    };
    clear_saved_session(engine);
    Ok(json!({ "deleted": deleted }))
}

async fn check_anisette(params: Value) -> Result<Value, EErr> {
    let raw = params
        .get("url")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .trim()
        .to_string();
    if raw.is_empty() {
        return Err(EErr::new("anisette", "URL máy chủ Anisette trống."));
    }
    let url = if raw.starts_with("http://") || raw.starts_with("https://") {
        raw.clone()
    } else {
        format!("https://{raw}")
    };
    let client = reqwest::Client::builder()
        .timeout(Duration::from_secs(15))
        .build()
        .map_err(|e| EErr::misc(e.to_string()))?;
    let started = Instant::now();
    let endpoint = format!("{}/v3/client_info", url.trim_end_matches('/'));
    match client.get(&endpoint).send().await {
        Ok(resp) => {
            let status = resp.status().as_u16();
            let text = resp.text().await.unwrap_or_default();
            let parsed: Option<Value> = serde_json::from_str(&text).ok();
            let ok = (200..300).contains(&status) && parsed.is_some();
            Ok(json!({
                "ok": ok,
                "status": status,
                "latencyMs": started.elapsed().as_millis() as u64,
                "clientInfo": parsed.as_ref().and_then(|v| v.get("client_info")).and_then(|v| v.as_str()),
                "userAgent": parsed.as_ref().and_then(|v| v.get("user_agent")).and_then(|v| v.as_str()),
                "url": url,
            }))
        }
        Err(e) => Ok(json!({
            "ok": false,
            "status": 0,
            "latencyMs": started.elapsed().as_millis() as u64,
            "error": e.to_string(),
            "url": url,
        })),
    }
}

// ---------------------------------------------------------------- IPA

fn inspect_ipa_cmd(params: Value) -> Result<Value, EErr> {
    let path = params.get("path").and_then(|v| v.as_str()).unwrap_or("");
    if path.is_empty() {
        return Err(EErr::new("invalid_ipa", "Thiếu đường dẫn file IPA."));
    }
    let meta = crate::ipa::inspect_ipa(Path::new(path))
        .map_err(|e| EErr::new("invalid_ipa", e))?;
    serde_json::to_value(meta).map_err(|e| EErr::misc(e.to_string()))
}

fn read_embedded_profile(bundle: &Path) -> (Option<String>, Option<String>, Option<String>) {
    let Ok(data) = std::fs::read(bundle.join("embedded.mobileprovision")) else {
        return (None, None, None);
    };
    let Ok(profile) = ProvisioningProfile::parse(&data) else {
        return (None, None, None);
    };
    let dict = profile.plist();
    let expires = dict
        .get("ExpirationDate")
        .and_then(|v| v.as_date())
        .map(|d| date_to_iso(d.to_owned()));
    let name = dict
        .get("Name")
        .and_then(|v| v.as_string())
        .map(|s| s.to_string());
    let uuid = dict
        .get("UUID")
        .and_then(|v| v.as_string())
        .map(|s| s.to_string());
    (expires, name, uuid)
}

async fn install_ipa(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let udid = params
        .get("udid")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let path = params
        .get("path")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    let increased = params
        .get("increasedMemoryLimit")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);

    if udid.is_empty() {
        return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
    }
    let ipa_path = PathBuf::from(&path);
    if !ipa_path.is_file() {
        return Err(EErr::new(
            "invalid_ipa",
            format!("Không tìm thấy file IPA: {path}"),
        ));
    }

    let meta =
        crate::ipa::inspect_ipa(&ipa_path).map_err(|e| EErr::new("invalid_ipa", e))?;
    proto::emit_log(
        "info",
        &format!(
            "Bắt đầu cài {} ({}) v{} lên thiết bị {}",
            meta.name, meta.bundle_id, meta.version, udid
        ),
    );

    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;

    let provider = provider_for(&udid).await?;
    let team = session.team.clone();
    // The on-device tunnel may need a moment (WireGuard rekey, VPN just came
    // back to foreground), so retry the first device round-trip a few times.
    let mut info: Option<IdeviceInfo> = None;
    let mut info_err = String::new();
    for attempt in 1..=3u64 {
        match tokio::time::timeout(Duration::from_secs(12), IdeviceInfo::from_device(&provider)).await {
            Ok(Ok(v)) => {
                info = Some(v);
                break;
            }
            Ok(Err(e)) => {
                info_err = proto::format_report(&e);
                if attempt < 3 {
                    proto::emit_log(
                        "warn",
                        &format!("Kết nối thiết bị thất bại (lần {attempt}): {info_err} — thử lại…"),
                    );
                    tokio::time::sleep(Duration::from_millis(700 * attempt)).await;
                }
            }
            Err(_) => {
                info_err = "Hết thời gian chờ thiết bị".to_string();
                if attempt < 3 {
                    proto::emit_log(
                        "warn",
                        &format!("Hết thời gian chờ thiết bị (lần {attempt}) — thử lại…"),
                    );
                    tokio::time::sleep(Duration::from_millis(700 * attempt)).await;
                }
            }
        }
    }
    let info = match info {
        Some(v) => v,
        None => {
            return Err(EErr::new(
                "device_coms",
                format!(
                    "Không kết nối được tới iPhone qua tunnel sau 3 lần thử. Kiểm tra VPN loopback đã bật chưa. Chi tiết: {info_err}"
                ),
            ));
        }
    };
    session
        .sideloader
        .get_dev_session()
        .ensure_device_registered(&team, &info.name, &info.udid, None)
        .await
        .map_err(proto::classify)?;

    proto::emit_progress("install", "prepare", 0.05);

    let sign_cb = |v: f32| async move {
        proto::emit_progress("install", "sign", v.clamp(0.0, 1.0));
    };
    let (signed_path, special) = session
        .sideloader
        .sign_app(
            ipa_path.clone(),
            Some(team.clone()),
            increased,
            Some(sign_cb),
            None,
            Some(&udid),
        )
        .await
        .map_err(proto::classify)?;

    // The signed Info.plist carries the final (team-suffixed) bundle id.
    let signed_info: Option<plist::Dictionary> = std::fs::read(signed_path.join("Info.plist"))
        .ok()
        .and_then(|b| plist::from_bytes(&b).ok());
    let pick = |k: &str| -> Option<String> {
        signed_info
            .as_ref()
            .and_then(|d| d.get(k))
            .and_then(|v| v.as_string())
            .map(|s| s.to_string())
    };
    let installed_bundle_id = pick("CFBundleIdentifier")
        .unwrap_or_else(|| format!("{}.{}", meta.bundle_id, team.team_id));
    let installed_name = pick("CFBundleDisplayName")
        .or_else(|| pick("CFBundleName"))
        .unwrap_or_else(|| meta.name.clone());
    let installed_version =
        pick("CFBundleShortVersionString").unwrap_or_else(|| meta.version.clone());

    let (expires_at, profile_name, profile_uuid) = read_embedded_profile(&signed_path);
    proto::emit_log(
        "info",
        &format!(
            "Đã ký xong ({}), bắt đầu truyền sang iPhone...",
            profile_name.clone().unwrap_or_else(|| "profile".into())
        ),
    );

    let install_res: Result<(), EErr> = if ondevice::is_active() {
        proto::emit_log(
            "info",
            "Chế độ trên iPhone: truyền IPA qua tunnel (tự kết nối lại nếu đứt)…",
        );
        crate::localinstall::install_on_device(&provider, &signed_path, &|pct| {
            let phase = if pct < 70 { "upload" } else { "installing" };
            proto::emit_progress("install", phase, (pct as f32) / 100.0);
        })
        .await
    } else {
        isideload::sideload::install::install_app(&provider, &signed_path, |pct| {
            let phase = if pct < 70 { "upload" } else { "installing" };
            proto::emit_progress("install", phase, (pct as f32) / 100.0);
        })
        .await
        .map_err(proto::classify)
    };

    let _ = std::fs::remove_dir_all(&signed_path);
    install_res?;

    proto::emit_progress("install", "done", 1.0);
    proto::emit_log(
        "info",
        &format!("Cài đặt thành công: {} ({})", installed_name, installed_bundle_id),
    );

    Ok(json!({
        "bundleId": installed_bundle_id,
        "originalBundleId": meta.bundle_id,
        "name": installed_name,
        "version": installed_version,
        "expiresAt": expires_at,
        "profileName": profile_name,
        "profileUuid": profile_uuid,
        "specialApp": special.map(|s| s.to_string()),
        "iconBase64": meta.icon_base64,
    }))
}

// ---------------------------------------------------------------- device apps

async fn list_installed_apps(params: Value) -> Result<Value, EErr> {
    let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
    if udid.is_empty() {
        return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
    }
    let provider = provider_for(udid).await?;
    let mut client = InstallationProxyClient::connect(&provider)
        .await
        .map_err(device_coms)?;
    let apps = client
        .get_apps(Some("User"), None)
        .await
        .map_err(device_coms)?;

    let mut list: Vec<Value> = Vec::new();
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
        list.push(json!({
            "bundleId": bundle_id,
            "name": name,
            "version": get("CFBundleShortVersionString").unwrap_or_default(),
            "applicationType": get("ApplicationType").unwrap_or_default(),
        }));
    }
    list.sort_by(|a, b| {
        let an = a["name"].as_str().unwrap_or("").to_lowercase();
        let bn = b["name"].as_str().unwrap_or("").to_lowercase();
        an.cmp(&bn)
    });

    Ok(json!({ "apps": list }))
}

async fn uninstall_app(params: Value) -> Result<Value, EErr> {
    let udid = params.get("udid").and_then(|v| v.as_str()).unwrap_or("");
    let bundle_id = params
        .get("bundleId")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if udid.is_empty() {
        return Err(EErr::new("no_device", "Chưa chọn thiết bị."));
    }
    if bundle_id.is_empty() {
        return Err(EErr::new("misc", "Thiếu bundle ID của ứng dụng cần gỡ."));
    }
    let provider = provider_for(udid).await?;
    let mut client = InstallationProxyClient::connect(&provider)
        .await
        .map_err(device_coms)?;
    client
        .uninstall(bundle_id.clone(), None)
        .await
        .map_err(device_coms)?;
    proto::emit_log("info", &format!("Đã gỡ {bundle_id} khỏi thiết bị"));
    Ok(json!({ "ok": true }))
}

// ---------------------------------------------------------------- developer account management

async fn list_certs(engine: &Arc<Engine>) -> Result<Value, EErr> {
    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;
    let team = session.team.clone();
    let certs = session
        .sideloader
        .get_dev_session()
        .list_all_development_certs(&team, None)
        .await
        .map_err(proto::classify)?;
    let arr: Vec<Value> = certs
        .into_iter()
        .map(|c| {
            json!({
                "name": c.name,
                "serialNumber": c.serial_number,
                "machineName": c.machine_name,
                "machineId": c.machine_id,
                "certificateId": c.certificate_id,
                "status": c.status,
                "expirationDate": c.expiration_date.map(date_to_iso),
            })
        })
        .collect();
    Ok(json!({ "certs": arr }))
}

async fn revoke_cert(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let serial = params
        .get("serialNumber")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if serial.is_empty() {
        return Err(EErr::new("misc", "Thiếu số serial chứng chỉ."));
    }
    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;
    let team = session.team.clone();
    session
        .sideloader
        .get_dev_session()
        .revoke_development_cert(&team, &serial, None)
        .await
        .map_err(proto::classify)?;
    proto::emit_log("info", &format!("Đã thu hồi chứng chỉ {serial}"));
    Ok(json!({ "ok": true }))
}

async fn list_app_ids(engine: &Arc<Engine>) -> Result<Value, EErr> {
    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;
    let team = session.team.clone();
    let resp = session
        .sideloader
        .get_dev_session()
        .list_app_ids(&team, None)
        .await
        .map_err(proto::classify)?;
    let arr: Vec<Value> = resp
        .app_ids
        .into_iter()
        .map(|a| {
            json!({
                "appIdId": a.app_id_id,
                "identifier": a.identifier,
                "name": a.name,
                "expirationDate": a.expiration_date.map(date_to_iso),
            })
        })
        .collect();
    Ok(json!({
        "appIds": arr,
        "maxQuantity": resp.max_quantity,
        "availableQuantity": resp.available_quantity,
    }))
}

async fn delete_app_id(engine: &Arc<Engine>, params: Value) -> Result<Value, EErr> {
    let app_id_id = params
        .get("appIdId")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if app_id_id.is_empty() {
        return Err(EErr::new("misc", "Thiếu appIdId."));
    }
    let mut guard = engine.sideloader.lock().await;
    let session = guard.as_mut().ok_or_else(not_logged_in)?;
    let team = session.team.clone();
    session
        .sideloader
        .get_dev_session()
        .delete_app_id(&team, &app_id_id, None)
        .await
        .map_err(proto::classify)?;
    proto::emit_log("info", &format!("Đã xoá App ID {app_id_id}"));
    Ok(json!({ "ok": true }))
}
