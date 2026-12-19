import SwiftUI
import UIKit

struct InstallView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var pcPath = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                pcInstallCard
                if client.state?.installing == true {
                    InstallProgressCard()
                }
                if let done = client.installDone {
                    GlassCard(padding: 14, radius: 22) {
                        HStack(spacing: 10) {
                            Image(systemName: done.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundColor(done.ok ? Palette.mint : Palette.red)
                            Text(done.message)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(Palette.text)
                                .lineLimit(3)
                        }
                    }
                }
                sideStoreCard
                liveContainerCard
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
    }

    private var pcInstallCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("Cài Hoshino IPA từ máy tính", systemImage: "desktopcomputer")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Nhập đường dẫn file .ipa trên máy tính đang chạy Hoshino Sideload. Ứng dụng sẽ được ký bằng Apple ID của bạn rồi cài qua cáp USB.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                GlassField(placeholder: "C:\\Users\\...\\App.ipa", text: $pcPath)
                HStack {
                    PillButton(title: "Ký & Cài lên iPhone", icon: "signature",
                               disabled: pcPath.trimmingCharacters(in: .whitespaces).isEmpty || client.state?.installing == true,
                               action: {
                                   let path = pcPath.trimmingCharacters(in: .whitespaces)
                                   Task { await client.installPcPath(path) }
                               })
                    Spacer()
                }
            }
        }
    }

    private var sideStoreCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("SideStore & LiveContainer", systemImage: "shippingbox.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Máy tính sẽ tải bản mới nhất từ GitHub rồi ký & cài. SideStore tự làm mới ứng dụng trên máy; LiveContainer cho phép cài IPA không cần Apple ID và chạy nhiều phiên bản.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                HStack(spacing: 8) {
                    PillButton(title: "SideStore", icon: "arrow.down.circle", filled: false, action: {
                        Task { await client.quickInstall("sidestore") }
                    })
                    PillButton(title: "LiveContainer", icon: "square.stack.3d.up", filled: false, action: {
                        Task { await client.quickInstall("livecontainer_only") }
                    })
                }
                PillButton(title: "Cài SideStore + LiveContainer", icon: "square.stack.3d.up.fill", action: {
                    Task { await client.quickInstall("livecontainer") }
                })
                HStack(spacing: 6) {
                    statusChip("SideStore", installed: client.state?.sideStoreInstalled == true)
                    statusChip("LiveContainer", installed: client.state?.liveContainerInstalled == true)
                }
            }
        }
    }

    private var liveContainerCard: some View {
        GlassCard(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Label("LiveContainer — cài IPA không cần Apple ID", systemImage: "sparkles")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Palette.text)
                Text("Sau khi cài LiveContainer:\n• Mở LiveContainer → tab Ứng dụng → dấu + để cài file .ipa ngay trong app, không cần Apple ID.\n• Chạm giữ một ứng dụng → Nhân bản (Clone) để chạy nhiều phiên bản song song.\n• Cài đặt riêng giống LiveContainer: JIT, biểu tượng, tên hiển thị, cách ly dữ liệu, biểu tượng màn hình chính…")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .lineSpacing(2)
                HStack(spacing: 8) {
                    PillButton(title: "Mở LiveContainer", icon: "play.fill", action: openLiveContainer)
                    if client.state?.liveContainerInstalled != true {
                        PillButton(title: "Cài LiveContainer", icon: "arrow.down.circle", filled: false, action: {
                            Task { await client.quickInstall("livecontainer_only") }
                        })
                    }
                }
            }
        }
    }

    private func statusChip(_ name: String, installed: Bool) -> some View {
        Chip(text: installed ? "\(name): đã cài" : "\(name): chưa cài",
             color: installed ? Palette.mint : Palette.muted,
             bg: (installed ? Palette.mint : Color.white).opacity(installed ? 0.16 : 0.08))
    }

    private func openLiveContainer() {
        guard let url = URL(string: "livecontainer://") else { return }
        UIApplication.shared.open(url, options: [:]) { ok in
            if !ok {
                Task { @MainActor in
                    client.toast("Không mở được LiveContainer. Hãy mở từ màn hình chính (cần cài LiveContainer trước).", kind: "warn")
                }
            }
        }
    }
}
