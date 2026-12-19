import SwiftUI

struct AppsView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var confirmApp: AppState?
    @State private var confirmAction: String = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    PillButton(title: "Làm mới tất cả", icon: "arrow.triangle.2.circlepath", action: {
                        Task { await client.refreshAll() }
                    })
                    Spacer()
                    if client.state?.refreshingAll == true || client.state?.installing == true {
                        ProgressView().tint(Palette.accent)
                    }
                    autoBadge
                }
                let apps = client.state?.apps ?? []
                if apps.isEmpty {
                    emptyCard
                } else {
                    ForEach(apps) { app in
                        AppRow(app: app,
                               onRefresh: { Task { await client.refresh(app.bundleId) } },
                               onUninstall: { confirmApp = app; confirmAction = "uninstall" },
                               onRemove: { confirmApp = app; confirmAction = "remove" })
                    }
                }
                if client.state?.installing == true && client.state?.refreshingAll != true {
                    InstallProgressCard()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
        .confirmationDialog(dialogTitle,
                            isPresented: Binding(get: { confirmApp != nil }, set: { if !$0 { confirmApp = nil } }),
                            titleVisibility: .visible) {
            if confirmAction == "uninstall", let app = confirmApp {
                Button("Gỡ khỏi iPhone", role: .destructive) { Task { await client.uninstall(app.bundleId) } }
            }
            if confirmAction == "remove", let app = confirmApp {
                Button("Xoá khỏi thư viện", role: .destructive) { Task { await client.remove(app.bundleId) } }
            }
            Button("Huỷ", role: .cancel) { }
        } message: {
            Text(confirmAction == "uninstall"
                 ? "Ứng dụng bị xoá khỏi thiết bị nhưng vẫn còn trong thư viện để cài lại."
                 : "Ứng dụng trên iPhone (nếu có) không bị ảnh hưởng.")
        }
    }

    private var dialogTitle: String {
        let name = confirmApp?.displayName ?? ""
        return confirmAction == "uninstall" ? "Gỡ \(name) khỏi iPhone?" : "Xoá \(name) khỏi thư viện?"
    }

    private var autoBadge: some View {
        let on = client.state?.settings?.autoRefresh ?? true
        return Chip(text: on ? "Tự động: BẬT" : "Tự động: TẮT",
                    color: on ? Palette.mint : Palette.muted,
                    bg: (on ? Palette.mint : Color.white).opacity(on ? 0.16 : 0.08))
    }

    private var emptyCard: some View {
        GlassCard(padding: 24) {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(Palette.accent.opacity(0.18)).frame(width: 68, height: 68)
                    Image(systemName: "square.stack.3d.up.fill").font(.system(size: 28)).foregroundColor(Palette.accent)
                }
                Text("Thư viện trống").font(.system(size: 17, weight: .semibold)).foregroundColor(Palette.text)
                Text("Vào tab Nguồn để tải ứng dụng từ nguồn AltStore/SideStore, hoặc cài IPA từ máy tính trong tab Cài IPA.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct AppRow: View {
    let app: AppState
    let onRefresh: () -> Void
    let onUninstall: () -> Void
    let onRemove: () -> Void

    var body: some View {
        GlassCard(padding: 14, radius: 24) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    AppIcon(name: app.displayName, bundleId: app.bundleId, colorHex: app.color, base64: app.iconBase64, size: 52)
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
                            let info = expiryInfo(app.expiresAt)
                            Chip(text: info.text, color: info.color, bg: info.bg)
                        }
                    }
                    Spacer(minLength: 4)
                    Menu {
                        Button { onRefresh() } label: { Label("Làm mới", systemImage: "arrow.triangle.2.circlepath") }
                        Button { onUninstall() } label: { Label("Gỡ khỏi iPhone", systemImage: "trash") }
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
                HStack(spacing: 6) {
                    Circle().fill(statusColor).frame(width: 7, height: 7)
                    Text(statusText).font(.system(size: 12, weight: .medium)).foregroundColor(Palette.secondary)
                    Spacer()
                    if let exp = parseIsoDate(app.expiresAt) {
                        Text("Hết hạn " + formatDate(exp)).font(.system(size: 11.5)).foregroundColor(Palette.muted)
                    }
                }
                if app.isBusy == true {
                    VStack(alignment: .leading, spacing: 5) {
                        ProgressView(value: min(max(app.progress ?? 0, 0), 1))
                            .progressViewStyle(.linear)
                            .tint(Palette.accent)
                        Text(app.busyText ?? "Đang xử lý…").font(.system(size: 12)).foregroundColor(Palette.secondary).lineLimit(1)
                    }
                } else {
                    HStack {
                        PillButton(title: "Làm mới", icon: "arrow.triangle.2.circlepath", action: onRefresh)
                        Spacer()
                    }
                }
            }
        }
    }

    private var statusText: String {
        if app.isInstalledOnDevice == true { return "Đang có trên máy" }
        if app.isInstalledOnDevice == false { return "Không thấy trên máy" }
        return "Chưa kiểm tra"
    }

    private var statusColor: Color {
        if app.isInstalledOnDevice == true { return Palette.mint }
        if app.isInstalledOnDevice == false { return Palette.amber }
        return Palette.muted
    }
}
