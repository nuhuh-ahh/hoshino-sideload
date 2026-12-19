// Hoshino tab for Hoshino LC (LiveContainer + SideStore fork).
// Bridges the iPhone to Hoshino Sideload running on the PC over Wi-Fi and
// imports the PC's signing certificate straight into LiveContainer so
// JIT-less apps can be signed without picking files by hand.

import SwiftUI
import UIKit

struct HoshiRootView: View {
    @StateObject private var client = BridgeClient()
    @State private var showSetup = false
    @State private var urlDraft = ""
    @State private var tokenDraft = ""
    @State private var appeared = false
    @State private var certBusy = false
    @State private var certImported = false
    @State private var certTeam = ""
    @State private var certError: String?
    @State private var certNote: String?

    var body: some View {
        ZStack {
            LiquidBackground()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    header
                    if needsSetup {
                        setupCard.staggered(appeared, index: 0)
                    } else {
                        linkCard.staggered(appeared, index: 0)
                        certCard.staggered(appeared, index: 1)
                        if client.connected {
                            deviceCard.staggered(appeared, index: 2)
                            accountCard.staggered(appeared, index: 3)
                            if isBusyInstalling {
                                InstallProgressCard().staggered(appeared, index: 4)
                            }
                            appsCard.staggered(appeared, index: 5)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 28)
            }
        }
        .environmentObject(client)
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .bottom) {
            ToastStack()
                .padding(.horizontal, 16)
                .padding(.bottom, 14)
        }
        .onAppear(perform: handleAppear)
    }

    // MARK: - Derived state

    private var needsSetup: Bool {
        showSetup || !client.isConfigured
    }

    private var isBusyInstalling: Bool {
        client.state?.installing == true || (client.installProgress > 0 && !client.installPhase.isEmpty)
    }

    private var statusText: String {
        if client.connected { return "Đã kết nối máy tính" }
        if client.connecting { return "Đang kết nối…" }
        if let e = client.lastError { return e }
        return "Chưa kết nối"
    }

    private var statusColor: Color {
        if client.connected { return Palette.mint }
        if client.connecting { return Palette.amber }
        return Palette.red
    }

    // MARK: - Lifecycle

    private func handleAppear() {
        refreshCertState()
        urlDraft = client.serverUrl
        tokenDraft = client.token
        if !appeared {
            withAnimation(Motion.gentle) { appeared = true }
        }
        if !client.connected && !client.connecting {
            let hadFile = client.loadConfigFromDocuments()
            if hadFile {
                urlDraft = client.serverUrl
                tokenDraft = client.token
            }
            if client.isConfigured {
                client.connect(announce: false)
            }
        }
    }

    private func refreshCertState() {
        certImported = LCSharedUtils.certificatePassword() != nil
        certTeam = LCSharedUtils.teamIdentifier() ?? ""
    }

    private func applyDraftAndConnect() {
        client.serverUrl = urlDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        client.token = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        showSetup = false
        client.connect()
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hoshino")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundColor(Palette.text)
                Text("Sideload & ký ứng dụng từ máy tính")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
            }
            Spacer(minLength: 6)
            HStack(spacing: 5) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: statusColor.opacity(0.8), radius: 4, x: 0, y: 0)
                Text(statusShort)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(statusColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.07)))
            .overlay(Capsule().strokeBorder(statusColor.opacity(0.45), lineWidth: 0.8))
        }
        .padding(.top, 4)
    }

    private var statusShort: String {
        if client.connected { return "Đã kết nối" }
        if client.connecting { return "Đang nối…" }
        return "Ngoại tuyến"
    }

    // MARK: - Setup / link

    private var setupCard: some View {
        GlassCard(padding: 16, radius: 26, tint: Palette.accent) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Palette.accent)
                    Text("Kết nối tới máy tính")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Palette.text)
                }
                Text("Mở Hoshino Sideload trên Windows và bật cầu nối Wi-Fi. Nhập địa chỉ IP cùng mã kết nối hiển thị trên máy tính. Trên PC bấm “Gửi chứng chỉ ký cho LiveContainer” thì cấu hình này sẽ tự điền.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                GlassField(placeholder: "http://192.168.1.10:8765", text: $urlDraft, keyboard: .URL)
                GlassField(placeholder: "Mã kết nối (8 ký tự)", text: $tokenDraft)
                HStack(spacing: 8) {
                    PillButton(title: "Kết nối", icon: "wifi", tint: Palette.accent, disabled: urlDraft.isEmpty || tokenDraft.isEmpty, fullWidth: true, compact: false) {
                        applyDraftAndConnect()
                    }
                    if client.isConfigured {
                        PillButton(title: "Huỷ", icon: "xmark", tint: Palette.secondary, filled: false, compact: false) {
                            withAnimation(Motion.snappy) {
                                urlDraft = client.serverUrl
                                tokenDraft = client.token
                                showSetup = false
                            }
                        }
                    }
                }
            }
        }
    }

    private var linkCard: some View {
        GlassCard(padding: 14, radius: 24, tint: client.connected ? Palette.mint : Palette.amber) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill((client.connected ? Palette.mint : Palette.amber).opacity(0.18))
                            .frame(width: 38, height: 38)
                        Image(systemName: client.connected ? "desktopcomputer" : "wifi.exclamationmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(client.connected ? Palette.mint : Palette.amber)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(client.baseUrl)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Palette.text)
                            .lineLimit(1)
                        Text(statusText)
                            .font(.system(size: 11.5))
                            .foregroundColor(client.connected ? Palette.secondary : Palette.amber)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }
                HStack(spacing: 8) {
                    if client.connected {
                        PillButton(title: "Ngắt", icon: "wifi.slash", tint: Palette.secondary, filled: false, compact: true) {
                            client.disconnect()
                        }
                    } else {
                        PillButton(title: "Kết nối lại", icon: "arrow.clockwise", tint: Palette.accent, compact: true) {
                            client.connect()
                        }
                    }
                    PillButton(title: "Đổi địa chỉ", icon: "pencil", tint: Palette.accent, filled: false, compact: true) {
                        urlDraft = client.serverUrl
                        tokenDraft = client.token
                        withAnimation(Motion.snappy) { showSetup = true }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Certificate

    private var certDetail: String {
        if certImported {
            let t = certTeam.isEmpty ? "—" : certTeam
            return "LiveContainer đã có chứng chỉ ký (team \(t)). Ứng dụng cài trong tab Ứng dụng sẽ được ký bằng chứng chỉ này."
        }
        return "Chưa có chứng chỉ ký. Nhấn nút bên dưới để PC xuất chứng chỉ .p12, gửi sang LiveContainer rồi tự nhập luôn — không cần chọn tệp hay gõ mật khẩu."
    }

    private var certCard: some View {
        GlassCard(padding: 14, radius: 24, tint: Palette.accent2) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: certImported ? "checkmark.seal.fill" : "signature")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(certImported ? Palette.mint : Palette.accent2)
                    Text("Chứng chỉ ký LiveContainer")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Chip(text: certImported ? "Đã nhập" : "Chưa có", icon: certImported ? "checkmark" : "exclamationmark", color: certImported ? Palette.mint : Palette.amber, bg: (certImported ? Palette.mint : Palette.amber).opacity(0.14))
                }
                Text(certDetail)
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                if let err = certError {
                    Text(err)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Palette.red)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let note = certNote {
                    Text(note)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Palette.mint)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                PillButton(title: certBusy ? "Đang nhận chứng chỉ…" : (certImported ? "Nhập lại chứng chỉ từ PC" : "Nhận chứng chỉ từ PC"), icon: "key.horizontal.fill", tint: Palette.accent2, disabled: certBusy || !client.connected, fullWidth: true, compact: false) {
                    Task { await importCert() }
                }
                if !client.connected {
                    Text("Cần kết nối máy tính trước khi nhận chứng chỉ.")
                        .font(.system(size: 11))
                        .foregroundColor(Palette.muted)
                }
            }
        }
    }

    @MainActor
    private func importCert() async {
        guard !certBusy else { return }
        certBusy = true
        certError = nil
        certNote = nil
        defer { certBusy = false }
        do {
            let res = try await client.fetchCertFromPC()
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            let p12URL = docs.appendingPathComponent("hoshino-cert.p12")
            let passURL = docs.appendingPathComponent("hoshino-cert-pass.txt")
            guard let data = try? Data(contentsOf: p12URL), !data.isEmpty else {
                certError = "PC báo đã gửi nhưng chưa thấy hoshino-cert.p12 trong Documents của LiveContainer. Hãy mở LiveContainer một lần rồi thử lại."
                Haptics.error()
                return
            }
            var password = ((try? String(contentsOf: passURL, encoding: .utf8)) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if password.isEmpty { password = (res["password"] as? String) ?? "" }
            guard !password.isEmpty else {
                certError = "Thiếu mật khẩu mở tệp .p12."
                Haptics.error()
                return
            }
            guard let team = LCUtils.getCertTeamId(withKeyData: data, password: password) else {
                certError = "Không đọc được chứng chỉ .p12 do PC gửi. Hãy thử gửi lại từ PC."
                Haptics.error()
                return
            }
            let myTeam = LCSharedUtils.teamIdentifier() ?? ""
            if !myTeam.isEmpty && team != myTeam {
                certError = "Chứng chỉ thuộc team \(team) nhưng LiveContainer được ký bằng team \(myTeam). Hãy cài bản Hoshino LC bằng đúng Apple ID đang đăng nhập trên PC."
                Haptics.error()
                return
            }
            let ud = LCUtils.appGroupUserDefault
            ud.set(data, forKey: "LCCertificateData")
            ud.set(password, forKey: "LCCertificatePassword")
            ud.set(Date(), forKey: "LCCertificateUpdateDate")
            UserDefaults.standard.set(LCSharedUtils.appGroupID(), forKey: "LCAppGroupID")
            refreshCertState()
            certNote = "Đã nhập chứng chỉ cho team \(team). Bây giờ bạn có thể cài IPA trong tab Ứng dụng và LiveContainer sẽ ký bằng chứng chỉ này."
            Haptics.success()
            client.toast("Đã nhập chứng chỉ ký cho LiveContainer (team \(team)).", kind: "success")
        } catch {
            certError = client.friendlyError(error)
            Haptics.error()
        }
    }

    // MARK: - Device / account

    private func deviceSubtitle(_ d: DeviceState?) -> String {
        guard let d = d else { return "Chưa có thiết bị" }
        var parts: [String] = []
        if let m = d.model, !m.isEmpty { parts.append(m) }
        if let v = d.ios, !v.isEmpty { parts.append("iOS \(v)") }
        if let c = d.connection, !c.isEmpty { parts.append(c) }
        return parts.isEmpty ? "iPhone" : parts.joined(separator: " · ")
    }

    private var deviceCard: some View {
        let d = client.state?.device
        return GlassCard(padding: 14, radius: 24, tint: Palette.sky) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: [Palette.sky.opacity(0.34), Palette.accent.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 40, height: 40)
                    Image(systemName: "iphone")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(Palette.text)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(d?.name ?? "iPhone")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    Text(deviceSubtitle(d))
                        .font(.system(size: 11.5))
                        .foregroundColor(Palette.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let b = d?.battery {
                    Chip(text: "\(b)%", icon: "battery.75", color: b <= 20 ? Palette.red : Palette.mint, bg: (b <= 20 ? Palette.red : Palette.mint).opacity(0.14))
                }
            }
        }
    }

    private var accountCard: some View {
        let acc = client.state?.account
        let loggedIn = acc?.loggedIn == true
        let refreshing = client.state?.refreshingAll == true
        return GlassCard(padding: 14, radius: 24, tint: Palette.accent) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(LinearGradient(colors: [Palette.accent.opacity(0.45), Palette.accent2.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 40, height: 40)
                        Text(loggedIn ? (acc?.initial ?? "A") : "?")
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .foregroundColor(Palette.text)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loggedIn ? (acc?.displayName ?? "Apple ID") : "Chưa đăng nhập Apple ID")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(Palette.text)
                            .lineLimit(1)
                        Text(loggedIn ? (acc?.email ?? "") : "Đăng nhập trên PC hoặc trong Hoshino Mobile để cài & làm mới ứng dụng.")
                            .font(.system(size: 11.5))
                            .foregroundColor(Palette.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                }
                if loggedIn {
                    HStack(spacing: 8) {
                        Chip(text: "Team: " + (acc?.teamName ?? acc?.teamId ?? "—"), icon: "person.2.fill", color: Palette.accent, bg: Palette.accent.opacity(0.14))
                        Spacer(minLength: 4)
                        PillButton(title: refreshing ? "Đang làm mới…" : "Làm mới tất cả", icon: "arrow.triangle.2.circlepath", tint: Palette.mint, disabled: refreshing, compact: true) {
                            Task { await client.refreshAll() }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Apps

    private var appsCard: some View {
        let apps = client.state?.apps ?? []
        return GlassCard(padding: 14, radius: 24) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 8) {
                    Image(systemName: "square.stack.3d.up.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.accent)
                    Text("Thư viện trên máy tính")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.text)
                    Spacer(minLength: 4)
                    Chip(text: "\(apps.count)", icon: "app.badge", color: Palette.secondary)
                }
                if apps.isEmpty {
                    Text("Chưa có ứng dụng nào. Cài IPA từ PC hoặc thêm nguồn trong Hoshino Sideload / Hoshino Mobile.")
                        .font(.system(size: 12))
                        .foregroundColor(Palette.secondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(spacing: 11) {
                        ForEach(apps) { app in
                            appRow(app)
                        }
                    }
                }
            }
        }
    }

    private func appRow(_ app: AppState) -> some View {
        let info = expiryInfo(app.expiresAt)
        return HStack(spacing: 10) {
            AppIcon(name: app.displayName, bundleId: app.bundleId, colorHex: app.color, base64: app.iconBase64, size: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(app.displayName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(Palette.text)
                    .lineLimit(1)
                appChip(app, info: info)
            }
            Spacer(minLength: 4)
            appAction(app)
        }
    }

    @ViewBuilder
    private func appChip(_ app: AppState, info: ExpiryInfo) -> some View {
        if app.deactivated == true {
            Chip(text: "Đã tắt · có bản sao lưu", icon: "pause.fill", color: Palette.amber, bg: Palette.amber.opacity(0.14))
        } else if app.isInstalledOnDevice == true {
            Chip(text: info.text, icon: "clock.fill", color: info.color, bg: info.bg)
        } else {
            Chip(text: "Chưa cài lên iPhone", icon: "icloud.and.arrow.down", color: Palette.secondary)
        }
    }

    @ViewBuilder
    private func appAction(_ app: AppState) -> some View {
        if app.deactivated == true {
            PillButton(title: "Bật lại", icon: "play.fill", tint: Palette.mint, disabled: app.isBusy == true, compact: true) {
                Task { await client.activate(app.bundleId) }
            }
        } else {
            PillButton(title: "Làm mới", icon: "arrow.triangle.2.circlepath", tint: Palette.accent, disabled: app.isBusy == true || app.isInstalledOnDevice != true, compact: true) {
                Task { await client.refresh(app.bundleId) }
            }
        }
    }
}
