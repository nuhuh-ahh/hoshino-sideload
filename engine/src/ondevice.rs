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
use std::net::{IpAddr, Ipv4Addr, SocketAddr, SocketAddrV4, UdpSocket};
use std::pin::Pin;
use std::str::FromStr;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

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
/// Supervisor thread spawned (it restarts the socket loop on errors).
static VPN_STARTED: AtomicBool = AtomicBool::new(false);
/// UDP socket currently bound and serving packets.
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
        // Give the thread a moment to bind so the status is accurate.
        for _ in 0..30 {
            if vpn_running() {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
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

/// Largest inner IPv4 packet we hand to WireGuard in one go. Bigger packets
/// (TCP segmentation offload from the VPN app's utun) are split into IPv4
/// fragments first, so every encrypted datagram stays well below the
/// loopback UDP datagram limit.
const INNER_MTU: usize = 1400;

fn make_tunn() -> Result<Box<Tunn>, EErr> {
    let server_private = X25519SecretKey::from_str(SERVER_PRIVATE_KEY)
        .map_err(|_| EErr::misc("Khoá WireGuard server không hợp lệ"))?;
    let client_public = X25519PublicKey::from_str(CLIENT_PUBLIC_KEY)
        .map_err(|_| EErr::misc("Khoá WireGuard client không hợp lệ"))?;
    Tunn::new(Arc::new(server_private), Arc::new(client_public), None, None, 0, None)
        .map_err(|e| EErr::misc(format!("Không tạo được WireGuard tunnel: {e}")))
}

/// Raise the UDP socket buffers: the default (a few KB on iOS) overflows as
/// soon as the VPN app sends a burst of encrypted packets, which makes big
/// transfers (IPA upload) crawl or stall.
#[cfg(unix)]
fn tune_udp_socket(socket: &UdpSocket, bytes: i32) {
    use std::os::unix::io::AsRawFd;
    let fd = socket.as_raw_fd();
    let size = std::mem::size_of::<i32>() as libc::socklen_t;
    unsafe {
        let val = bytes;
        let ptr = &val as *const i32 as *const libc::c_void;
        let _ = libc::setsockopt(fd, libc::SOL_SOCKET, libc::SO_RCVBUF, ptr, size);
        let _ = libc::setsockopt(fd, libc::SOL_SOCKET, libc::SO_SNDBUF, ptr, size);
    }
}

#[cfg(not(unix))]
fn tune_udp_socket(_socket: &UdpSocket, _bytes: i32) {}

fn ip_checksum(header: &[u8]) -> u16 {
    let mut sum: u32 = 0;
    let mut i = 0;
    while i + 1 < header.len() {
        sum += u16::from_be_bytes([header[i], header[i + 1]]) as u32;
        i += 2;
    }
    if i < header.len() {
        sum += (header[i] as u32) << 8;
    }
    while (sum >> 16) != 0 {
        sum = (sum & 0xffff) + (sum >> 16);
    }
    !(sum as u16)
}

fn send_inner(tun: &Tunn, inner: &[u8], out: &mut [u8], socket: &UdpSocket, peer: SocketAddr) {
    if inner.len() + 32 > out.len() {
        return;
    }
    if let TunnResult::WriteToNetwork(enc) = tun.encapsulate(inner, out) {
        let _ = socket.send_to(enc, peer);
    }
}

/// Swap source/destination of an IPv4 packet and send it back through the
/// tunnel (fragmenting it when it is larger than `INNER_MTU`).
fn reflect_ipv4(tun: &Tunn, pkt: &mut [u8], out: &mut [u8], socket: &UdpSocket, peer: SocketAddr) {
    if pkt.len() < 20 {
        return;
    }
    // Swapping the two addresses keeps the IP header checksum valid (the
    // one's-complement sum is commutative) and the TCP/UDP checksum too.
    for i in 0..4 {
        pkt.swap(12 + i, 16 + i);
    }
    let ihl = ((pkt[0] & 0x0f) as usize) * 4;
    let total = u16::from_be_bytes([pkt[2], pkt[3]]) as usize;
    let total = total.min(pkt.len());
    if ihl < 20 || ihl > 60 || total < ihl {
        return;
    }
    if total <= INNER_MTU {
        send_inner(tun, &pkt[..total], out, socket, peer);
        return;
    }
    // IPv4 fragmentation of the payload (chunks are multiples of 8 bytes).
    let id = [pkt[4], pkt[5]];
    let mut header = [0u8; 60];
    header[..ihl].copy_from_slice(&pkt[..ihl]);
    let payload_len = total - ihl;
    let mut frag = [0u8; INNER_MTU + 60];
    let mut offset = 0usize;
    while offset < payload_len {
        let chunk = (payload_len - offset).min(INNER_MTU & !7);
        let more = offset + chunk < payload_len;
        let frag_len = ihl + chunk;
        frag[..ihl].copy_from_slice(&header[..ihl]);
        frag[0] = (4 << 4) | ((ihl / 4) as u8);
        frag[2] = (frag_len >> 8) as u8;
        frag[3] = frag_len as u8;
        frag[4] = id[0];
        frag[5] = id[1];
        let flags_off: u16 = (if more { 0x2000 } else { 0 }) | (((offset / 8) as u16) & 0x1fff);
        frag[6] = (flags_off >> 8) as u8;
        frag[7] = flags_off as u8;
        frag[10] = 0;
        frag[11] = 0;
        let sum = ip_checksum(&frag[..ihl]);
        frag[10] = (sum >> 8) as u8;
        frag[11] = sum as u8;
        frag[ihl..frag_len].copy_from_slice(&pkt[ihl + offset..ihl + offset + chunk]);
        send_inner(tun, &frag[..frag_len], out, socket, peer);
        offset += chunk;
    }
}

/// Drain boringtun's internal packet queue (packets that were waiting for a
/// session). Called with an empty datagram, as boringtun requires.
fn flush_queue(tun: &Tunn, plain: &mut [u8], out: &mut [u8], socket: &UdpSocket, peer: SocketAddr) {
    for _ in 0..16 {
        match tun.decapsulate(Some(peer.ip()), &[], plain) {
            TunnResult::WriteToNetwork(pkt) => {
                let _ = socket.send_to(pkt, peer);
            }
            TunnResult::WriteToTunnelV4(pkt, _) => {
                reflect_ipv4(tun, pkt, out, socket, peer);
            }
            _ => break,
        }
    }
}

/// Bind the loopback UDP socket and serve until an unrecoverable socket error.
fn responder_loop(bind: SocketAddrV4) -> Result<(), String> {
    let socket = UdpSocket::bind(bind).map_err(|e| format!("không bind được {bind}: {e}"))?;
    tune_udp_socket(&socket, 4 * 1024 * 1024);
    let _ = socket.set_read_timeout(Some(Duration::from_millis(25)));

    let mut tun = make_tunn().map_err(|e| e.message)?;
    // Large buffers: inner packets can be up to 64 KB when the VPN app passes
    // TSO packets through.
    let mut wire = vec![0u8; 70_000];
    let mut plain = vec![0u8; 70_000];
    let mut out = vec![0u8; 70_000];

    let mut last_peer: Option<SocketAddr> = None;
    let mut last_timer = Instant::now();
    let mut last_log = Instant::now();
    let mut packets: u64 = 0;
    let mut bytes: u64 = 0;
    let mut started = Instant::now();

    VPN_RUNNING.store(true, Ordering::SeqCst);
    proto::emit_log("info", &format!("VPN loopback đang lắng nghe {bind} (bộ đệm 4 MB)"));
    loop {
        match socket.recv_from(&mut wire) {
            Ok((n, peer)) => {
                last_peer = Some(peer);
                match tun.decapsulate(Some(peer.ip()), &wire[..n], &mut plain) {
                    TunnResult::WriteToTunnelV4(pkt, _) => {
                        packets += 1;
                        bytes += pkt.len() as u64;
                        reflect_ipv4(&tun, pkt, &mut out, &socket, peer);
                    }
                    TunnResult::WriteToNetwork(pkt) => {
                        let _ = socket.send_to(pkt, peer);
                    }
                    TunnResult::WriteToTunnelV6(..) | TunnResult::Done => {}
                    TunnResult::Err(_) => {
                        // Handshake retries / replay drops are normal noise here.
                    }
                }
                flush_queue(&tun, &mut plain, &mut out, &socket, peer);
            }
            Err(e)
                if e.kind() == std::io::ErrorKind::WouldBlock
                    || e.kind() == std::io::ErrorKind::TimedOut => {}
            Err(e) => return Err(format!("recv: {e}")),
        }

        // Keep WireGuard timers alive: rekey, keepalive, handshake retries.
        if last_timer.elapsed() >= Duration::from_millis(100) {
            last_timer = Instant::now();
            if let Some(peer) = last_peer {
                match tun.update_timers(&mut out) {
                    TunnResult::WriteToNetwork(pkt) => {
                        let _ = socket.send_to(pkt, peer);
                    }
                    TunnResult::Err(_) => {
                        // Session expired after a long idle period: start over
                        // and send a fresh handshake towards the VPN app.
                        tun = make_tunn().map_err(|e| e.message)?;
                        if let TunnResult::WriteToNetwork(pkt) = tun.encapsulate(&[], &mut out) {
                            let _ = socket.send_to(pkt, peer);
                        }
                    }
                    _ => {}
                }
                flush_queue(&tun, &mut plain, &mut out, &socket, peer);
            }
        }

        if last_log.elapsed() >= Duration::from_secs(30) {
            if packets > 0 {
                let secs = started.elapsed().as_secs_f64().max(0.001);
                proto::emit_log(
                    "info",
                    &format!(
                        "Tunnel loopback: {} gói / {:.1} MB ({:.1} MB/s)",
                        packets,
                        bytes as f64 / 1_048_576.0,
                        bytes as f64 / 1_048_576.0 / secs
                    ),
                );
            }
            last_log = Instant::now();
            packets = 0;
            bytes = 0;
            started = Instant::now();
        }
    }
}

/// boringtun responder supervisor: decrypts WireGuard packets from the VPN app,
/// swaps the source/destination IPv4 addresses and sends them back through the
/// tunnel so the device's own stack accepts them as coming from 10.7.0.1.
/// Restarts the socket loop automatically if it ever stops.
fn start_vpn_responder(bind: SocketAddrV4) -> Result<(), EErr> {
    if VPN_STARTED.swap(true, Ordering::SeqCst) {
        return Ok(());
    }
    let spawned = std::thread::Builder::new()
        .name("hoshino-vpn-loopback".to_string())
        .spawn(move || {
            loop {
                if let Err(e) = responder_loop(bind) {
                    VPN_RUNNING.store(false, Ordering::SeqCst);
                    proto::emit_log("warn", &format!("VPN loopback dừng: {e} — khởi động lại sau 1 giây"));
                    std::thread::sleep(Duration::from_secs(1));
                }
            }
        });

    match spawned {
        Ok(_) => Ok(()),
        Err(e) => {
            VPN_STARTED.store(false, Ordering::SeqCst);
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

