import Foundation
import SwiftUI
import UIKit

enum BridgeError: Error {
    case badUrl
    case unauthorized
    case server(String)

    var message: String {
        switch self {
        case .badUrl: return "Địa chỉ máy tính không hợp lệ."
        case .unauthorized: return "Sai mã kết nối (token). Xem lại mã trong Cài đặt trên máy tính."
        case .server(let m): return m
        }
    }
}

@MainActor
final class BridgeClient: ObservableObject {
    @Published var state: FullState?
    @Published var connected = false
    @Published var connecting = false
    @Published var lastError: String?
    @Published var serverUrl: String
    @Published var token: String
    @Published var pendingTfa: TfaRequest?
    @Published var pendingMaxCerts: MaxCertsRequest?
    @Published var toasts: [ToastItem] = []
    @Published var lastLogLine: String = ""
    @Published var installProgress: Double = 0
    @Published var installPhase: String = ""
    @Published var installDone: InstallDoneInfo?
    @Published var loginError: String?
    @Published var loginBusy = false

    // MARK: - On-device mode (embedded Rust engine, no PC needed)
    @Published var localMode = false
    @Published var localOnDevice = false
    @Published var localVpnRunning = false
    @Published var localHasPairing = false
    @Published var localVpnConfig = ""
    @Published var localDeviceUdid = ""
    @Published var localStatus = ""

    let local = LocalEngine()
    private var localLoopTask: Task<Void, Never>?

