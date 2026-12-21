import Foundation

struct DeviceState: Codable {
    var udid: String
    var name: String
    var model: String?
    var productType: String?
    var ios: String?
    var battery: Int?
    var trusted: Bool?
    var connection: String?
}

struct TeamState: Codable, Identifiable {
    var teamId: String
    var name: String?
    var type: String?
    var id: String { teamId }
    var display: String { (name?.isEmpty == false) ? name! : teamId }
}

struct AccountState: Codable {
    var loggedIn: Bool
    var email: String?
    var firstName: String?
    var lastName: String?
    var teamId: String?
    var teamName: String?
    var anisetteUrl: String?
    var teams: [TeamState]?
    var displayName: String {
        let full = [firstName, lastName].compactMap { $0 }.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return full.isEmpty ? (email ?? "Apple ID") : full
    }
    var initial: String { String(displayName.prefix(1)).uppercased() }
}

struct AppState: Codable, Identifiable {
    var bundleId: String
    var name: String?
    var version: String?
    var ipaPath: String?
    var color: String?
    var iconBase64: String?
    var expiresAt: String?
    var isInstalledOnDevice: Bool?
    var deactivated: Bool?
    var hasBackup: Bool?
    var isBusy: Bool?
    var progress: Double?
    var busyText: String?
    var profileName: String?
    var id: String { bundleId }
    var displayName: String { (name?.isEmpty == false) ? name! : bundleId }
}

struct SourceState: Codable, Identifiable {
    var url: String
    var name: String?
    var appCount: Int?
    var error: String?
    var id: String { url }
}

struct SourceAppState: Codable, Identifiable {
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
    var id: String { bundleId + "|" + sourceUrl }
}

struct PairingAppState: Codable, Identifiable {
    var name: String
    var bundleId: String
    var placed: Bool?
    var isMobile: Bool?
    var id: String { bundleId }
}

struct AnisetteOption: Codable, Identifiable {
    var label: String
    var url: String
    var id: String { url }
}

struct SettingsState: Codable {
    var autoRefresh: Bool?
    var anisetteServer: String?
    var useCustomAnisette: Bool?
    var customAnisette: String?
    var bridgeUrl: String?
    var bridgePort: Int?
    var bridgeToken: String?
    var autoPlacePairing: Bool?
    var defaultAnisette: [AnisetteOption]?
}

struct FullState: Codable {
    var device: DeviceState?
    var account: AccountState?
    var apps: [AppState]?
    var sources: [SourceState]?
    var sourceApps: [SourceAppState]?
    var pairingApps: [PairingAppState]?
    var settings: SettingsState?
    var installing: Bool?
    var loggingIn: Bool?
    var refreshingAll: Bool?
    var installedOnDevice: [String]?
    var mobileInstalled: Bool?
    var liveContainerInstalled: Bool?
    var sideStoreInstalled: Bool?
}

struct TrustedNumber: Codable, Identifiable {
    var numberWithDialCode: String
    var lastTwoDigits: String?
    var pushMode: String?
    var id: UInt32
}

struct TwoFactorParams: Codable {
    var lastError: String?
    var unknown: Bool?
    var sms: Bool?
    var numbers: [TrustedNumber]?
    var selectedNumberId: UInt32?
}

struct TfaRequest: Identifiable {
    let id = UUID()
    let params: TwoFactorParams
}

struct MaxCert: Codable, Identifiable {
    var name: String?
    var serialNumber: String?
    var machineName: String?
    var certificateId: String?
    var id: String { serialNumber ?? (name ?? "cert") }
}

struct MaxCertsRequest: Identifiable {
    let id = UUID()
    let certs: [MaxCert]
}

struct BridgeEvent: Codable {
    var seq: Int64?
    var type: String?
    var ok: Bool?
    var error: String?
    var kind: String?
    var phase: String?
    var value: Double?
    var name: String?
    var reason: String?
    var refresh: Bool?
    var activate: Bool?
    var params: TwoFactorParams?
    var certs: [MaxCert]?
    var level: String?
    var message: String?
}

struct EventsResponse: Codable {
    var events: [BridgeEvent]
    var next: Int64
}

struct ToastItem: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let kind: String
}

struct BridgeConfigFile: Codable {
    var url: String
    var token: String
}

struct InstallDoneInfo {
    let ok: Bool
    let message: String
    /// Failure of a fresh install (not a refresh/activate) that can be retried in one tap.
    var retryable: Bool = false
}

func parseIsoDate(_ s: String?) -> Date? {
    guard let s = s, s.count >= 19 else { return nil }
    // Full ISO-8601 with timezone offset (e.g. PC library.json: "2026-12-19T10:00:00+07:00").
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime]
    if let d = iso.date(from: s) { return d }
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = iso.date(from: s) { return d }
    // Fallback: naive "yyyy-MM-ddTHH:mm:ss" treated as UTC (engine timestamps).
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.date(from: String(s.prefix(19)))
}

func formatDate(_ d: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "vi_VN")
    f.dateFormat = "HH:mm dd/MM"
    return f.string(from: d)
}

func formatSize(_ bytes: Int64) -> String {
    if bytes >= 1_048_576 { return String(format: "%.1f MB", Double(bytes) / 1_048_576.0) }
    return String(format: "%.0f KB", Double(bytes) / 1024.0)
}
