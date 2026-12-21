import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var appeared = false
    @State private var vpnFileUrl: URL?
    @Environment(\.pageActive) private var pageActive

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                localCard
                    .staggered(appeared, index: 0)
                connectionCard
                    .staggered(appeared, index: 1)
                if !client.localMode {
                    selfRefreshCard
                        .staggered(appeared, index: 2)
                    liveContainerCertCard
                        .staggered(appeared, index: 2)
                }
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
            prepareVpnFile()
        }
        .onChange(of: pageActive) { active in
            if active && !appeared {
                withAnimation(Motion.gentle) { appeared = true }
            }
            if active { prepareVpnFile() }
        }
        .onChange(of: client.localVpnConfig) { _ in prepareVpnFile() }
    }

    // MARK: - On-device mode

    private var localCard: some View {
        GlassCard(padding: 16, tint: Palette.accent) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Label("Chế độ trên iPhone", systemImage: "iphone.gen3.radiowaves.left.and.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Palette.text)
                    Spacer(minLength: 4)
                    Chip(text: client.localMode ? (client.localOnDevice ? "Đang chạy" : "Chưa sẵn sàng") : "Tắt",
                         color: client.localMode && client.localOnDevice ? Palette.mint : Palette.amber,
                         bg: (client.localMode && client.localOnDevice ? Palette.mint : Palette.amber).opacity(0.16))
                }
                Text("Toàn bộ việc ký & cài IPA chạy ngay trong app này (lõi Rust nhúng sẵn) — không cần LiveContainer, SideStore hay máy tính. Chỉ lần đầu cần máy tính gửi pairing file + cấu hình; sau đó iPhone tự làm mọi thứ.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                statusRow(icon: "doc.badge.gearshape", ok: client.pairingFilePresent(),
                          text: client.pairingFilePresent() ? "Đã có pairing file trong Documents." : "Chưa có pairing file — cần máy tính gửi một lần.")
                statusRow(icon: "lock.shield", ok: client.localVpnRunning,
                          text: client.localVpnRunning ? "VPN loopback nội bộ đang lắng nghe 127.0.0.1:51820." : "VPN loopback chưa chạy.")
                statusRow(icon: "link", ok: client.localMode && client.state?.device?.trusted == true,
                          text: client.state?.device?.trusted == true
                            ? "Tunnel tới thiết bị hoạt động (\(client.state?.device?.model ?? "") iOS \(client.state?.device?.ios ?? ""))."
                            : "Tunnel chưa thông — hãy bật VPN loopback bên dưới.")
                if let msg = client.lastError, client.localMode, !client.connected, !msg.isEmpty {
                    Text(msg).font(.system(size: 12)).foregroundColor(Palette.red).fixedSize(horizontal: false, vertical: true)
                }
                Toggle(isOn: Binding(get: { client.preferLocal }, set: { v in
                    client.preferLocal = v
                    client.connect(announce: false)
                })) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ưu tiên chạy trên iPhone").font(.system(size: 14, weight: .semibold)).foregroundColor(Palette.text)
                        Text("Khi có pairing file, app luôn dùng lõi nhúng trên iPhone thay vì kết nối máy tính.")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Palette.accent)
                vpnSection
                HStack(spacing: 8) {
                    PillButton(title: "Kiểm tra lại kết nối", icon: "arrow.clockwise", compact: true, action: {
                        Task {
                            if client.localMode { await client.refreshLocal() }
                            else { client.connect(announce: false) }
                            client.toast(client.state?.device?.trusted == true ? "Tunnel đã thông." : "Chưa thông tunnel — kiểm tra VPN loopback đã bật chưa.", kind: client.state?.device?.trusted == true ? "success" : "warn")
                        }
                    })
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func statusRow(icon: String, ok: Bool, text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: ok ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundColor(ok ? Palette.mint : Palette.amber)
                .padding(.top, 1)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundColor(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    private var vpnSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider().background(Color.white.opacity(0.08))
            Text("VPN loopback (bắt buộc để nói chuyện với chính iPhone)")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(Palette.text)
            Text("iOS không cho app tự cài VPN. Hãy cài một app WireGuard (WireGuard, LocalDevVPN…), nhập cấu hình bên dưới rồi bật tunnel. Hoshino Mobile đã mở sẵn đầu nhận 127.0.0.1:51820 để bắc cầu về dịch vụ của máy.")
                .font(.system(size: 12))
                .foregroundColor(Palette.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !client.localVpnConfig.isEmpty {
                ScrollView {
                    Text(client.localVpnConfig)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(Palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 132)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.32)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                HStack(spacing: 8) {
                    PillButton(title: "Sao chép cấu hình", icon: "doc.on.doc", compact: true, action: {
                        UIPasteboard.general.string = client.localVpnConfig
                        Haptics.success()
                        client.toast("Đã sao chép cấu hình WireGuard.", kind: "success")
                    })
                    if let url = vpnFileUrl {
                        ShareLink(item: url) {
                            Label("Lưu / mở bằng app VPN", systemImage: "square.and.arrow.up")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Palette.text)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Capsule().fill(Color.white.opacity(0.10)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
                        }
                    }
                }
            } else {
                Text("Cấu hình VPN sẽ hiện khi bộ xử lý trên iPhone khởi động (cần pairing file).")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
            }
        }
    }

    private func prepareVpnFile() {
        let cfg = client.localVpnConfig
        guard !cfg.isEmpty else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = docs.appendingPathComponent("hoshino-vpn.conf")
        if let data = cfg.data(using: .utf8) {
            try? data.write(to: url, options: .atomic)
            vpnFileUrl = url
        }
    }

    // MARK: - PC connection (first-run provisioning)

    private var connectionCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label(client.localMode ? "Máy tính (chỉ cần lần đầu)" : "Kết nối máy tính", systemImage: "wifi")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                HStack(spacing: 8) {
                    Circle().fill(client.connected ? Palette.mint : Palette.muted).frame(width: 8, height: 8)
                    Text(connectionText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    if let e = client.lastError, !client.connected, !client.localMode {
                        Text(e).font(.system(size: 12)).foregroundColor(Palette.red).lineLimit(1)
                    }
                }
                HStack(spacing: 8) {
                    GlassField(placeholder: "http://192.168.1.5:8765", text: $client.serverUrl, keyboard: .URL)
                    GlassField(placeholder: "Mã kết nối", text: $client.token).frame(width: 108)
                }
                HStack(spacing: 8) {
                    PillButton(title: "Kết nối", icon: "link", compact: true, action: {
                        if client.preferLocal && client.hasLocalPairing {
                            client.toast("Đang ưu tiên chế độ trên iPhone. Tắt \"Ưu tiên chạy trên iPhone\" nếu muốn dùng máy tính.", kind: "info")
                        }
                        client.connect()
                    })
                    PillButton(title: "Đọc cấu hình từ máy tính", icon: "doc.badge.arrow.up", filled: false, compact: true, action: readConfigAndConnect)
                }
                Text(client.localMode
                     ? "Chỉ dùng để lấy pairing file + phiên đăng nhập từ máy tính trong lần đầu. Sau đó có thể tắt máy tính; app tự chạy trên iPhone."
                     : "Máy tính và iPhone cần cùng mạng Wi-Fi. Địa chỉ + mã kết nối hiển thị trong Cài đặt của Hoshino Sideload trên máy tính.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var connectionText: String {
        if client.localMode { return client.localOnDevice ? "Đang chạy trên iPhone (không cần máy tính)" : "Chế độ trên iPhone chưa sẵn sàng" }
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
                        Text(client.localMode
                             ? "Khi app đang mở và một ứng dụng còn dưới 24 giờ là hết hạn, Hoshino tự ký lại & cài đặt ngay trên iPhone."
                             : "Khi còn dưới 24 giờ là hết hạn và iPhone đang kết nối, máy tính tự ký lại & cài đặt.")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(Palette.accent)
                if !client.localMode {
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
    }

    // MARK: - Pairing / provisioning

    private var pairingCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label(client.localMode ? "Cấu hình từ máy tính (lần đầu)" : "Pairing file", systemImage: "link")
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
                if client.localMode {
                    Text("Trên máy tính (kết nối Wi-Fi một lần): Pairing file → \"Gửi pairing + cấu hình cho Hoshino Mobile\". Máy tính sẽ gửi pairing file, cấu hình và cả phiên đăng nhập/chứng chỉ sang iPhone. Sau đó app tự chạy trên iPhone — không cần máy tính nữa.")
                        .font(.system(size: 12))
                        .foregroundColor(Palette.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        PillButton(title: "Gửi cấu hình về app này", icon: "arrow.down.doc.fill", compact: true, action: {
                            Task {
                                if await client.provisionMobile() {
                                    Haptics.success()
                                    client.toast("Máy tính đã gửi pairing + cấu hình. Đang khởi động lại bộ xử lý…", kind: "success")
                                    client.connect(announce: false)
                                }
                            }
                        })
                        Spacer(minLength: 0)
                    }
                } else {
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
                Label("Hoshino Mobile 1.4.2", systemImage: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Giao diện Liquid Glass cho iPhone XS (iOS 18). Chế độ trên iPhone nhúng sẵn lõi ký Rust (isideload + idevice): đăng nhập Apple ID & 2FA, Anisette, tạo App ID / chứng chỉ / profile, ký & cài IPA, làm mới, tắt/bật lại có bản sao lưu, nguồn AltStore/SideStore — tất cả ngay trên iPhone, không cần LiveContainer, SideStore hay máy tính. Vẫn có thể kết nối Hoshino Sideload trên máy tính khi cần.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Lõi ký/cài: isideload (MIT) + idevice (MIT) + boringtun (BSD-3). Không liên kết với Apple.")
                    .font(.system(size: 11.5))
                    .foregroundColor(Palette.muted)
            }
        }
    }
}
