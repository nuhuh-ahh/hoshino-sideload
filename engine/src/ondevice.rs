//! On-device transport (iPhone only).
//!
//! On iOS there is no usbmuxd, so the engine reaches its own device through a
//! loopback WireGuard tunnel (the same idea as SideStore's VPN profile):
//!
//!   our engine ──TCP──▶ 10.7.0.1:<port> ──utun──▶ VPN app ──WireGuard──▶
//!   127.0.0.1:51820 (this module) ──swap src/dst IP──▶ back through utun ──▶
//!   device's own TCP stack (lockdownd, installation_proxy, AFC…)
//!
//! `start_vpn_responder` is a tiny boringtun responder that decrypts packets
//! coming from the VPN profile and bounces them back with source/destination
//! swapped, which lets the device talk to its own services on 10.7.0.1.
//! `DeviceProvider::Local` is a TCP provider (idevice::provider::TcpProvider)
//! pointed at that tunnel address, carrying the pairing file saved from the
//! first provisioning on the PC.

use std::future::Future;
use std::net::{IpAddr, Ipv4Addr, SocketAddrV4};
use std::pin::Pin;
use std::str::FromStr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use boringtun::crypto::{X25519PublicKey, X25519SecretKey};
use boringtun::noise::{Tunn, TunnResult};
use idevice::Idevice;
use idevice::IdeviceError;
use idevice::pairing_file::PairingFile;
use idevice::provider::{IdeviceProvider, TcpProvider, UsbmuxdProvider};
use serde_json::{json, Value};

use crate::proto::{self, EErr};

/// Address the VPN profile routes to the device's own services.
pub const DEFAULT_DEVICE_IP: &str = "10.7.0.1";
/// UDP socket our in-app WireGuard responder listens on (matches the VPN profile).
pub const VPN_BIND: &str = "127.0.0.1:51820";

/// Static keys of the loopback tunnel. The client half is public on purpose:
/// the tunnel only carries traffic between the VPN app and this app on the
/// same phone, never over a network.
const SERVER_PRIVATE_KEY: &str = "tNcE265Eg9aYVVVLzzuTO3M3kBO7Lo3LnWrKX+F2cZc=";
const CLIENT_PUBLIC_KEY: &str = "NtbuNBtkCT5QkapYAnDNiM0XAnfhnv1mzXFcTsgzI3M=";
pub const VPN_CLIENT_PRIVATE_KEY: &str = "VyPdmqE71TeLbb7SFniqXi+4r/Gp5ppy6YjDu+vT1Ys=";
pub const VPN_SERVER_PUBLIC_KEY: &str = "cZPQhX9mrOzKPxpvPHrz3I4KfOZoFpIcCuxDksWmuxo=";

/// Device provider that works both over USB (PC) and over the on-device tunnel.
#[derive(Debug)]
pub enum DeviceProvider {
    Usb(UsbmuxdProvider),
    Local(TcpProvider),
}

impl IdeviceProvider for DeviceProvider {
    fn connect(
        &self,
        port: u16,
    ) -> Pin<Box<dyn Future<Output = Result<Idevice, IdeviceError>> + Send>> {
        match self {
            Self::Usb(p) => p.connect(port),
            Self::Local(p) => p.connect(port),
        }
    }

    fn label(&self) -> &str {
        match self {
            Self::Usb(p) => p.label(),
            Self::Local(p) => p.label(),
        }
    }

    fn get_pairing_file(
        &self,
    ) -> Pin<Box<dyn Future<Output = Result<PairingFile, IdeviceError>> + Send>> {
        match self {
            Self::Usb(p) => p.get_pairing_file(),
            Self::Local(p) => p.get_pairing_file(),
        }
    }
}

#[derive(Clone)]
struct OnDeviceState {
    pairing_path: String,
    udid: String,
    device_ip: IpAddr,
    pairing: PairingFile,
}

static STATE: OnceLock<Mutex<Option<OnDeviceState>>> = OnceLock::new();
static VPN_RUNNING: AtomicBool = AtomicBool::new(false);

fn state_cell() -> &'static Mutex<Option<OnDeviceState>> {
    STATE.get_or_init(|| Mutex::new(None))
}

pub fn is_active() -> bool {
    state_cell().lock().map(|g| g.is_some()).unwrap_or(false)
}

pub fn device_udid() -> Option<String> {
    state_cell().lock().ok().and_then(|g| g.as_ref().map(|s| s.udid.clone()))
}

pub fn vpn_running() -> bool {
    VPN_RUNNING.load(Ordering::Relaxed)
}

