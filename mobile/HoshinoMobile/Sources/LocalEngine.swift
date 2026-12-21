import Foundation
import UIKit

/// On-device "bridge": the same features the Windows app offers (library,
/// backup/deactivate, sources, auto refresh, settings) implemented right here
/// on top of the embedded Rust engine (`LocalCore`). Nothing here talks to the
/// PC except the optional first-run provisioning in `BridgeClient`.
@MainActor
final class LocalEngine {
    struct LApp: Codable {
        var bundleId: String
        var originalBundleId: String?
        var name: String?
        var version: String?
        var ipaPath: String?
        var color: String?
        var iconBase64: String?
        var profileName: String?
        var installedAt: String?
        var expiresAt: String?
        var isInstalledOnDevice: Bool?
        var deactivated: Bool?
        var isBusy: Bool?
        var progress: Double?
        var busyText: String?
    }

    struct LSourceApp: Codable {
        var sourceUrl: String
        var sourceName: String?
        var name: String
        var bundleId: String
        var developer: String?
        var version: String?
        var size: Int64?
        var minOs: String?
        var iconUrl: String?
        var color: String?
        var description: String?
        var downloadUrl: String?
    }

    struct LSource: Codable {
        var url: String
        var name: String?
        var error: String?
        var apps: [LSourceApp]
    }

    struct LSettings: Codable {
        var autoRefresh: Bool = true
        var anisetteServer: String = "ani3.stikstore.app"
        var useCustomAnisette: Bool = false
        var customAnisette: String = ""
    }

    struct Persisted: Codable {
        var apps: [LApp] = []
        var sources: [LSource] = []
        var settings: LSettings = LSettings()
        /// True once the PC settings / source URLs were applied, so changes made
        /// on the iPhone are not overwritten by a stale pc-settings.json.
        var pcSettingsApplied: Bool? = nil
    }

    static let anisettePresets: [(label: String, url: String)] = [
        ("StikStore (ani3.stikstore.app)", "ani3.stikstore.app"),
        ("SideStore (new.ani.sidestore.io)", "new.ani.sidestore.io"),
        ("iloader (ani.iloader.app)", "ani.iloader.app"),
        ("Jkcoxson (mac-ani.jkcoxson.com)", "mac-ani.jkcoxson.com"),
    ]

    private static let colors = ["#6C5CE7", "#00B8D9", "#FF6B6B", "#F5A623", "#2FD6A8", "#4D7CFE", "#B05CFF", "#FF7AB6"]

    var apps: [LApp] = []
    var sources: [LSource] = []
    var settings = LSettings()
    var account: AccountState?
    var device: DeviceState?
    var installedOnDevice: Set<String> = []
    var installing = false
    var refreshingAll = false
    var loggingIn = false
    /// Last .ipa the user picked, so a failed install can be retried in one tap.
    private(set) var lastInstallPath: String?

    var onChange: (@MainActor () -> Void)?
    var onProgress: (@MainActor (Double, String) -> Void)?
    var onInstallDone: (@MainActor (Bool, String, String?, Bool, Bool) -> Void)?
    var onToast: (@MainActor (String, String) -> Void)?

    private var loaded = false
    private var pcSettingsApplied = false
    private var currentBundleId: String?
    private var lastEmitPhase = ""
    private var lastEmitValue = -1.0

    // MARK: - Paths

    var rootDir: URL { LocalCore.shared.dataDir }
    var ipaDir: URL { rootDir.appendingPathComponent("ipa", isDirectory: true) }
    var backupDir: URL { rootDir.appendingPathComponent("backups", isDirectory: true) }
    private var stateFile: URL { rootDir.appendingPathComponent("local-state.json") }

