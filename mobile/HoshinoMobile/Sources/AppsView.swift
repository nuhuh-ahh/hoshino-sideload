import SwiftUI

struct AppsView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var confirmApp: AppState?
    @State private var confirmAction: String = ""
    @State private var appeared = false
    @State private var reloading = false
    @Environment(\.pageActive) private var pageActive

    private var apps: [AppState] { client.state?.apps ?? [] }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                topBar
                if apps.isEmpty {
                    EmptyStateCard(icon: "square.stack.3d.up.fill",
                                   title: "Thư viện trống",
                                   message: client.localMode
                                     ? "Vào tab Cài IPA để chọn file .ipa trên iPhone, hoặc thêm nguồn AltStore/SideStore ở tab Nguồn."
                                     : "Vào tab Nguồn để tải ứng dụng từ nguồn AltStore/SideStore, hoặc cài IPA từ máy tính trong tab Cài IPA.")
                        .staggered(appeared, index: 0)
                        .rowTransition()
                    if client.localMode {
                        localEmptyActions
                            .staggered(appeared, index: 1)
                            .rowTransition()
                    }
                } else {
                    ForEach(apps) { app in
                        AppRow(app: app,
                               localOnly: client.localMode,
                               onPrimary: { Task { await primaryAction(app) } },
                               onDeactivate: { askConfirm(app, "deactivate") },
                               onUninstall: { askConfirm(app, "uninstall") },
                               onRemove: { askConfirm(app, "remove") })
                            .staggered(appeared, index: apps.firstIndex(where: { $0.id == app.id }) ?? 0)
                            .rowTransition()
                    }
                }
                if client.state?.installing == true && client.state?.refreshingAll != true {
                    InstallProgressCard()
                        .rowTransition()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 132)
            .animation(Motion.list, value: apps.map { $0.id })
            .animation(Motion.snappy, value: apps.isEmpty)
            .animation(Motion.spring, value: client.state?.installing == true)
        }
        .refreshable {
            await doReload()
        }
        .confirmationDialog(dialogTitle, isPresented: Binding(get: { confirmApp != nil }, set: { if !$0 { confirmApp = nil } }), titleVisibility: .visible) {
            confirmButtons
        } message: {
            Text(dialogMessage)
        }
        .onAppear {
            if pageActive { appeared = true }
        }
        .onChange(of: pageActive) { active in
            if active && !appeared {
                withAnimation(Motion.gentle) { appeared = true }
            }
        }
    }

    private var localEmptyActions: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Chưa thấy ứng dụng nào", systemImage: "arrow.clockwise.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Bấm nút bên dưới để quét các ứng dụng đang có trên iPhone và đưa vào thư viện, hoặc kéo xuống để tải lại. Ứng dụng đã cài trước đó từ máy tính sẽ tự xuất hiện khi máy tính gửi cấu hình (kèm thư viện + IPA).")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                PillButton(title: "Quét ứng dụng trên iPhone", icon: "arrow.clockwise", fullWidth: true, action: {
                    Task { await doReload(all: true) }
                })
            }
        }
    }

    private func doReload(all: Bool = false) async {
        if reloading { return }
        reloading = true
        if client.localMode {
            if all { await client.syncAllInstalledLocal() }
            else { await client.reloadLocal() }
        } else {
            client.connect(announce: false)
        }
        reloading = false
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            PillButton(title: "Làm mới tất cả", icon: "arrow.triangle.2.circlepath", action: {
                Task { await client.refreshAll() }
            })
            reloadButton
            if client.state?.refreshingAll == true || client.state?.installing == true || reloading {
                ProgressView().tint(Palette.accent)
            }
            Spacer(minLength: 4)
            autoBadge
        }
    }

    private var reloadButton: some View {
        Button {
            Haptics.tap()
            Task { await doReload() }
        } label: {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(Palette.text)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(Circle().fill(LinearGradient(colors: [Color.white.opacity(0.20), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1))
                .rotationEffect(.degrees(reloading ? 360 : 0))
                .animation(reloading ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: reloading)
        }
        .buttonStyle(PressableStyle(scale: 0.9))
        .accessibilityLabel("Tải lại danh sách ứng dụng")
    }

    private var autoBadge: some View {
        let on: Bool = client.state?.settings?.autoRefresh ?? true
        return Chip(text: on ? "Tự động" : "Tắt tự động",
                    icon: on ? "bolt.fill" : "bolt.slash.fill",
                    color: on ? Palette.mint : Palette.muted,
                    bg: (on ? Palette.mint : Color.white).opacity(on ? 0.16 : 0.08))
    }

    private func primaryAction(_ app: AppState) async {
        if app.deactivated == true {
            await client.activate(app.bundleId)
        } else {
            await client.refresh(app.bundleId)
        }
    }

    private func askConfirm(_ app: AppState, _ action: String) {
        Haptics.tap()
        confirmAction = action
        confirmApp = app
    }

    private var dialogTitle: String {
        let name = confirmApp?.displayName ?? ""
        switch confirmAction {
        case "deactivate": return "Tắt \(name)?"
        case "uninstall": return "Gỡ \(name) khỏi iPhone?"
        case "remove": return "Xoá \(name) khỏi thư viện?"
        default: return name
        }
    }

    private var dialogMessage: String {
        switch confirmAction {
        case "deactivate":
            return "Ứng dụng sẽ bị gỡ khỏi iPhone nhưng Hoshino giữ lại bản sao lưu IPA trong thư viện. Khi cần dùng lại, bấm \"Bật lại\" để ký & cài lại (dữ liệu trong app trên máy sẽ mất như khi gỡ app)."
        case "uninstall":
            return "Ứng dụng bị xoá khỏi thiết bị nhưng vẫn còn trong thư viện để cài lại."
        case "remove":
            return "Ứng dụng trên iPhone (nếu có) không bị ảnh hưởng. Bản sao lưu IPA cũng sẽ bị xoá."
        default:
            return ""
        }
    }

    @ViewBuilder
    private var confirmButtons: some View {
        if confirmAction == "deactivate", let app = confirmApp {
            Button("Tắt ứng dụng", role: .destructive) {
                let id = app.bundleId
                Task { await client.deactivate(id) }
            }
        }
        if confirmAction == "uninstall", let app = confirmApp {
            Button("Gỡ khỏi iPhone", role: .destructive) {
                let id = app.bundleId
                Task { await client.uninstall(id) }
            }
        }
        if confirmAction == "remove", let app = confirmApp {
            Button("Xoá khỏi thư viện", role: .destructive) {
                let id = app.bundleId
                Task { await client.remove(id) }
            }
        }
        Button("Huỷ", role: .cancel) { }
    }
}

struct AppRow: View {
    let app: AppState
    var localOnly: Bool = false
    let onPrimary: () -> Void
    let onDeactivate: () -> Void
    let onUninstall: () -> Void
    let onRemove: () -> Void

    private var deactivated: Bool { app.deactivated == true }

    /// On-device: an app imported from the phone list has no IPA to re-sign.
    private var missingIpa: Bool {
        guard localOnly, !deactivated else { return false }
        let p = app.ipaPath ?? ""
        return p.isEmpty || !FileManager.default.fileExists(atPath: p)
    }

    var body: some View {
        GlassCard(padding: 14, radius: 26, tint: deactivated ? Palette.amber : nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    AppIcon(name: app.displayName, bundleId: app.bundleId, colorHex: app.color, base64: app.iconBase64, size: 52)
                        .opacity(deactivated ? 0.55 : 1)
                    infoColumn
                    Spacer(minLength: 4)
                    menuButton
                }
                statusRow
                if app.isBusy == true {
                    busyView
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                } else {
                    actionRow
                        .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                }
            }
            .animation(Motion.snappy, value: app.isBusy == true)
            .animation(Motion.snappy, value: app.deactivated == true)
            .animation(Motion.snappy, value: missingIpa)
        }
    }

    private var infoColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(app.displayName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundColor(Palette.text)
                .lineLimit(1)
            Text(app.bundleId)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(Palette.muted)
                .lineLimit(1)
            HStack(spacing: 6) {
                Chip(text: "v" + (app.version ?? "?"))
                badge
            }
        }
    }

    @ViewBuilder
    private var badge: some View {
        if deactivated {
            Chip(text: "Đã tắt", icon: "pause.fill", color: Palette.amber, bg: Palette.amber.opacity(0.16))
        } else {
            let info = expiryInfo(app.expiresAt)
            Chip(text: info.text, color: info.color, bg: info.bg)
        }
    }

    private var statusRow: some View {
        HStack(spacing: 6) {
            Circle().fill(statusColor).frame(width: 7, height: 7)
            Text(statusText)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Palette.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailingStatus
        }
    }

    @ViewBuilder
    private var trailingStatus: some View {
        if deactivated {
            Text("Có bản sao lưu IPA")
                .font(.system(size: 11.5))
                .foregroundColor(Palette.muted)
                .lineLimit(1)
        } else if let exp = parseIsoDate(app.expiresAt) {
            Text("Hết hạn " + formatDate(exp))
                .font(.system(size: 11.5))
                .foregroundColor(Palette.muted)
                .lineLimit(1)
        }
    }

    private var menuButton: some View {
        Menu {
            if deactivated {
                Button { onPrimary() } label: { Label("Bật lại ứng dụng", systemImage: "play.fill") }
            } else {
                Button { onPrimary() } label: { Label("Làm mới", systemImage: "arrow.triangle.2.circlepath") }
                Button { onDeactivate() } label: { Label("Tắt (giữ bản sao lưu)", systemImage: "pause.circle") }
                Button { onUninstall() } label: { Label("Gỡ khỏi iPhone", systemImage: "trash") }
            }
            Button(role: .destructive) { onRemove() } label: { Label("Xoá khỏi thư viện", systemImage: "minus.circle") }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(Palette.text)
                .frame(width: 36, height: 36)
                .background(Circle().fill(.ultraThinMaterial))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        }
    }

    private var busyView: some View {
        VStack(alignment: .leading, spacing: 6) {
            GlassProgressBar(value: app.progress ?? 0)
            Text(app.busyText ?? "Đang xử lý…")
                .font(.system(size: 12))
                .foregroundColor(Palette.secondary)
                .lineLimit(1)
        }
    }

    private var actionRow: some View {
        HStack(spacing: 8) {
            if deactivated {
                PillButton(title: "Bật lại", icon: "play.fill", tint: Palette.amber, fullWidth: true, action: onPrimary)
            } else if missingIpa {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle.fill").foregroundColor(Palette.amber).font(.system(size: 12))
                    Text("Thiếu file IPA gốc — không thể làm mới. Cài lại từ .ipa trong tab Cài IPA.")
                        .font(.system(size: 11.5))
                        .foregroundColor(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                PillButton(title: "Làm mới", icon: "arrow.triangle.2.circlepath", action: onPrimary)
                PillButton(title: "Tắt", icon: "pause.fill", filled: false, action: onDeactivate)
                Spacer(minLength: 0)
            }
        }
    }

    private var statusText: String {
        if deactivated { return "Đã tắt · giữ bản sao lưu" }
        if app.isInstalledOnDevice == true { return "Đang có trên máy" }
        if app.isInstalledOnDevice == false { return "Không thấy trên máy" }
        return "Chưa kiểm tra"
    }

    private var statusColor: Color {
        if deactivated { return Palette.amber }
        if app.isInstalledOnDevice == true { return Palette.mint }
        if app.isInstalledOnDevice == false { return Palette.amber }
        return Palette.muted
    }
}
