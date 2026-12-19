import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var refreshTick = 0

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                connectionCard
                refreshCard
                pairingCard
                aboutCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 120)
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
                    Text(client.connected ? "Đã kết nối" : (client.connecting ? "Đang kết nối…" : "Chưa kết nối"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Palette.text)
                    if let e = client.lastError, !client.connected {
                        Text(e).font(.system(size: 12)).foregroundColor(Palette.red).lineLimit(2)
                    }
                }
                HStack(spacing: 8) {
                    GlassField(placeholder: "http://192.168.1.5:8765", text: $client.serverUrl, keyboard: .URL)
                    GlassField(placeholder: "Mã kết nối", text: $client.token).frame(width: 116)
                }
                HStack(spacing: 8) {
                    PillButton(title: "Kết nối", icon: "link", action: { client.connect() })
                    PillButton(title: "Đọc cấu hình từ máy tính", icon: "doc.badge.arrow.up", filled: false, action: {
                        if client.loadConfigFromDocuments() {
                            client.connect()
                            client.toast("Đã đọc cấu hình và kết nối.", kind: "success")
                        } else {
                            client.toast("Không thấy hoshino-bridge.json. Trên máy tính: Pairing file → \"Gửi pairing + cấu hình cho Hoshino Mobile\".", kind: "warn")
                        }
                    })
                }
                Text("Máy tính và iPhone cần cùng mạng Wi-Fi. Địa chỉ + mã kết nối hiển thị trong Cài đặt của Hoshino Sideload trên máy tính. Nếu không kết nối được, hãy cho phép ứng dụng qua Windows Firewall.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
            }
        }
    }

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
                    }
                }
                .tint(Palette.accent)
                Text("Chạy nền: bật \"Chạy nền khi đóng cửa sổ\" và \"Tự khởi động cùng Windows\" trong ứng dụng máy tính — khi đó máy tính vẫn tự làm mới dù cửa sổ đã đóng.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
            }
        }
    }

    private var pairingCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Pairing file", systemImage: "link")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                let hasFile = client.pairingFilePresent()
                HStack(spacing: 6) {
                    Image(systemName: hasFile ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundColor(hasFile ? Palette.mint : Palette.amber)
                    Text(hasFile ? "Hoshino Mobile đã có PairingFile.plist trong Documents." : "Chưa có PairingFile.plist trong Documents của app này.")
                        .font(.system(size: 12.5))
                        .foregroundColor(Palette.secondary)
                }
                let apps = client.state?.pairingApps ?? []
                if apps.isEmpty {
                    Text("Chưa phát hiện SideStore / LiveContainer / StikDebug trên iPhone.")
                        .font(.system(size: 12.5))
                        .foregroundColor(Palette.muted)
                } else {
                    ForEach(apps) { a in
                        HStack {
                            Text(a.name).font(.system(size: 13.5, weight: .semibold)).foregroundColor(Palette.text)
                            Spacer()
                            Text(a.placed == true ? "Đã có pairing" : (a.placed == false ? "Chưa có" : "Chưa kiểm tra"))
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(a.placed == true ? Palette.mint : (a.placed == false ? Palette.amber : Palette.muted))
                        }
                        .padding(.vertical, 4)
                    }
                }
                HStack(spacing: 8) {
                    PillButton(title: "Đặt pairing file", icon: "paperplane.fill", action: {
                        Task {
                            if await client.placePairing() {
                                client.toast("Đã đặt pairing file cho các ứng dụng trên iPhone.", kind: "success")
                            }
                        }
                    })
                    PillButton(title: "Gửi cấu hình về app này", icon: "arrow.down.doc.fill", filled: false, action: {
                        Task {
                            if await client.provisionMobile() {
                                client.toast("Máy tính đã gửi pairing + cấu hình. Bấm \"Đọc cấu hình từ máy tính\".", kind: "success")
                            }
                        }
                    })
                }
            }
        }
    }

    private var aboutCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Hoshino Mobile 1.0", systemImage: "sparkles")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Giao diện Liquid Glass cho iPhone XS (iOS 18). Hoạt động cùng Hoshino Sideload trên máy tính: ký & cài IPA bằng Apple ID của bạn, làm mới trước khi hết hạn 7 ngày, nguồn ứng dụng AltStore/SideStore, pairing file tự động, nhiều team và LiveContainer cho cài IPA không cần Apple ID.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.secondary)
                Text("Lõi ký/cài: isideload (MIT) + idevice (MIT). Không liên kết với Apple.")
                    .font(.system(size: 11.5))
                    .foregroundColor(Palette.muted)
            }
        }
    }
}