/// Returns a Local provider when the engine runs on-device, `Ok(None)` on a PC.
pub fn local_provider(udid: &str) -> Result<Option<DeviceProvider>, EErr> {
    let guard = state_cell().lock().map_err(|_| EErr::misc("on-device state bị khoá"))?;
    let Some(state) = guard.as_ref() else {
        return Ok(None);
    };
    if !udid.is_empty() && udid != state.udid {
        return Err(EErr::new(
            "no_device",
            format!(
                "UDID {udid} không khớp thiết bị trong pairing file ({})",
                state.udid
            ),
        ));
    }
    Ok(Some(DeviceProvider::Local(TcpProvider {
        addr: state.device_ip,
        scope_id: None,
        pairing_file: state.pairing.clone(),
        label: "hoshino-ondevice".to_string(),
    })))
}

/// The WireGuard profile the user imports into a VPN app (LocalDevVPN / StosVPN /
/// WireGuard). Same layout SideStore uses: client 10.7.0.10/24 talking to the
/// device address 10.7.0.1 through the app-local endpoint 127.0.0.1:51820.
pub fn vpn_config_text() -> String {
    format!(
        "[Interface]\nPrivateKey = {VPN_CLIENT_PRIVATE_KEY}\nAddress = 10.7.0.10/24\n\n[Peer]\nPublicKey = {VPN_SERVER_PUBLIC_KEY}\nAllowedIPs = 10.7.0.1/32\nEndpoint = {VPN_BIND}\nPersistentKeepalive = 25\n"
    )
}

fn pairing_udid(bytes: &[u8]) -> Result<String, EErr> {
    let value: plist::Value = plist::from_bytes(bytes)
        .map_err(|e| EErr::new("trust", format!("Pairing file không hợp lệ: {e}")))?;
    let udid = value
        .as_dictionary()
        .and_then(|d| d.get("UDID"))
        .and_then(|v| v.as_string())
        .unwrap_or("")
        .to_string();
    if udid.is_empty() {
        return Err(EErr::new(
            "trust",
            "Pairing file thiếu UDID. Hãy gửi lại pairing file từ Hoshino Sideload trên máy tính.",
        ));
    }
    Ok(udid)
}

/// Initialise on-device mode: load the pairing file saved from the PC and start
/// the loopback WireGuard responder.
pub fn init(pairing_path: &str, device_ip: Option<&str>, start_vpn: bool) -> Result<Value, EErr> {
    let bytes = std::fs::read(pairing_path)
        .map_err(|e| EErr::new("trust", format!("Không đọc được pairing file {pairing_path}: {e}")))?;
    let udid = pairing_udid(&bytes)?;
    let pairing = PairingFile::from_bytes(&bytes)
        .map_err(|e| EErr::new("trust", format!("Không phân tích được pairing file: {e}")))?;
    let ip_text = device_ip
        .map(|s| s.trim())
        .filter(|s| !s.is_empty())
        .unwrap_or(DEFAULT_DEVICE_IP);
    let device_ip = IpAddr::from_str(ip_text)
        .map_err(|e| EErr::new("misc", format!("Địa chỉ tunnel không hợp lệ ({ip_text}): {e}")))?;

    {
        let mut guard = state_cell().lock().map_err(|_| EErr::misc("on-device state bị khoá"))?;
        *guard = Some(OnDeviceState {
            pairing_path: pairing_path.to_string(),
            udid: udid.clone(),
            device_ip,
            pairing,
        });
    }

    let mut vpn_err: Option<String> = None;
    if start_vpn {
        if let Err(e) = start_vpn_responder(SocketAddrV4::new(Ipv4Addr::LOCALHOST, 51820)) {
            vpn_err = Some(e.message.clone());
        }
    }
    proto::emit_log(
        "info",
        &format!(
            "Chế độ trên iPhone: thiết bị {udid}, tunnel {device_ip}, VPN loopback {}",
            if vpn_running() { "đang chạy" } else { "chưa chạy" }
        ),
    );
    Ok(json!({
        "active": true,
        "udid": udid,
        "deviceIp": device_ip.to_string(),
        "pairingPath": pairing_path,
        "vpnRunning": vpn_running(),
        "vpnError": vpn_err,
    }))
}

pub fn status() -> Value {
    let guard = state_cell().lock().ok();
    let state = guard.as_ref().and_then(|g| g.as_ref());
    json!({
        "active": state.is_some(),
        "udid": state.map(|s| s.udid.clone()),
        "deviceIp": state.map(|s| s.device_ip.to_string()),
        "pairingPath": state.map(|s| s.pairing_path.clone()),
        "vpnRunning": vpn_running(),
        "vpnConfig": vpn_config_text(),
    })
}