    private func ensureDirs() {
        let fm = FileManager.default
        try? fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: ipaDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: backupDir, withIntermediateDirectories: true)
    }

    private func fileSize(_ url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
    }

    func safeName(_ s: String) -> String {
        let mapped = s.map { ch -> Character in
            (ch.isLetter || ch.isNumber || ch == "." || ch == "-" || ch == "_") ? ch : "_"
        }
        let out = String(mapped.prefix(80))
        return out.isEmpty ? "app" : out
    }

    func pickColor(_ bundleId: String) -> String {
        var h: UInt64 = 5381
        for b in bundleId.utf8 { h = (h &* 33) &+ UInt64(b) }
        return LocalEngine.colors[Int(h % UInt64(LocalEngine.colors.count))]
    }

    private func isoNow() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: Date())
    }

    private func firstLine(_ s: String) -> String {
        let line = s.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).first.map(String.init) ?? s
        return String(line.prefix(220))
    }

    /// Turns raw Rust/idevice errors into something readable for the install card.
    private func friendlyInstallError(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("unexpectedeof") || lower.contains("close_notify") || lower.contains("broken pipe")
            || lower.contains("connection reset") || lower.contains("socket") {
            return "Kết nối tới iPhone qua tunnel bị ngắt giữa chừng. Kiểm tra VPN loopback còn bật không rồi bấm Thử lại. (\(raw))"
        }
        if lower.contains("timed out") || lower.contains("timeout") || lower.contains("hết thời gian") {
            return "Kết nối tới iPhone quá chậm hoặc VPN loopback đang tắt. (\(raw))"
        }
        return raw
    }

    // MARK: - Persistence

    func load() {
        guard !loaded else { return }
        loaded = true
        ensureDirs()
        if let data = try? Data(contentsOf: stateFile),
           let p = try? JSONDecoder().decode(Persisted.self, from: data) {
            apps = p.apps
            sources = p.sources
            settings = p.settings
            pcSettingsApplied = p.pcSettingsApplied == true
        }
        // Seed / merge the library the PC pushed (first run or re-provision), so
        // the Apps tab is populated right away and refresh works offline.
        importFromPC()
    }

    /// Merges `pc-library.json`, `pc-settings.json` and `imported/*.ipa` pushed
    /// by the PC into the on-device library. Idempotent: only new apps, newly
    /// attached IPA files and (once) PC settings/sources are applied.
    func importFromPC() {
        let fm = FileManager.default
        let libUrl = rootDir.appendingPathComponent("pc-library.json")
        guard let data = try? Data(contentsOf: libUrl),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = root["apps"] as? [[String: Any]] else { return }
        let importedDir = rootDir.appendingPathComponent("imported", isDirectory: true)
        var changed = false
        var addedApps = 0
        for a in arr {
            let bundleId = (a["bundleId"] as? String) ?? ""
            if bundleId.isEmpty { continue }
            let imported = importedDir.appendingPathComponent(safeName(bundleId) + ".ipa")
            let hasIpa = fm.fileExists(atPath: imported.path) && fileSize(imported) > 0
            if let i = apps.firstIndex(where: { $0.bundleId == bundleId }) {
                // Already in the library: attach the IPA from the PC if we have none yet.
                if hasIpa {
                    let cur = apps[i].ipaPath ?? ""
                    if cur.isEmpty || !fm.fileExists(atPath: cur) {
                        apps[i].ipaPath = imported.path
                        changed = true
                    }
                }
                if let n = a["name"] as? String, !n.isEmpty, (apps[i].name ?? "").isEmpty {
                    apps[i].name = n
                    changed = true
                }
                if let icon = a["iconBase64"] as? String, !icon.isEmpty, (apps[i].iconBase64 ?? "").isEmpty {
                    apps[i].iconBase64 = icon
                    changed = true
                }
                if let exp = a["expiresAt"] as? String, !exp.isEmpty, (apps[i].expiresAt ?? "").isEmpty {
                    apps[i].expiresAt = exp
                    changed = true
                }
                continue
            }
            apps.append(LApp(
                bundleId: bundleId,
                originalBundleId: a["originalBundleId"] as? String,
                name: a["name"] as? String,
                version: a["version"] as? String,
                ipaPath: hasIpa ? imported.path : nil,
                color: (a["color"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? pickColor(bundleId),
                iconBase64: a["iconBase64"] as? String,
                profileName: a["profileName"] as? String,
                installedAt: a["installedAt"] as? String,
                expiresAt: a["expiresAt"] as? String,
                isInstalledOnDevice: installedOnDevice.contains(bundleId),
                deactivated: a["deactivated"] as? Bool ?? false,
                isBusy: false,
                progress: 0,
                busyText: ""
            ))
            addedApps += 1
            changed = true
        }
        // PC settings + source URLs are applied once; later edits on the iPhone win.
        if !pcSettingsApplied,
           let sdata = try? Data(contentsOf: rootDir.appendingPathComponent("pc-settings.json")),
           let s = try? JSONSerialization.jsonObject(with: sdata) as? [String: Any] {
            if let server = s["anisetteServer"] as? String, !server.isEmpty { settings.anisetteServer = server }
            if let custom = s["customAnisette"] as? String { settings.customAnisette = custom }
            if let useCustom = s["useCustomAnisette"] as? Bool { settings.useCustomAnisette = useCustom }
            if let auto = s["autoRefresh"] as? Bool { settings.autoRefresh = auto }
            if let urls = s["sourceUrls"] as? [String], !urls.isEmpty {
                let existing = Set(sources.map { $0.url })
                for u in urls where !existing.contains(u) {
                    sources.append(LSource(url: u, name: nil, error: nil, apps: []))
                }
            }
            pcSettingsApplied = true
            changed = true
        }
        if changed {
            save()
            if addedApps > 0 {
                onToast?("Đã nhập thư viện từ máy tính: \(addedApps) ứng dụng.", "info")
            }
        }
    }

    /// Sideloaded apps carry the 10-char team id as the last bundle-id component.
    private func looksSideloaded(_ bundleId: String) -> Bool {
        guard let last = bundleId.split(separator: ".").last else { return false }
        return last.count == 10 && last.allSatisfy { ($0.isUppercase && $0.isLetter) || $0.isNumber }
    }

    func save() {
        ensureDirs()
        let p = Persisted(apps: apps, sources: sources, settings: settings, pcSettingsApplied: pcSettingsApplied)
        if let data = try? JSONEncoder().encode(p) {
            try? data.write(to: stateFile, options: .atomic)
        }
    }

    // MARK: - State snapshot

    func buildState() -> FullState? {
        let dev: DeviceState? = device ?? (LocalCore.shared.deviceUdid.isEmpty ? nil : DeviceState(
            udid: LocalCore.shared.deviceUdid,
            name: "iPhone",
            model: "",
            productType: "",
            ios: "",
            battery: -1,
            trusted: LocalCore.shared.onDevice,
            connection: "OnDevice"
        ))
        let acc: AccountState = account ?? AccountState(loggedIn: false)
        let appStates: [AppState] = apps.map { a in
            let hasBackup: Bool = {
                guard let b = backupPath(for: a) else { return false }
                return FileManager.default.fileExists(atPath: b.path) && fileSize(b) > 0
            }()
            return AppState(
                bundleId: a.bundleId,
                name: a.name ?? a.bundleId,
                version: a.version ?? "",
                ipaPath: a.ipaPath ?? "",
                color: a.color ?? pickColor(a.bundleId),
                iconBase64: a.iconBase64 ?? "",
                expiresAt: a.expiresAt ?? "",
                isInstalledOnDevice: a.isInstalledOnDevice ?? false,
                deactivated: a.deactivated ?? false,
                hasBackup: hasBackup,
                isBusy: a.isBusy ?? false,
                progress: a.progress ?? 0,
                busyText: a.busyText ?? "",
                profileName: a.profileName ?? ""
            )
        }
        let sourceStates: [SourceState] = sources.map { s in
            SourceState(url: s.url, name: s.name ?? s.url, appCount: s.apps.count, error: s.error)
        }
        let sourceApps: [SourceAppState] = sources.flatMap { s in
            s.apps.map { a in
                SourceAppState(
                    sourceUrl: a.sourceUrl,
                    sourceName: a.sourceName,
                    name: a.name,
                    bundleId: a.bundleId,
                    developer: a.developer,
                    version: a.version,
                    size: a.size,
                    minOs: a.minOs,
                    iconUrl: a.iconUrl,
                    color: a.color,
                    description: a.description
                )
            }
        }
        let opts: [AnisetteOption] = LocalEngine.anisettePresets.map { AnisetteOption(label: $0.label, url: $0.url) }
        let st = SettingsState(
            autoRefresh: settings.autoRefresh,
            anisetteServer: settings.anisetteServer,
            useCustomAnisette: settings.useCustomAnisette,
            customAnisette: settings.customAnisette,
            bridgeUrl: "",
            bridgePort: 0,
            bridgeToken: "",
            autoPlacePairing: false,
            defaultAnisette: opts
        )
        return FullState(
            device: dev,
            account: acc,
            apps: appStates,
            sources: sourceStates,
            sourceApps: sourceApps,
            pairingApps: [],
            settings: st,
            installing: installing,
            loggingIn: loggingIn,
            refreshingAll: refreshingAll,
            installedOnDevice: Array(installedOnDevice),
            mobileInstalled: true,
            liveContainerInstalled: false,
            sideStoreInstalled: false
        )
    }

    // MARK: - Device / account

    func refreshDeviceInfo(udid: String) async {
        // Pick up a library / IPA / settings pushed from the PC since last time.
        importFromPC()
        if let res = try? await LocalCore.shared.call("list_devices"),
           let arr = res["devices"] as? [[String: Any]], let d = arr.first {
            let name = (d["name"] as? String) ?? "iPhone"
            let ptype = (d["productType"] as? String) ?? ""
            let pver = (d["productVersion"] as? String) ?? ""
            let batt = (d["battery"] as? NSNumber)?.intValue ?? -1
            let trusted = (d["trusted"] as? Bool) ?? false
            device = DeviceState(udid: (d["udid"] as? String) ?? udid, name: name, model: ptype, productType: ptype, ios: pver, battery: batt, trusted: trusted, connection: "OnDevice")
        } else if device == nil {
            device = DeviceState(udid: udid, name: "iPhone", model: "", productType: "", ios: "", battery: -1, trusted: true, connection: "OnDevice")
        }
        await refreshAccount()
        await refreshInstalledList(udid: udid)
        // First load after provisioning: fetch sources that only have a URL so far.
        if sources.contains(where: { $0.apps.isEmpty && $0.error == nil && $0.name == nil }) {
            await refreshSources()
        }
    }

    func refreshAccount() async {
        guard let res = try? await LocalCore.shared.call("account_info") else { return }
        if (res["loggedIn"] as? Bool) == true {
            if let data = try? JSONSerialization.data(withJSONObject: res),
               let acc = try? JSONDecoder().decode(AccountState.self, from: data) {
                account = acc
            }
        } else {
            account = nil
        }
    }

    func refreshInstalledList(udid: String) async {
        guard !udid.isEmpty else { return }
        guard let res = try? await LocalCore.shared.call("list_installed_apps", ["udid": udid]),
              let arr = res["apps"] as? [[String: Any]] else { return }
        let ids = Set(arr.compactMap { $0["bundleId"] as? String })
        installedOnDevice = ids
        for i in apps.indices where apps[i].deactivated != true {
            apps[i].isInstalledOnDevice = ids.contains(apps[i].bundleId)
        }
        // Sideloaded apps that are on the iPhone but not in the library yet are added
        // automatically, so the Apps tab is never mysteriously empty.
        var added = 0
        for d in arr {
            guard let bid = d["bundleId"] as? String, looksSideloaded(bid) else { continue }
            if apps.contains(where: { $0.bundleId == bid }) { continue }
            apps.append(LApp(
                bundleId: bid,
                originalBundleId: nil,
                name: (d["name"] as? String) ?? bid,
                version: (d["version"] as? String) ?? "",
                ipaPath: nil,
                color: pickColor(bid),
                iconBase64: nil,
                profileName: nil,
                installedAt: nil,
                expiresAt: nil,
                isInstalledOnDevice: true,
                deactivated: false,
                isBusy: false,
                progress: 0,
                busyText: ""
            ))
            added += 1
        }
        if added > 0 {
            save()
            onChange?()
        }
    }

    /// Adds apps installed on the iPhone (not yet in the library) to the library.
    @discardableResult
    func syncInstalledToLibrary() async -> Int {
        let udid = LocalCore.shared.deviceUdid
        guard !udid.isEmpty,
              let res = try? await LocalCore.shared.call("list_installed_apps", ["udid": udid]),
              let arr = res["apps"] as? [[String: Any]] else { return 0 }
        var added = 0
        for d in arr {
            guard let bid = d["bundleId"] as? String, !bid.isEmpty else { continue }
            if let i = apps.firstIndex(where: { $0.bundleId == bid }) {
                if apps[i].isInstalledOnDevice != true { apps[i].isInstalledOnDevice = true }
                continue
            }
            apps.append(LApp(
                bundleId: bid,
                originalBundleId: nil,
                name: (d["name"] as? String) ?? bid,
                version: (d["version"] as? String) ?? "",
                ipaPath: nil,
                color: pickColor(bid),
                iconBase64: nil,
                profileName: nil,
                installedAt: nil,
                expiresAt: nil,
                isInstalledOnDevice: true,
                deactivated: false,
                isBusy: false,
                progress: 0,
                busyText: ""
            ))
            added += 1
        }
        installedOnDevice = Set(arr.compactMap { $0["bundleId"] as? String })
        if added > 0 {
            save()
            onChange?()
        }
        return added
    }

    func login(email: String, password: String, anisetteUrl: String, teamId: String?) async throws {
        loggingIn = true
        defer { loggingIn = false }
        var params: [String: Any] = ["email": email, "password": password, "anisetteUrl": anisetteUrl]
        if let t = teamId, !t.isEmpty { params["teamId"] = t }
        let res = try await LocalCore.shared.call("login", params)
        if let data = try? JSONSerialization.data(withJSONObject: res),
           let acc = try? JSONDecoder().decode(AccountState.self, from: data) {
            account = acc
        }
    }

    func selectTeam(_ teamId: String) async throws {
        let res = try await LocalCore.shared.call("select_team", ["teamId": teamId])
        if var acc = account {
            acc.teamId = (res["teamId"] as? String) ?? teamId
            if let n = res["teamName"] as? String { acc.teamName = n }
            account = acc
        }
    }

    func logout() async {
        _ = try? await LocalCore.shared.call("logout")
        account = nil
    }

    func resetAnisette() async {
        _ = try? await LocalCore.shared.call("reset_anisette")
        await logout()
    }

    func checkAnisette(_ url: String) async -> (Bool, String) {
        do {
            let res = try await LocalCore.shared.call("check_anisette", ["url": url])
            let ok = (res["ok"] as? Bool) ?? false
            let status = (res["status"] as? NSNumber)?.intValue ?? 0
            let latency = (res["latencyMs"] as? NSNumber)?.intValue ?? 0
            if ok { return (true, "HTTP \(status) · \(latency) ms") }
            return (false, (res["error"] as? String) ?? "HTTP \(status)")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    func applySettings(_ body: [String: Any]) {
        if let v = body["autoRefresh"] as? Bool { settings.autoRefresh = v }
        if let v = body["anisetteServer"] as? String { settings.anisetteServer = v }
        if let v = body["useCustomAnisette"] as? Bool { settings.useCustomAnisette = v }
        if let v = body["customAnisette"] as? String { settings.customAnisette = v }
        save()
    }

    // MARK: - IPA storage

    func backupPath(for app: LApp) -> URL? {
        guard !app.bundleId.isEmpty else { return nil }
        return backupDir.appendingPathComponent(safeName(app.bundleId) + ".ipa")
    }

    @discardableResult
    func ensureBackup(_ app: LApp) -> URL? {
        guard let backup = backupPath(for: app) else { return nil }
        let fm = FileManager.default
        if fm.fileExists(atPath: backup.path), fileSize(backup) > 0 { return backup }
        if let p = app.ipaPath, fm.fileExists(atPath: p), fileSize(URL(fileURLWithPath: p)) > 0 {
            try? fm.removeItem(at: backup)
            do {
                try fm.copyItem(at: URL(fileURLWithPath: p), to: backup)
                return backup
            } catch { return nil }
        }
        return nil
    }

    func installSource(for app: LApp) -> String? {
        if let b = backupPath(for: app), FileManager.default.fileExists(atPath: b.path), fileSize(b) > 0 {
            return b.path
        }
        if let p = app.ipaPath, FileManager.default.fileExists(atPath: p) { return p }
        return nil
    }

    /// Copies a user-picked .ipa into the app's library folder and installs it.
    func importAndInstall(from url: URL) async {
        guard !installing else {
            onToast?("Đang có tác vụ cài đặt khác chạy, vui lòng đợi.", "warn")
            return
        }
        if account?.loggedIn != true {
            onToast?("Bạn cần đăng nhập Apple ID trước.", "warn")
            return
        }
        ensureDirs()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let base = safeName(url.deletingPathExtension().lastPathComponent)
        let dest = ipaDir.appendingPathComponent(base + ".ipa")
        do {
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: url, to: dest)
        } catch {
            onToast?("Không đọc được file IPA: \(firstLine(error.localizedDescription))", "error")
            return
        }
        lastInstallPath = dest.path
        _ = await runInstall(path: dest.path, target: nil, wasDeactivated: false)
    }

    /// Re-runs the install of the last picked .ipa (after a dropped tunnel etc.).
    func retryLastInstall() {
        guard !installing else {
            onToast?("Đang có tác vụ cài đặt khác chạy, vui lòng đợi.", "warn")
            return
        }
        guard let path = lastInstallPath, FileManager.default.fileExists(atPath: path) else {
            onToast?("Không tìm thấy file IPA để thử lại. Hãy chọn lại file .ipa.", "warn")
            return
        }
        Task { _ = await runInstall(path: path, target: nil, wasDeactivated: false) }
    }

    func startInstall(path: String) {
        guard !installing else {
            onToast?("Đang có tác vụ cài đặt khác chạy, vui lòng đợi.", "warn")
            return
        }
        guard FileManager.default.fileExists(atPath: path) else {
            onToast?("Không tìm thấy file IPA.", "error")
            return
        }
        lastInstallPath = path
        Task { _ = await runInstall(path: path, target: nil, wasDeactivated: false) }
    }

    // MARK: - Install core

    private func stageText(_ phase: String, _ value: Double) -> String {
        switch phase {
        case "download": return "Đang tải IPA từ nguồn…"
        case "prepare": return "Đang chuẩn bị…"
        case "sign":
            if value < 0.12 { return "Đang lấy chứng chỉ ký…" }
            if value < 0.32 { return "Đang tạo App ID & profile…" }
            return "Đang ký ứng dụng…"
        case "upload": return "Đang truyền IPA sang iPhone…"
        case "installing": return "iPhone đang cài đặt…"
        case "done": return "Hoàn tất!"
        default: return "Đang xử lý…"
        }
    }

    func reportProgress(_ value: Double, _ phase: String) {
        let v = min(max(value, 0), 1)
        let changed = phase != lastEmitPhase || abs(v - lastEmitValue) >= 0.02 || v >= 1
        if !changed { return }
        lastEmitPhase = phase
        lastEmitValue = v
        onProgress?(v, phase)
        if let cb = currentBundleId, let idx = apps.firstIndex(where: { $0.bundleId == cb }) {
            apps[idx].progress = v
            apps[idx].busyText = stageText(phase, v)
            onChange?()
        }
    }

    @discardableResult
    func runInstall(path: String, target: LApp?, wasDeactivated: Bool) async -> Bool {
        let udid = LocalCore.shared.deviceUdid
        if udid.isEmpty {
            onInstallDone?(false, target?.name ?? "Ứng dụng", "Thiết bị chưa sẵn sàng. Hãy bật VPN loopback rồi thử lại.", target != nil, wasDeactivated)
            return false
        }
        if account?.loggedIn != true {
            onInstallDone?(false, target?.name ?? "Ứng dụng", "Bạn cần đăng nhập Apple ID trước.", target != nil, wasDeactivated)
            return false
        }
        installing = true
        lastEmitPhase = ""
        lastEmitValue = -1
        currentBundleId = target?.bundleId
        if let t = target, let idx = apps.firstIndex(where: { $0.bundleId == t.bundleId }) {
            apps[idx].isBusy = true
            apps[idx].progress = 0
            apps[idx].busyText = wasDeactivated ? "Đang bật lại ứng dụng…" : "Đang chuẩn bị…"
        }
        onChange?()
        // Ask iOS for extra background time so a quick app switch does not
        // freeze the tunnel mid-upload.
        let bgTask = UIApplication.shared.beginBackgroundTask(withName: "HoshinoInstall") {}
        defer {
            if bgTask != .invalid { UIApplication.shared.endBackgroundTask(bgTask) }
        }
        do {
            let res = try await LocalCore.shared.call("install_ipa", ["udid": udid, "path": path, "increasedMemoryLimit": true])
            let bundleId = (res["bundleId"] as? String) ?? ""
            let orig = (res["originalBundleId"] as? String) ?? ""
            let expires = (res["expiresAt"] as? String) ?? ISO8601DateFormatter().string(from: Date().addingTimeInterval(7 * 86400))
            let nowIso = isoNow()
            var app: LApp
            if let t = target, let idx = apps.firstIndex(where: { $0.bundleId == t.bundleId }) {
                app = apps[idx]
                let keepIdentity = !orig.isEmpty && !(app.originalBundleId ?? "").isEmpty && orig != app.originalBundleId
                if !keepIdentity {
                    if !bundleId.isEmpty { app.bundleId = bundleId }
                    if !orig.isEmpty { app.originalBundleId = orig }
                    if let n = res["name"] as? String, !n.isEmpty { app.name = n }
                    if let v = res["version"] as? String, !v.isEmpty { app.version = v }
                }
            } else if !bundleId.isEmpty, let idx = apps.firstIndex(where: { $0.bundleId == bundleId }) {
                app = apps[idx]
                if let n = res["name"] as? String, !n.isEmpty { app.name = n }
                if let v = res["version"] as? String, !v.isEmpty { app.version = v }
                if !orig.isEmpty { app.originalBundleId = orig }
            } else {
                app = LApp(
                    bundleId: bundleId.isEmpty ? safeName(URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent) : bundleId,
                    originalBundleId: orig.isEmpty ? nil : orig,
                    name: (res["name"] as? String) ?? "Ứng dụng",
                    version: (res["version"] as? String) ?? "",
                    ipaPath: path,
                    color: pickColor(bundleId),
                    iconBase64: res["iconBase64"] as? String,
                    profileName: res["profileName"] as? String,
                    installedAt: nowIso,
                    expiresAt: expires,
                    isInstalledOnDevice: true,
                    deactivated: false,
                    isBusy: false,
                    progress: 0,
                    busyText: ""
                )
            }
            app.ipaPath = path
            if let p = res["profileName"] as? String, !p.isEmpty { app.profileName = p }
            if let icon = res["iconBase64"] as? String, !icon.isEmpty { app.iconBase64 = icon }
            app.installedAt = nowIso
            app.expiresAt = expires
            app.deactivated = false
            app.isInstalledOnDevice = true
            app.isBusy = false
            app.progress = 0
            app.busyText = ""
            // Keep a backup copy of the original IPA so refresh/activate work offline.
            if let backup = backupPath(for: app), backup.path != path {
                let fm = FileManager.default
                if fm.fileExists(atPath: path), !(fm.fileExists(atPath: backup.path) && fileSize(backup) > 0) {
                    try? fm.copyItem(at: URL(fileURLWithPath: path), to: backup)
                }
            }
            if let idx = apps.firstIndex(where: { $0.bundleId == app.bundleId }) {
                apps[idx] = app
            } else {
                apps.append(app)
            }
            installedOnDevice.insert(app.bundleId)
            installing = false
            currentBundleId = nil
            save()
            onChange?()
            onInstallDone?(true, app.name ?? app.bundleId, nil, target != nil, wasDeactivated)
            return true
        } catch {
            if let t = target, let idx = apps.firstIndex(where: { $0.bundleId == t.bundleId }) {
                apps[idx].isBusy = false
                apps[idx].progress = 0
                apps[idx].busyText = ""
            }
            installing = false
            currentBundleId = nil
            save()
            onChange?()
            let msg = friendlyInstallError(firstLine(error.localizedDescription))
            onInstallDone?(false, target?.name ?? "Ứng dụng", msg, target != nil, wasDeactivated)
            return false
        }
    }

    // MARK: - Library actions

    func startRefresh(_ bundleId: String) -> Bool {
        guard !installing else { return false }
        guard let app = apps.first(where: { $0.bundleId == bundleId }) else { return false }
        if app.deactivated == true { return startActivate(bundleId) }
        guard let src = installSource(for: app) else {
            onToast?("Không tìm thấy file IPA gốc của \(app.name ?? bundleId). Hãy xoá khỏi thư viện và cài lại từ file IPA.", "error")
            return true
        }
        Task { _ = await runInstall(path: src, target: app, wasDeactivated: false) }
        return true
    }

    func startActivate(_ bundleId: String) -> Bool {
        guard !installing else { return false }
        guard let app = apps.first(where: { $0.bundleId == bundleId }) else { return false }
        guard let src = installSource(for: app) else {
            onToast?("Không tìm thấy bản sao lưu IPA của \(app.name ?? bundleId). Hãy xoá khỏi thư viện và cài lại từ file IPA.", "error")
            return true
        }
        Task { _ = await runInstall(path: src, target: app, wasDeactivated: true) }
        return true
    }

    func startRefreshAll() -> Bool {
        guard !installing && !refreshingAll else { return false }
        if account?.loggedIn != true {
            onToast?("Bạn cần đăng nhập Apple ID trước.", "warn")
            return false
        }
        refreshingAll = true
        onChange?()
        Task {
            var ok = 0
            var fail = 0
            var any = false
            for app in apps {
                if app.deactivated == true { continue }
                guard let src = installSource(for: app) else { fail += 1; continue }
                any = true
                let success = await runInstall(path: src, target: app, wasDeactivated: false)
                if success { ok += 1 } else { fail += 1 }
            }
            refreshingAll = false
            save()
            onChange?()
            if !any && fail == 0 {
                onToast?("Không có ứng dụng nào đang bật để làm mới.", "info")
            } else if fail == 0 {
                onToast?("Đã làm mới \(ok) ứng dụng.", "success")
            } else {
                onToast?("Đã làm mới \(ok), thất bại \(fail) ứng dụng.", "warn")
            }
        }
        return true
    }

    func deactivate(_ bundleId: String) async -> (Bool, String) {
        guard let idx = apps.firstIndex(where: { $0.bundleId == bundleId }) else {
            return (false, "Không tìm thấy ứng dụng trong thư viện.")
        }
        if installing { return (false, "Đang có tác vụ cài đặt khác chạy, vui lòng đợi.") }
        if account?.loggedIn != true { return (false, "Bạn cần đăng nhập Apple ID trước.") }
        if ensureBackup(apps[idx]) == nil {
            return (false, "Không tìm thấy file IPA gốc để sao lưu. Hãy cài lại từ file IPA rồi thử lại.")
        }
        let udid = LocalCore.shared.deviceUdid
        if apps[idx].isInstalledOnDevice != false {
            do {
                _ = try await LocalCore.shared.call("uninstall_app", ["udid": udid, "bundleId": bundleId])
            } catch {
                var stillThere = true
                if let res = try? await LocalCore.shared.call("list_installed_apps", ["udid": udid]),
                   let arr = res["apps"] as? [[String: Any]] {
                    stillThere = arr.contains { ($0["bundleId"] as? String) == bundleId }
                }
                if stillThere { return (false, firstLine(error.localizedDescription)) }
            }
        }
        if let i = apps.firstIndex(where: { $0.bundleId == bundleId }) {
            apps[i].deactivated = true
            apps[i].isInstalledOnDevice = false
        }
        installedOnDevice.remove(bundleId)
        save()
        onChange?()
        return (true, "")
    }

    func uninstall(_ bundleId: String) async -> (Bool, String) {
        guard let app = apps.first(where: { $0.bundleId == bundleId }) else {
            return (false, "Không tìm thấy ứng dụng trong thư viện.")
        }
        let udid = LocalCore.shared.deviceUdid
        do {
            if app.deactivated != true && app.isInstalledOnDevice != false {
                _ = try await LocalCore.shared.call("uninstall_app", ["udid": udid, "bundleId": bundleId])
            }
            if let i = apps.firstIndex(where: { $0.bundleId == bundleId }) {
                apps[i].isInstalledOnDevice = false
            }
            installedOnDevice.remove(bundleId)
            save()
            onChange?()
            return (true, "")
        } catch {
            return (false, firstLine(error.localizedDescription))
        }
    }

    func remove(_ bundleId: String) {
        guard let app = apps.first(where: { $0.bundleId == bundleId }) else { return }
        if let b = backupPath(for: app) { try? FileManager.default.removeItem(at: b) }
        if let p = app.ipaPath, p.contains("/ipa/") { try? FileManager.default.removeItem(atPath: p) }
        apps.removeAll { $0.bundleId == bundleId }
        installedOnDevice.remove(bundleId)
        save()
        onChange?()
    }

    /// Auto refresh: apps expiring in under 24h get re-signed while the app is open.
    func autoRefreshTick() async {
        guard settings.autoRefresh, !installing, !refreshingAll, !loggingIn else { return }
        guard account?.loggedIn == true, LocalCore.shared.onDevice else { return }
        let now = Date()
        for app in apps {
            if app.deactivated == true { continue }
            if let exp = parseIsoDate(app.expiresAt), exp.timeIntervalSince(now) < 24 * 3600, exp.timeIntervalSince(now) > -3600 {
                if let src = installSource(for: app) {
                    onToast?("Tự động làm mới \(app.name ?? app.bundleId) (còn dưới 24 giờ)…", "info")
                    _ = await runInstall(path: src, target: app, wasDeactivated: false)
                }
                return
            }
        }
    }

    // MARK: - Sources

    private func parseSource(_ url: String, data: Data) throws -> LSource {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "source", code: 1, userInfo: [NSLocalizedDescriptionKey: "Nguồn không phải JSON hợp lệ."])
        }
        let host = URL(string: url)?.host ?? url
        let name = (root["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? host
        var list: [LSourceApp] = []
        if let arr = root["apps"] as? [[String: Any]] {
            for a in arr {
                func s(_ k: String) -> String { (a[k] as? String) ?? "" }
                var app = LSourceApp(
                    sourceUrl: url,
                    sourceName: name,
                    name: s("name"),
                    bundleId: s("bundleIdentifier"),
                    developer: s("developerName"),
                    version: s("version"),
                    size: (a["size"] as? NSNumber)?.int64Value,
                    minOs: s("minOSVersion"),
                    iconUrl: s("iconURL"),
                    color: s("tintColor"),
                    description: s("localizedDescription"),
                    downloadUrl: s("downloadURL")
                )
                if let vers = a["versions"] as? [[String: Any]], let v = vers.first {
                    func vs(_ k: String) -> String { (v[k] as? String) ?? "" }
                    if !vs("version").isEmpty { app.version = vs("version") }
                    if !vs("downloadURL").isEmpty { app.downloadUrl = vs("downloadURL") }
                    if !vs("minOSVersion").isEmpty { app.minOs = vs("minOSVersion") }
                    if let sz = (v["size"] as? NSNumber)?.int64Value, sz > 0 { app.size = sz }
                    if !vs("localizedDescription").isEmpty { app.description = vs("localizedDescription") }
                }
                if app.name.isEmpty || app.bundleId.isEmpty || (app.downloadUrl ?? "").isEmpty { continue }
                list.append(app)
            }
        }
        return LSource(url: url, name: name, error: nil, apps: list)
    }

    func fetchSource(_ url: String) async -> LSource {
        do {
            var req = URLRequest(url: URL(string: url)!)
            req.timeoutInterval = 30
            req.setValue("HoshinoMobile/1.2", forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw NSError(domain: "source", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
            }
            return try parseSource(url, data: data)
        } catch {
            return LSource(url: url, name: url, error: firstLine(error.localizedDescription), apps: [])
        }
    }

    func addSource(_ raw: String) async -> (Bool, String) {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.isEmpty { return (false, "Nhập URL nguồn trước.") }
        if !url.lowercased().hasPrefix("http://") && !url.lowercased().hasPrefix("https://") {
            url = "https://" + url
        }
        if sources.contains(where: { $0.url.lowercased() == url.lowercased() }) {
            return (true, "Nguồn đã có trong danh sách.")
        }
        let s = await fetchSource(url)
        if let e = s.error { return (false, "Không tải được nguồn: \(e)") }
        sources.append(s)
        save()
        onChange?()
        return (true, "Đã thêm nguồn \(s.name ?? url) (\(s.apps.count) ứng dụng).")
    }

    func removeSource(_ url: String) {
        sources.removeAll { $0.url == url }
        save()
        onChange?()
    }

    func refreshSources() async {
        for i in sources.indices {
            let fresh = await fetchSource(sources[i].url)
            if sources.indices.contains(i) { sources[i] = fresh }
        }
        save()
        onChange?()
    }

    func startSourceInstall(_ sourceUrl: String, _ bundleId: String) -> Bool {
        guard !installing else { return false }
        let app = sources.first(where: { $0.url == sourceUrl })?.apps.first(where: { $0.bundleId == bundleId })
            ?? sources.flatMap { $0.apps }.first(where: { $0.bundleId == bundleId })
        guard let app = app, let dl = app.downloadUrl, let url = URL(string: dl) else { return false }
        if account?.loggedIn != true {
            onToast?("Bạn cần đăng nhập Apple ID trước.", "warn")
            return true
        }
        Task { await downloadAndInstall(app, url: url) }
        return true
    }

    private func downloadAndInstall(_ app: LSourceApp, url: URL) async {
        ensureDirs()
        installing = true
        lastEmitPhase = ""
        lastEmitValue = -1
        currentBundleId = nil
        reportProgress(0, "download")
        onChange?()
        let dest = ipaDir.appendingPathComponent(safeName(app.bundleId) + "-" + safeName(app.version ?? "latest") + ".ipa")
        let dl = LocalDownloader(dest: dest)
        dl.onProgress = { [weak self] v in
            Task { @MainActor in self?.reportProgress(v * 0.35, "download") }
        }
        do {
            _ = try await dl.start(from: url)
            reportProgress(0, "prepare")
            _ = await runInstall(path: dest.path, target: nil, wasDeactivated: false)
        } catch {
            installing = false
            currentBundleId = nil
            save()
            onChange?()
            onInstallDone?(false, app.name, "Không tải được IPA: \(firstLine(error.localizedDescription))", false, false)
        }
    }
}

/// URLSession download with progress (used for source IPAs).
private final class LocalDownloader: NSObject, URLSessionDownloadDelegate {
    var onProgress: ((Double) -> Void)?
    private var dest: URL
    private var cont: CheckedContinuation<URL, Error>?
    private var session: URLSession!
    private var lastPct = -1

    init(dest: URL) {
        self.dest = dest
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 1800
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
    }

    func start(from url: URL) async throws -> URL {
        var req = URLRequest(url: url)
        req.setValue("HoshinoMobile/1.2", forHTTPHeaderField: "User-Agent")
        return try await withCheckedThrowingContinuation { (c: CheckedContinuation<URL, Error>) in
            cont = c
            session.downloadTask(with: req).resume()
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let pct = Int(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) * 100)
        if pct != lastPct {
            lastPct = pct
            onProgress?(Double(pct) / 100.0)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let fm = FileManager.default
        do {
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw NSError(domain: "download", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
            }
            try? fm.removeItem(at: dest)
            try fm.moveItem(at: location, to: dest)
            let c = cont
            cont = nil
            session.finishTasksAndInvalidate()
            c?.resume(returning: dest)
        } catch {
            let c = cont
            cont = nil
            session.finishTasksAndInvalidate()
            c?.resume(throwing: error)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error, let c = cont else { return }
        cont = nil
        session.finishTasksAndInvalidate()
        c.resume(throwing: error)
    }
}