    private var cursor: Int64 = 0
    private var loopTask: Task<Void, Never>?
    private var announceConnect = true
    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 40
        cfg.timeoutIntervalForResource = 70
        cfg.waitsForConnectivity = false
        return URLSession(configuration: cfg)
    }()

    init() {
        let d = UserDefaults.standard
        serverUrl = d.string(forKey: "bridgeUrl") ?? ""
        token = d.string(forKey: "bridgeToken") ?? ""
        localHasPairing = LocalCore.shared.hasPairingFile
    }

    var isConfigured: Bool { !serverUrl.isEmpty && !token.isEmpty }
    var hasLocalPairing: Bool { LocalCore.shared.hasPairingFile }
    /// Prefer the on-device engine whenever a pairing file is present (default).
    var preferLocal: Bool {
        get { UserDefaults.standard.object(forKey: "preferLocal") as? Bool ?? true }
        set {
            objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: "preferLocal")
        }
    }
    var baseUrl: String {
        var u = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }

    func saveConfig() {
        UserDefaults.standard.set(serverUrl, forKey: "bridgeUrl")
        UserDefaults.standard.set(token, forKey: "bridgeToken")
    }

    /// Reads hoshino-bridge.json that the Windows app writes into this app's Documents folder.
    @discardableResult
    func loadConfigFromDocuments() -> Bool {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let file = docs.appendingPathComponent("hoshino-bridge.json")
        guard let data = try? Data(contentsOf: file),
              let cfg = try? JSONDecoder().decode(BridgeConfigFile.self, from: data),
              !cfg.url.isEmpty, !cfg.token.isEmpty else { return false }
        serverUrl = cfg.url
        token = cfg.token
        saveConfig()
        return true
    }

    func pairingFilePresent() -> Bool {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        if FileManager.default.fileExists(atPath: docs.appendingPathComponent("PairingFile.plist").path) { return true }
        return LocalCore.shared.hasPairingFile
    }

    func connect(announce: Bool = true) {
        saveConfig()
        localHasPairing = LocalCore.shared.hasPairingFile
        if preferLocal && localHasPairing {
            startLocal(announce: announce)
            return
        }
        guard isConfigured else {
            toast(localHasPairing ? "Chưa bật được chế độ trên iPhone." : "Chưa có pairing file. Hãy gửi cấu hình từ máy tính một lần (Cài đặt → Gửi cấu hình về app này), hoặc nhập địa chỉ máy tính và mã kết nối.", kind: "warn")
            return
        }
        localMode = false
        localLoopTask?.cancel()
        localLoopTask = nil
        loopTask?.cancel()
        announceConnect = announce
        connected = false
        connecting = true
        lastError = nil
        cursor = 0
        state = nil
        loopTask = Task { [weak self] in await self?.runLoop() }
    }

    func disconnect() {
        loopTask?.cancel()
        loopTask = nil
        localLoopTask?.cancel()
        localLoopTask = nil
        localMode = false
        connected = false
        state = nil
    }

    // MARK: - On-device engine

    private func wireLocalCallbacks() {
        LocalCore.shared.onEvent = { [weak self] obj in
            Task { @MainActor in self?.handleLocalEvent(obj) }
        }
        local.onChange = { [weak self] in self?.publishLocalState() }
        local.onProgress = { [weak self] v, phase in
            self?.installProgress = v
            self?.installPhase = phase
        }
        local.onInstallDone = { [weak self] ok, name, err, refresh, activate in
            self?.finishInstall(ok: ok, name: name, error: err, refresh: refresh, activate: activate)
        }
        local.onToast = { [weak self] text, kind in self?.toast(text, kind: kind) }
    }

    /// Boots the embedded engine, loads the pairing file and arms the loopback tunnel.
    func startLocal(announce: Bool = true) {
        localMode = true
        loopTask?.cancel()
        loopTask = nil
        localLoopTask?.cancel()
        localLoopTask = nil
        connecting = true
        lastError = nil
        localStatus = "Đang khởi động bộ xử lý trên iPhone…"
        wireLocalCallbacks()
        local.load()
        Task { @MainActor in
            LocalCore.shared.startIfNeeded()
            guard LocalCore.shared.hasPairingFile else {
                self.connecting = false
                self.localOnDevice = false
                self.localHasPairing = false
                self.localStatus = "Chưa có pairing file"
                self.lastError = "Chưa có PairingFile.plist. Hãy gửi cấu hình từ máy tính một lần."
                return
            }
            let res = await LocalCore.shared.prepareOnDevice(startVpn: true)
            self.localOnDevice = (res?["active"] as? Bool) ?? false
            self.localVpnRunning = LocalCore.shared.vpnRunning
            self.localDeviceUdid = (res?["udid"] as? String) ?? LocalCore.shared.deviceUdid
            self.localHasPairing = true
            if let st = try? await LocalCore.shared.call("ondevice_status") {
                self.localVpnConfig = (st["vpnConfig"] as? String) ?? ""
            }
            if let err = res?["vpnError"] as? String, !err.isEmpty {
                self.localStatus = "VPN loopback lỗi: " + err
            } else {
                self.localStatus = self.localOnDevice ? "Đang chạy trên iPhone" : "Chưa bật được chế độ trên iPhone"
            }
            self.local.device = DeviceState(udid: self.localDeviceUdid, name: "iPhone", model: "", productType: "", ios: "", battery: -1, trusted: self.localOnDevice, connection: "OnDevice")
            self.connected = self.localOnDevice
            self.connecting = false
            if !self.localOnDevice { self.lastError = (res?["vpnError"] as? String) ?? "Chưa bật được bộ xử lý trên iPhone." }
            self.publishLocalState()
            if announce && self.localOnDevice {
                self.toast("Đang chạy trên iPhone — không cần máy tính.", kind: "success")
            }
            Task { @MainActor in
                await self.local.refreshDeviceInfo(udid: self.localDeviceUdid)
                self.publishLocalState()
            }
            self.startLocalLoops()
        }
    }

    /// Re-checks the tunnel / device info when the app returns to the foreground.
    func refreshLocal() async {
        await reloadLocal()
    }

    /// Re-reads tunnel, device info, installed apps, account (restoring the saved
    /// Apple session if needed) and sources, then republishes the UI state.
    func reloadLocal() async {
        guard localMode else { return }
        let res = await LocalCore.shared.prepareOnDevice(startVpn: true)
        localOnDevice = (res?["active"] as? Bool) ?? false
        localVpnRunning = LocalCore.shared.vpnRunning
        if localDeviceUdid.isEmpty { localDeviceUdid = LocalCore.shared.deviceUdid }
        connected = localOnDevice
        await local.refreshDeviceInfo(udid: localDeviceUdid)
        publishLocalState()
    }

    /// Adds every app currently installed on the iPhone to the library.
    func syncAllInstalledLocal() async {
        guard localMode else { return }
        let added = await local.syncInstalledToLibrary()
        publishLocalState()
        toast(added > 0 ? "Đã thêm \(added) ứng dụng đang có trên iPhone vào thư viện." : "Không có ứng dụng mới nào trên iPhone.", kind: added > 0 ? "success" : "info")
    }

    private func startLocalLoops() {
        localLoopTask?.cancel()
        localLoopTask = Task { @MainActor [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if Task.isCancelled { break }
                guard let self = self, self.localMode else { break }
                ticks += 1
                if ticks % 4 == 0 {
                    await self.local.refreshDeviceInfo(udid: self.localDeviceUdid)
                    self.publishLocalState()
                }
                if ticks % 2 == 0 {
                    await self.local.autoRefreshTick()
                }
            }
        }
    }

    func publishLocalState() {
        guard localMode else { return }
        if let s = local.buildState() { state = s }
        localOnDevice = LocalCore.shared.onDevice
        localVpnRunning = LocalCore.shared.vpnRunning
        localHasPairing = LocalCore.shared.hasPairingFile
        connected = localOnDevice
    }

    /// Events emitted by the embedded engine (`two_factor`, `max_certs`, `progress`, `log`).
    func handleLocalEvent(_ obj: [String: Any]) {
        guard let event = obj["event"] as? String else { return }
        switch event {
        case "two_factor":
            if let p = obj["params"], JSONSerialization.isValidJSONObject(p),
               let data = try? JSONSerialization.data(withJSONObject: p),
               let tp = try? JSONDecoder().decode(TwoFactorParams.self, from: data) {
                pendingTfa = TfaRequest(params: tp)
                loginBusy = true
            }
        case "max_certs":
            if let arr = obj["certs"],
               let data = try? JSONSerialization.data(withJSONObject: arr),
               let certs = try? JSONDecoder().decode([MaxCert].self, from: data) {
                pendingMaxCerts = MaxCertsRequest(certs: certs)
            }
        case "progress":
            if let op = obj["op"] as? String, op != "install" { return }
            if let v = (obj["value"] as? NSNumber)?.doubleValue {
                local.reportProgress(v, (obj["phase"] as? String) ?? "")
            }
        case "log":
            if let m = obj["message"] as? String, !m.isEmpty { lastLogLine = m }
        default:
            break
        }
    }

    /// Shared toast/result handling for a finished install / refresh / activate.
    func finishInstall(ok: Bool, name: String, error: String?, refresh: Bool, activate: Bool) {
        if ok {
            let msg: String
            if activate { msg = name + " đã bật lại" }
            else if refresh { msg = name + " đã làm mới" }
            else { msg = name + " đã cài xong" }
            installDone = InstallDoneInfo(ok: true, message: msg)
            Haptics.success()
            if activate { toast("Đã bật lại " + name + " trên iPhone.", kind: "success") }
            else if refresh { toast("Đã làm mới " + name + ".", kind: "success") }
            else { toast("Đã cài " + name + " lên iPhone.", kind: "success") }
        } else {
            let msg: String = error ?? "Cài đặt thất bại"
            let canRetry = localMode && !refresh && !activate && local.lastInstallPath != nil
            installDone = InstallDoneInfo(ok: false, message: msg, retryable: canRetry)
            Haptics.error()
            if activate { toast("Bật lại thất bại: " + msg, kind: "error") }
            else if refresh { toast("Làm mới thất bại: " + msg, kind: "error") }
            else { toast("Cài đặt thất bại: " + msg, kind: "error") }
        }
        if localMode { publishLocalState() }
    }

    private func runLoop() async {
        while !Task.isCancelled {
            do {
                if state == nil { try await fetchState() }
                let resp = try await pollEvents(since: cursor, timeout: 20)
                cursor = resp.next
                let firstConnect = !connected
                connected = true
                connecting = false
                lastError = nil
                if firstConnect && announceConnect {
                    toast("Đã kết nối tới máy tính.", kind: "success")
                }
                var needState = false
                for ev in resp.events {
                    if handle(ev) { needState = true }
                }
                if needState { try await fetchState() }
            } catch {
                if Task.isCancelled { break }
                let wasConnected = connected
                connected = false
                connecting = false
                lastError = friendlyError(error)
                if wasConnected { state = nil }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// Returns true when the full state should be refetched.
    private func handle(_ ev: BridgeEvent) -> Bool {
        switch ev.type {
        case "two_factor":
            if let p = ev.params {
                pendingTfa = TfaRequest(params: p)
                loginBusy = true
            }
            return false
        case "max_certs":
            pendingMaxCerts = MaxCertsRequest(certs: ev.certs ?? [])
            return false
        case "login_done":
            loginBusy = false
            if ev.ok == true {
                pendingTfa = nil
                loginError = nil
                toast("Đăng nhập Apple ID thành công.", kind: "success")
            } else {
                pendingTfa = nil
                loginError = ev.error ?? "Đăng nhập thất bại"
                toast("Đăng nhập thất bại: " + (ev.error ?? "lỗi không rõ"), kind: "error")
            }
            return true
        case "install_done":
            finishInstall(ok: ev.ok == true,
                          name: ev.name ?? "Ứng dụng",
                          error: ev.error,
                          refresh: ev.refresh == true,
                          activate: ev.activate == true)
            return true
        case "progress":
            if let v = ev.value {
                installProgress = v
                installPhase = ev.phase ?? ""
            }
            return false
        case "log":
            if let m = ev.message, !m.isEmpty { lastLogLine = m }
            return false
        case "state_changed":
            return true
        default:
            return false
        }
    }

    // MARK: - HTTP

    private func request(_ method: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> Data {
        guard let url = URL(string: baseUrl + path) else { throw BridgeError.badUrl }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.timeoutInterval = timeout
        req.setValue(token, forHTTPHeaderField: "X-Hoshino-Token")
        if let body = body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw BridgeError.server("Không có phản hồi từ máy tính.") }
        if http.statusCode == 401 { throw BridgeError.unauthorized }
        if http.statusCode >= 400 {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let err = obj["error"] as? String {
                throw BridgeError.server(err)
            }
            throw BridgeError.server("HTTP \(http.statusCode)")
        }
        return data
    }

    private func fetchState() async throws {
        let data = try await request("GET", "/api/state", timeout: 12)
        state = try JSONDecoder().decode(FullState.self, from: data)
    }

    private func pollEvents(since: Int64, timeout: Int) async throws -> EventsResponse {
        let data = try await request("GET", "/api/events?since=\(since)&timeout=\(timeout)", timeout: TimeInterval(timeout + 15))
        return try JSONDecoder().decode(EventsResponse.self, from: data)
    }

    @discardableResult
    func post(_ path: String, _ body: [String: Any] = [:], timeout: TimeInterval = 30) async -> Bool {
        if localMode { return await localPost(path, body) }
        do {
            _ = try await request("POST", path, body: body, timeout: timeout)
            return true
        } catch {
            toast(friendlyError(error), kind: "error")
            return false
        }
    }

    private func localPost(_ path: String, _ body: [String: Any]) async -> Bool {
        func s(_ k: String) -> String { (body[k] as? String) ?? "" }
        switch path {
        case "/api/logout":
            await local.logout()
            publishLocalState()
            return true
        case "/api/reset_anisette":
            await local.resetAnisette()
            publishLocalState()
            return true
        case "/api/team":
            do {
                try await local.selectTeam(s("teamId"))
                publishLocalState()
                return true
            } catch {
                toast(friendlyError(error), kind: "error")
                return false
            }
        case "/api/refresh":
            let ok = local.startRefresh(s("bundleId"))
            if !ok { toast("Không tìm thấy ứng dụng hoặc đang bận.", kind: "error") }
            publishLocalState()
            return ok
        case "/api/activate":
            let ok = local.startActivate(s("bundleId"))
            if !ok { toast("Không tìm thấy ứng dụng hoặc đang bận.", kind: "error") }
            publishLocalState()
            return ok
        case "/api/deactivate":
            let (ok, err) = await local.deactivate(s("bundleId"))
            if !ok { toast(err, kind: "error") }
            publishLocalState()
            return ok
        case "/api/refresh_all":
            let ok = local.startRefreshAll()
            if !ok { toast("Đang có tác vụ khác.", kind: "warn") }
            publishLocalState()
            return ok
        case "/api/uninstall":
            let (ok, err) = await local.uninstall(s("bundleId"))
            if !ok { toast(err, kind: "error") }
            publishLocalState()
            return ok
        case "/api/remove":
            local.remove(s("bundleId"))
            publishLocalState()
            return true
        case "/api/sources":
            let (ok, msg) = await local.addSource(s("url"))
            publishLocalState()
            toast(msg, kind: ok ? "success" : "error")
            return ok
        case "/api/sources/remove":
            local.removeSource(s("url"))
            publishLocalState()
            return true
        case "/api/sources/refresh":
            await local.refreshSources()
            publishLocalState()
            return true
        case "/api/sources/install":
            let ok = local.startSourceInstall(s("sourceUrl"), s("bundleId"))
            if !ok { toast("Không tìm thấy ứng dụng trong nguồn hoặc đang bận.", kind: "error") }
            publishLocalState()
            return ok
        case "/api/settings":
            local.applySettings(body)
            publishLocalState()
            return true
        case "/api/quick_install":
            toast("Chế độ trên iPhone tự ký & cài trực tiếp — không cần SideStore/LiveContainer.", kind: "info")
            return false
        case "/api/install":
            let path = s("path")
            guard !path.isEmpty else { return false }
            local.startInstall(path: path)
            publishLocalState()
            return true
        default:
            return false
        }
    }

    // MARK: - Actions

    func login(email: String, password: String, anisetteUrl: String, teamId: String?) async {
        loginError = nil
        loginBusy = true
        if localMode {
            do {
                try await local.login(email: email, password: password, anisetteUrl: anisetteUrl, teamId: teamId)
                pendingTfa = nil
                loginBusy = false
                loginError = nil
                toast("Đăng nhập Apple ID thành công.", kind: "success")
                publishLocalState()
                // Populate the Apps tab right after login: installed apps, sideloaded
                // apps not yet in the library, PC library/IPAs and source placeholders.
                let udid = localDeviceUdid.isEmpty ? LocalCore.shared.deviceUdid : localDeviceUdid
                await local.refreshDeviceInfo(udid: udid)
                publishLocalState()
            } catch {
                pendingTfa = nil
                loginBusy = false
                let msg = friendlyError(error)
                loginError = msg
                toast("Đăng nhập thất bại: " + msg, kind: "error")
                publishLocalState()
            }
            return
        }
        var body: [String: Any] = ["email": email, "password": password, "anisetteUrl": anisetteUrl]
        if let t = teamId, !t.isEmpty { body["teamId"] = t }
        do {
            _ = try await request("POST", "/api/login", body: body, timeout: 20)
        } catch {
            loginBusy = false
            loginError = friendlyError(error)
            toast(friendlyError(error), kind: "error")
        }
    }

    func submit2fa(action: String, code: String? = nil, numberId: UInt32? = nil) async {
        if localMode {
            var params: [String: Any] = ["action": action]
            if let c = code { params["code"] = c }
            if let n = numberId { params["numberId"] = Int(n) }
            do {
                _ = try await LocalCore.shared.call("two_factor_response", params)
            } catch {
                toast(friendlyError(error), kind: "error")
            }
            if action == "abort" {
                pendingTfa = nil
                loginBusy = false
            }
            return
        }
        var body: [String: Any] = ["action": action]
        if let c = code { body["code"] = c }
        if let n = numberId { body["numberId"] = Int(n) }
        _ = await post("/api/2fa", body, timeout: 15)
        if action == "abort" {
            pendingTfa = nil
            loginBusy = false
        }
    }

    func respondMaxCerts(_ serials: [String]?) async {
        pendingMaxCerts = nil
        if localMode {
            let params: [String: Any] = serials != nil ? ["serials": serials!] : ["serials": NSNull()]
            do {
                _ = try await LocalCore.shared.call("max_certs_response", params)
            } catch {
                toast(friendlyError(error), kind: "error")
            }
            return
        }
        if let s = serials {
            _ = await post("/api/max_certs", ["serials": s], timeout: 15)
        } else {
            _ = await post("/api/max_certs", ["serials": NSNull()], timeout: 15)
        }
    }

    func selectTeam(_ teamId: String) async {
        if await post("/api/team", ["teamId": teamId]) {
            toast("Đã chuyển team.", kind: "success")
        }
    }

    func refresh(_ bundleId: String) async {
        _ = await post("/api/refresh", ["bundleId": bundleId], timeout: 15)
    }

    /// Re-signs & reinstalls a deactivated app from its IPA backup on the PC.
    func activate(_ bundleId: String) async {
        _ = await post("/api/activate", ["bundleId": bundleId], timeout: 15)
    }

    /// SideStore-style deactivate: uninstalls from iPhone but keeps the IPA backup on the PC.
    func deactivate(_ bundleId: String) async {
        if await post("/api/deactivate", ["bundleId": bundleId], timeout: 90) {
            Haptics.success()
            toast("Đã tắt ứng dụng. Bản sao lưu IPA được giữ lại để bật lại sau.", kind: "success")
        }
    }

    /// Exports the PC's signing certificate (.p12 + password) into LiveContainer's Documents.
    func sendCertToLiveContainer() async {
        if localMode {
            toast("Chế độ trên iPhone tự ký & cài trực tiếp — không cần LiveContainer.", kind: "info")
            return
        }
        do {
            let data = try await request("POST", "/api/send_cert_livecontainer", body: [:], timeout: 120)
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let pw = (obj?["password"] as? String) ?? ""
            let team = (obj?["teamId"] as? String) ?? ""
            UIPasteboard.general.string = pw
            Haptics.success()
            toast("Đã gửi chứng chỉ (team " + team + ") vào LiveContainer. Mở LiveContainer → Cài đặt → Import Certificate → chọn hoshino-cert.p12, mật khẩu đã copy: " + pw, kind: "success")
        } catch {
            toast(friendlyError(error), kind: "error")
        }
    }

    func refreshAll() async {
        _ = await post("/api/refresh_all", [:], timeout: 15)
    }

    func uninstall(_ bundleId: String) async {
        if await post("/api/uninstall", ["bundleId": bundleId], timeout: 70) {
            toast("Đã gỡ khỏi iPhone.", kind: "success")
        }
    }

    func remove(_ bundleId: String) async {
        if await post("/api/remove", ["bundleId": bundleId], timeout: 15) {
            toast("Đã xoá khỏi thư viện.", kind: "info")
        }
    }

    func sourceAdd(_ url: String) async -> Bool {
        if localMode { return await localPost("/api/sources", ["url": url]) }
        do {
            _ = try await request("POST", "/api/sources", body: ["url": url], timeout: 40)
            return true
        } catch {
            toast(friendlyError(error), kind: "error")
            return false
        }
    }

    func sourceRemove(_ url: String) async {
        _ = await post("/api/sources/remove", ["url": url], timeout: 30)
    }

    func sourceRefresh() async {
        _ = await post("/api/sources/refresh", [:], timeout: 60)
    }

    func sourceInstall(_ app: SourceAppState) async {
        _ = await post("/api/sources/install", ["sourceUrl": app.sourceUrl, "bundleId": app.bundleId], timeout: 15)
    }

    func quickInstall(_ variant: String) async {
        _ = await post("/api/quick_install", ["variant": variant], timeout: 15)
    }

    func installPcPath(_ path: String) async {
        if localMode {
            local.startInstall(path: path)
            publishLocalState()
            return
        }
        _ = await post("/api/install", ["path": path], timeout: 15)
    }

    /// On-device: signs & installs an .ipa the user picked from Files.
    func installLocalFile(_ url: URL) async {
        if !localMode {
            toast("Chọn file IPA trong tab Cài IPA (chế độ trên iPhone).", kind: "info")
            return
        }
        installDone = nil
        await local.importAndInstall(from: url)
    }

    /// On-device: retry installing the last picked .ipa without picking it again.
    func retryLocalInstall() {
        guard localMode, !local.installing else { return }
        installDone = nil
        installProgress = 0
        installPhase = "prepare"
        local.retryLastInstall()
        publishLocalState()
    }

    var canRetryLocalInstall: Bool {
        localMode && local.lastInstallPath != nil && state?.installing != true && (installDone?.retryable ?? false)
    }

    func applySettings(_ body: [String: Any]) async {
        _ = await post("/api/settings", body)
    }

    func checkAnisette(_ url: String) async -> (ok: Bool, message: String) {
        if localMode { return await local.checkAnisette(url) }
        do {
            let data = try await request("POST", "/api/check_anisette", body: ["url": url], timeout: 30)
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let ok = (obj["ok"] as? Bool) ?? false
                let status = obj["status"] as? Int ?? 0
                let latency = obj["latencyMs"] as? Int ?? 0
                let err = obj["error"] as? String
                if ok { return (true, "HTTP \(status) · \(latency) ms") }
                return (false, err ?? "HTTP \(status)")
            }
            return (false, "Phản hồi không hợp lệ")
        } catch {
            return (false, friendlyError(error))
        }
    }

    func placePairing() async -> Bool {
        if localMode {
            toast("Chế độ trên iPhone không cần đặt pairing file cho ứng dụng khác.", kind: "info")
            return false
        }
        do {
            _ = try await request("POST", "/api/pairing/place", body: [:], timeout: 150)
            return true
        } catch {
            toast(friendlyError(error), kind: "error")
            return false
        }
    }

    /// First-run only: asks the Windows app (over Wi-Fi) to push pairing file + engine
    /// storage into this app's Documents so the on-device engine never needs the PC again.
    func provisionMobile() async -> Bool {
        guard isConfigured else {
            toast("Chưa kết nối máy tính. Nhập địa chỉ + mã kết nối ở thẻ Kết nối máy tính rồi thử lại.", kind: "warn")
            return false
        }
        do {
            _ = try await request("POST", "/api/provision_mobile", body: [:], timeout: 120)
            return true
        } catch {
            toast(friendlyError(error), kind: "error")
            return false
        }
    }

    func resetAnisette() async {
        if await post("/api/reset_anisette", [:], timeout: 20) {
            toast("Đã đặt lại trạng thái Anisette. Hãy đăng nhập lại.", kind: "success")
        }
    }

    // MARK: - Toasts / errors

    func toast(_ text: String, kind: String = "info") {
        let item = ToastItem(text: text, kind: kind)
        toasts.append(item)
        if toasts.count > 3 { toasts.removeFirst(toasts.count - 3) }
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            self?.toasts.removeAll { $0.id == item.id }
        }
    }

    private func friendlyError(_ error: Error) -> String {
        if let e = error as? BridgeError { return e.message }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            switch ns.code {
            case NSURLErrorCannotConnectToHost, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost, NSURLErrorCannotFindHost:
                return "Không kết nối được máy tính. Kiểm tra Wi-Fi, địa chỉ IP và Windows Firewall."
            case NSURLErrorNotConnectedToInternet:
                return "iPhone chưa có mạng Wi-Fi."
            default:
                break
            }
        }
        return ns.localizedDescription
    }
}
