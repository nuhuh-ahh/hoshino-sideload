import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var appeared = false
    @Environment(\.pageActive) private var pageActive

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                connectionCard
                    .staggered(appeared, index: 0)
                selfRefreshCard
                    .staggered(appeared, index: 1)
                liveContainerCertCard
                    .staggered(appeared, index: 2)
                refreshCard
                    .staggered(appeared, index: 3)
                pairingCard
                    .staggered(appeared, index: 4)
                aboutCard
                    .staggered(appeared, index: 5)
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 132)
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

    private var connectionCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Kết nối máy tính", systemImage: "wifi")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                HStack(spacing: 8) {
                    Circle().fill(client.connected ? Palette.mint : Palette.muted).frame(width: 8, height: 8)
                    Text(connectionText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    if let e = client.lastError, !client.connected {
                        Text(e).font(.system(size: 12)).foregroundColor(Palette.red).lineLimit(1)
                    }
                }
                HStack(spacing: 8) {
                    GlassField(placeholder: "http://192.168.1.5:8765", text: $client.serverUrl, keyboard: .URL)
                    GlassField(placeholder: "Mã kết nối", text: $client.token).frame(width: 108)
                }
                HStack(spacing: 8) {
                    PillButton(title: "Kết nối", icon: "link", compact: true, action: { client.connect() })
                    PillButton(title: "Đọc cấu hình từ máy tính", icon: "doc.badge.arrow.up", filled: false, compact: true, action: readConfigAndConnect)
                }
                Text("Máy tính và iPhone cần cùng mạng Wi-Fi. Địa chỉ + mã kết nối hiển thị trong Cài đặt của Hoshino Sideload trên máy tính. Nếu không kết nối được, hãy cho phép ứng dụng qua Windows Firewall.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var connectionText: String {
        if client.connected { return "Đã kết nối" }
        if client.connecting { return "Đang kết nối…" }
        return "Chưa kết nối"
    }

    private func readConfigAndConnect() {
        if client.loadConfigFromDocuments() {
            client.connect()
            client.toast("Đã đọc cấu hình và kết nối.", kind: "success")
        } else {
            client.toast("Không thấy hoshino-bridge.json. Trên máy tính: Pairing file → \"Gửi pairing + cấu hình cho Hoshino Mobile\".", kind: "warn")
        }
    }

    // MARK: - Refresh Hoshino Mobile itself

    private var selfApp: AppState? {
        let list: [AppState] = client.state?.apps ?? []
        return list.first { $0.bundleId.hasPrefix("com.hoshino.mobile") }
    }

    private var selfRefreshCard: some View {
        GlassCard(padding: 16, tint: Palette.accent) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Làm mới chính Hoshino Mobile", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                if let app = selfApp {
                    selfAppBody(app)
                } else {
                    Text("Chưa thấy Hoshino Mobile trong thư viện trên máy tính. Hãy cài IPA này từ Hoshino Sideload (Pairing file → Cài Hoshino Mobile) để app có thể tự làm mới chính nó.")
                        .font(.system(size: 12))
                        .foregroundColor(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder
    private func selfAppBody(_ app: AppState) -> some View {
        let off: Bool = app.deactivated == true
        let info: ExpiryInfo = expiryInfo(app.expiresAt)
        HStack(spacing: 6) {
            Chip(text: "v" + (app.version ?? "?"))
            if off {
                Chip(text: "Đã tắt", icon: "pause.fill", color: Palette.amber, bg: Palette.amber.opacity(0.16))
            } else {
                Chip(text: info.text, color: info.color, bg: info.bg)
            }
        }
        Text("Hoshino Mobile nằm trong thư viện trên máy tính nên có thể tự làm mới chính nó: máy tính ký lại IPA rồi cài đè qua cáp USB. iPhone cần cắm vào máy tính; iOS sẽ đóng app trong lúc cài, bạn mở lại bình thường và hạn 7 ngày được cộng thêm. Bật \"Tự động làm mới\" trên máy tính để app tự gia hạn khi còn dưới 24 giờ.")
            .font(.system(size: 12))
            .foregroundColor(Palette.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 8) {
            PillButton(title: off ? "Bật lại Hoshino Mobile" : "Làm mới Hoshino Mobile", icon: "arrow.triangle.2.circlepath", compact: true, action: {
                Task {
                    if off { await client.activate(app.bundleId) }
                    else { await client.refresh(app.bundleId) }
                }
            })
            Spacer(minLength: 0)
        }
    }

    // MARK: - Signing certificate for LiveContainer

    private var liveContainerCertCard: some View {
        GlassCard(padding: 16, tint: Palette.accent2) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Chứng chỉ ký cho LiveContainer", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Xuất chứng chỉ + khoá riêng của Apple ID trên máy tính thành hoshino-cert.p12 rồi gửi vào Documents của LiveContainer. Mở LiveContainer → Cài đặt → Import Certificate → chọn hoshino-cert.p12 (mật khẩu tự copy). LiveContainer sẽ ký & cài IPA ngay trên iPhone bằng chứng chỉ này mà không cần thêm App ID.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PillButton(title: "Gửi chứng chỉ sang LiveContainer", icon: "paperplane.fill", compact: true, action: {
                        Task { await client.sendCertToLiveContainer() }
                    })
                    Spacer(minLength: 0)
                }
            }
        }
    }

    // MARK: - Auto refresh

    private var refreshCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Label("Làm mới & chạy nền", systemImage: "clock.arrow.circlepath")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                Toggle(isOn: Binding(get: { client.state?.settings?.autoRefresh ?? true }, set: { v in
                    Task { await client.applySettings(["autoRefresh": v]) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tự động làm mới ứng dụng").font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.text)
                        Text("Khi còn dưới 24 giờ là hết hạn và iPhone đang kết nối, máy tính tự ký lại & cài đặt.")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Palette.accent)
                Divider().background(Color.white.opacity(0.08))
                Toggle(isOn: Binding(get: { client.state?.settings?.autoPlacePairing ?? true }, set: { v in
                    Task { await client.applySettings(["autoPlacePairing": v]) }
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tự động đặt pairing file").font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.text)
                        Text("Tự gửi pairing file vào SideStore, LiveContainer, StikDebug… và Hoshino Mobile.")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Palette.accent)
                Text("Chạy nền: bật \"Chạy nền khi đóng cửa sổ\" và \"Tự khởi động cùng Windows\" trong ứng dụng máy tính — khi đó máy tính vẫn tự làm mới dù cửa sổ đã đóng.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: - Pairing

    private var pairingCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Pairing file", systemImage: "link")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                let hasFile: Bool = client.pairingFilePresent()
                HStack(spacing: 6) {
                    Image(systemName: hasFile ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(hasFile ? Palette.mint : Palette.amber)
                    Text(hasFile ? "Hoshino Mobile đã có PairingFile.plist trong Documents." : "Chưa có PairingFile.plist trong Documents của app này.")
                        .font(.system(size: 12.5))
                        .foregroundColor(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                pairingAppsList
                HStack(spacing: 8) {
                    PillButton(title: "Đặt pairing file", icon: "paperplane.fill", compact: true, action: {
                        Task {
                            if await client.placePairing() {
                                Haptics.success()
                                client.toast("Đã đặt pairing file cho các ứng dụng trên iPhone.", kind: "success")
                            }
                        }
                    })
                    PillButton(title: "Gửi cấu hình về app này", icon: "arrow.down.doc.fill", filled: false, compact: true, action: {
                        Task {
                            if await client.provisionMobile() {
                                Haptics.success()
                                client.toast("Máy tính đã gửi pairing + cấu hình. Bấm \"Đọc cấu hình từ máy tính\".", kind: "success")
                            }
                        }
                    })
                }
            }
        }
    }

    @ViewBuilder
    private var pairingAppsList: some View {
        let apps: [PairingAppState] = client.state?.pairingApps ?? []
        if apps.isEmpty {
            Text("Chưa phát hiện SideStore / LiveContainer / StikDebug trên iPhone.")
                .font(.system(size: 12.5))
                .foregroundColor(Palette.muted)
        } else {
            VStack(spacing: 6) {
                ForEach(apps) { a in
                    pairingRow(a)
                }
            }
        }
    }

    private func pairingRow(_ a: PairingAppState) -> some View {
        let placed: Bool? = a.placed
        let label: String
        let color: Color
        if placed == true {
            label = "Đã có pairing"
            color = Palette.mint
        } else if placed == false {
            label = "Chưa có"
            color = Palette.amber
        } else {
            label = "Chưa kiểm tra"
            color = Palette.muted
        }
        return HStack {
            Text(a.name)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(Palette.text)
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(color)
                .lineLimit(1)
        }
        .padding(.vertical, 3)
    }

    private var aboutCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Hoshino Mobile 1.1", systemImage: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Giao diện Liquid Glass cho iPhone XS (iOS 18). Hoạt động cùng Hoshino Sideload trên máy tính: ký & cài IPA bằng Apple ID của bạn, làm mới trước khi hết hạn 7 ngày, nguồn ứng dụng AltStore/SideStore, pairing file tự động, nhiều team, tắt/bật lại ứng dụng có bản sao lưu IPA và LiveContainer cho cài IPA không cần Apple ID.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Lõi ký/cài: isideload (MIT) + idevice (MIT). Không liên kết với Apple.")
                    .font(.system(size: 11.5))
                    .foregroundColor(Palette.muted)
            }
        }
    }
}
