import Foundation

/// Errors returned by the embedded engine (`{"ok":false,"error":...,"kind":...}`).
enum LocalCoreError: Error, LocalizedError {
    case engine(String, kind: String)
    case notStarted

    var errorDescription: String? {
        switch self {
        case .engine(let message, _): return message
        case .notStarted: return "Bộ xử lý trên iPhone chưa khởi động."
        }
    }

    var kind: String {
        switch self {
        case .engine(_, let kind): return kind
        case .notStarted: return "misc"
        }
    }
}

/// C sink installed into the Rust engine. Must be a plain C function pointer, so
/// it forwards to the shared instance.
private let localCoreSink: @convention(c) (UnsafePointer<CChar>?) -> Void = { ptr in
    guard let ptr = ptr else { return }
    LocalCore.shared.handleLine(String(cString: ptr))
}

/// Embedded Hoshino engine running inside the app (no PC needed).
///
/// The Rust core is the same code as `hoshino-engine.exe` on Windows: Apple ID
/// login + 2FA, anisette, App IDs, certificates, profiles, signing, install and
/// refresh. On iPhone it reaches the device through a loopback WireGuard tunnel
/// (`ondevice_init` → 10.7.0.1) instead of usbmuxd.
final class LocalCore: ObservableObject {
    static let shared = LocalCore()

    /// True once the engine emitted its `ready` event.
    @Published private(set) var ready = false
    /// Version string reported by the Rust core.
    @Published private(set) var version = ""
    /// Last log line emitted by the engine (useful for diagnostics).
    @Published private(set) var lastLog = ""
    /// True when `ondevice_init` succeeded (pairing file loaded, tunnel armed).
    @Published private(set) var onDevice = false
    /// UDID of the device described by the saved pairing file.
    @Published private(set) var deviceUdid = ""
    /// True when the in-app WireGuard responder is listening on 127.0.0.1:51820.
    @Published private(set) var vpnRunning = false

    /// Event callback (JSON objects without an `id`, e.g. log/progress/two_factor).
    var onEvent: (([String: Any]) -> Void)?

    private var nextId: Int64 = 1
    private var started = false
    private var pending: [Int64: CheckedContinuation<[String: Any], Error>] = [:]
    private let lock = NSLock()

    private init() {}

    /// Directory holding the engine state (anisette state, certificate, temp files).
    var dataDir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("hoshino-core", isDirectory: true)
    }

    /// Path of the pairing file that the PC pushes into Documents on first setup.
    var pairingFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let candidates = ["PairingFile.plist", "ALTPairingFile.mobiledevicepairing", "pairingFile.plist"]
        for name in candidates {
            let url = docs.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return docs.appendingPathComponent("PairingFile.plist")
    }

    var hasPairingFile: Bool {
        FileManager.default.fileExists(atPath: pairingFileURL.path)
    }

    /// Starts the Rust engine once (idempotent).
    func startIfNeeded() {
        lock.lock()
        if started {
            lock.unlock()
            return
        }
        started = true
        lock.unlock()

        try? FileManager.default.createDirectory(at: dataDir, withIntermediateDirectories: true)
        let rc = dataDir.path.withCString { ptr in
            hoshino_core_init(ptr, localCoreSink)
        }
        if rc != 0 {
            DispatchQueue.main.async { self.lastLog = "Không khởi động được bộ xử lý (mã \(rc))." }
        }
        if let cstr = hoshino_core_version() {
            let v = String(cString: cstr)
            DispatchQueue.main.async { self.version = v }
        }
    }

    /// Loads the saved pairing file and starts the loopback VPN responder.
    /// Safe to call repeatedly; returns the engine's result dictionary.
    @discardableResult
    func prepareOnDevice(startVpn: Bool = true) async -> [String: Any]? {
        startIfNeeded()
        guard hasPairingFile else { return nil }
        let path = pairingFileURL.path
        let res = try? await call("ondevice_init", ["pairingPath": path, "startVpn": startVpn])
        if let res = res {
            DispatchQueue.main.async {
                self.onDevice = (res["active"] as? Bool) ?? true
                self.deviceUdid = (res["udid"] as? String) ?? ""
                self.vpnRunning = (res["vpnRunning"] as? Bool) ?? false
            }
        }
        return res
    }

    /// Calls one engine method and waits for the matching response.
    func call(_ method: String, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        startIfNeeded()
        let id: Int64 = lock.withLock {
            let v = nextId
            nextId += 1
            return v
        }
        let request: [String: Any] = ["id": id, "method": method, "params": params]
        let data = try JSONSerialization.data(withJSONObject: request)
        guard let json = String(data: data, encoding: .utf8) else { throw LocalCoreError.notStarted }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<[String: Any], Error>) in
            lock.withLock { pending[id] = cont }
            let rc = json.withCString { hoshino_core_call($0) }
            if rc != 0 {
                let removed: CheckedContinuation<[String: Any], Error>? = lock.withLock { pending.removeValue(forKey: id) }
                removed?.resume(throwing: LocalCoreError.engine("Không gửi được yêu cầu tới bộ xử lý (mã \(rc)).", kind: "misc"))
            }
        }
    }

    /// Handles one JSON line emitted by the engine (any thread).
    fileprivate func handleLine(_ line: String) {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }

        if let idNum = obj["id"] as? NSNumber {
            let id = idNum.int64Value
            let cont: CheckedContinuation<[String: Any], Error>? = lock.withLock { pending.removeValue(forKey: id) }
            guard let cont = cont else { return }
            if (obj["ok"] as? Bool) == true {
                cont.resume(returning: (obj["result"] as? [String: Any]) ?? [:])
            } else {
                let message = (obj["error"] as? String) ?? "Lỗi không rõ"
                let kind = (obj["kind"] as? String) ?? "misc"
                cont.resume(throwing: LocalCoreError.engine(message, kind: kind))
            }
            return
        }

        if let event = obj["event"] as? String {
            if event == "ready" {
                let ver = (obj["version"] as? String) ?? ""
                DispatchQueue.main.async {
                    self.ready = true
                    if !ver.isEmpty { self.version = ver }
                }
            } else if event == "log", let message = obj["message"] as? String {
                DispatchQueue.main.async { self.lastLog = message }
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.onEvent?(obj)
        }
    }
}