/// boringtun responder: decrypt WireGuard packets from the VPN app, swap the
/// source/destination IPv4 addresses and send them back through the tunnel so
/// the device's own stack accepts them as coming from 10.7.0.1.
fn start_vpn_responder(bind: SocketAddrV4) -> Result<(), EErr> {
    if VPN_RUNNING.swap(true, Ordering::SeqCst) {
        return Ok(());
    }
    let server_private = X25519SecretKey::from_str(SERVER_PRIVATE_KEY)
        .map_err(|_| EErr::misc("Khoá WireGuard server không hợp lệ"))?;
    let client_public = X25519PublicKey::from_str(CLIENT_PUBLIC_KEY)
        .map_err(|_| EErr::misc("Khoá WireGuard client không hợp lệ"))?;
    let tun = Tunn::new(Arc::new(server_private), Arc::new(client_public), None, None, 0, None)
        .map_err(|e| EErr::misc(format!("Không tạo được WireGuard tunnel: {e}")))?;

    let spawned = std::thread::Builder::new()
        .name("hoshino-vpn-loopback".to_string())
        .spawn(move || {
            let socket = loop {
                match std::net::UdpSocket::bind(bind) {
                    Ok(s) => break s,
                    Err(e) if e.kind() == std::io::ErrorKind::AddrInUse => {
                        std::thread::sleep(Duration::from_millis(100));
                    }
                    Err(e) => {
                        proto::emit_log("error", &format!("VPN loopback không bind được {bind}: {e}"));
                        VPN_RUNNING.store(false, Ordering::SeqCst);
                        return;
                    }
                }
            };
            let _ = socket.set_read_timeout(Some(Duration::from_millis(100)));
            let mut wire = [0u8; 2048];
            let mut plain = [0u8; 2176];
            let mut out = [0u8; 2176];
            proto::emit_log("info", &format!("VPN loopback đang lắng nghe {bind}"));
            loop {
                match socket.recv_from(&mut wire) {
                    Ok((n, peer)) => {
                        match tun.decapsulate(Some(peer.ip()), &wire[..n], &mut plain) {
                            TunnResult::Done | TunnResult::Err(_) => {}
                            TunnResult::WriteToNetwork(pkt) => {
                                let _ = socket.send_to(pkt, peer);
                                loop {
                                    match tun.decapsulate(Some(peer.ip()), &[], &mut plain) {
                                        TunnResult::WriteToNetwork(pkt) => {
                                            let _ = socket.send_to(pkt, peer);
                                        }
                                        _ => break,
                                    }
                                }
                            }
                            TunnResult::WriteToTunnelV4(pkt, _addr) => {
                                if pkt.len() >= 20 {
                                    // Swap IPv4 source (bytes 12..16) and destination (16..20).
                                    for i in 0..4 {
                                        pkt.swap(12 + i, 16 + i);
                                    }
                                    if let TunnResult::WriteToNetwork(enc) =
                                        tun.encapsulate(pkt, &mut out)
                                    {
                                        let _ = socket.send_to(enc, peer);
                                    }
                                }
                            }
                            TunnResult::WriteToTunnelV6(..) => {}
                        }
                    }
                    Err(e)
                        if e.kind() == std::io::ErrorKind::WouldBlock
                            || e.kind() == std::io::ErrorKind::TimedOut => {}
                    Err(e) => {
                        proto::emit_log("warn", &format!("VPN loopback dừng: {e}"));
                        break;
                    }
                }
            }
            VPN_RUNNING.store(false, Ordering::SeqCst);
        });

    match spawned {
        Ok(_) => Ok(()),
        Err(e) => {
            VPN_RUNNING.store(false, Ordering::SeqCst);
            Err(EErr::misc(format!("Không tạo được luồng VPN loopback: {e}")))
        }
    }
}

/// `ondevice_init` command handler.
pub fn init_cmd(params: &Value) -> Result<Value, EErr> {
    let path = params
        .get("pairingPath")
        .and_then(|v| v.as_str())
        .unwrap_or("")
        .to_string();
    if path.is_empty() {
        return Err(EErr::new("trust", "Thiếu đường dẫn pairing file."));
    }
    let ip = params.get("deviceIp").and_then(|v| v.as_str());
    let start_vpn = params
        .get("startVpn")
        .and_then(|v| v.as_bool())
        .unwrap_or(true);
    init(&path, ip, start_vpn)
}

/// `ondevice_status` command handler.
pub fn status_cmd() -> Value {
    status()
}

