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
        serverUrl = d.string(forKey: "hoshinoBridgeUrl") ?? ""
        token = d.string(forKey: "hoshinoBridgeToken") ?? ""
    }

    var isConfigured: Bool { !serverUrl.isEmpty && !token.isEmpty }
    var baseUrl: String {
        var u = serverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        while u.hasSuffix("/") { u.removeLast() }
        return u
    }

    func saveConfig() {
        UserDefaults.standard.set(serverUrl, forKey: "hoshinoBridgeUrl")
        UserDefaults.standard.set(token, forKey: "hoshinoBridgeToken")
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
        return FileManager.default.fileExists(atPath: docs.appendingPathComponent("PairingFile.plist").path)
    }

    func connect(announce: Bool = true) {
        saveConfig()
        guard isConfigured else {
            toast("Nhập địa chỉ máy tính và mã kết nối trước.", kind: "warn")
            return
        }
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
        connected = false
        state = nil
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
            let isActivate: Bool = ev.activate == true
            let isRefresh: Bool = ev.refresh == true
            let name: String = ev.name ?? "Ứng dụng"
            if ev.ok == true {
                let msg: String
                if isActivate { msg = name + " đã bật lại" }
                else if isRefresh { msg = name + " đã làm mới" }
                else { msg = name + " đã cài xong" }
                installDone = InstallDoneInfo(ok: true, message: msg)
                if isActivate {
                    Haptics.success()
                    toast("Đã bật lại " + name + " trên iPhone.", kind: "success")
                } else if isRefresh {
                    Haptics.success()
                    toast("Đã làm mới " + name + ".", kind: "success")
                } else {
                    Haptics.success()
                    toast("Đã cài " + name + " lên iPhone.", kind: "success")
                }
            } else {
                let msg: String = ev.error ?? "Cài đặt thất bại"
                installDone = InstallDoneInfo(ok: false, message: msg)
                Haptics.error()
                if isActivate { toast("Bật lại thất bại: " + msg, kind: "error") }
                else if isRefresh { toast("Làm mới thất bại: " + msg, kind: "error") }
                else { toast("Cài đặt thất bại: " + msg, kind: "error") }
            }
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

    func request(_ method: String, _ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 30) async throws -> Data {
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
        do {
            _ = try await request("POST", path, body: body, timeout: timeout)
            return true
        } catch {
            toast(friendlyError(error), kind: "error")
            return false
        }
    }

    // MARK: - Actions

    func login(email: String, password: String, anisetteUrl: String, teamId: String?) async {
        loginError = nil
        loginBusy = true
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
        _ = await post("/api/install", ["path": path], timeout: 15)
    }

    func applySettings(_ body: [String: Any]) async {
        _ = await post("/api/settings", body)
    }

    func checkAnisette(_ url: String) async -> (ok: Bool, message: String) {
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
        do {
            _ = try await request("POST", "/api/pairing/place", body: [:], timeout: 150)
            return true
        } catch {
            toast(friendlyError(error), kind: "error")
            return false
        }
    }

    func provisionMobile() async -> Bool {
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

    func friendlyError(_ error: Error) -> String {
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

extension BridgeClient {
    /// Asks the PC to export its signing certificate (.p12 + password) into this
    /// app's Documents folder (LiveContainer → hoshino-cert.p12).
    func fetchCertFromPC() async throws -> [String: Any] {
        let data = try await request("POST", "/api/send_cert_livecontainer", body: [:], timeout: 120)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
