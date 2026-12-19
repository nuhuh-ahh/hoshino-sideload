import SwiftUI
import UIKit

struct InstallView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var pcPath = ""
    @State private var appeared = false
    @Environment(\.pageActive) private var pageActive

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                pcInstallCard
                    .staggered(appeared, index: 0)
                if client.state?.installing == true {
                    InstallProgressCard()
                }
                if let done = client.installDone {
                    doneCard(done)
                }
                sideStoreCard
                    .staggered(appeared, index: 1)
                liveContainerCard
                    .staggered(appeared, index: 2)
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

    private func doneCard(_ done: InstallDoneInfo) -> some View {
        GlassCard(padding: 14, radius: 22, tint: done.ok ? Palette.mint : Palette.red) {
            HStack(spacing: 10) {
                Image(systemName: done.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundColor(done.ok ? Palette.mint : Palette.red)
                    .symbolBounce(done.ok)
                Text(done.message)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Palette.text)
                    .lineLimit(3)
                Spacer(minLength: 0)
            }
        }
        .transition(.opacity.combined(with: .move(edge: .top)))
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
                    .fixedSize(horizontal: false, vertical: true)
                GlassField(placeholder: "C:\\Users\\...\\App.ipa", text: $pcPath)
                PillButton(title: "Ký & Cài lên iPhone",
                           icon: "signature",
                           disabled: pcPath.trimmingCharacters(in: .whitespaces).isEmpty || client.state?.installing == true,
                           fullWidth: true,
                           action: {
                               let path = pcPath.trimmingCharacters(in: .whitespaces)
                               Task { await client.installPcPath(path) }
                           })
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
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PillButton(title: "SideStore", icon: "arrow.down.circle", filled: false, fullWidth: true, compact: true, action: {
                        Task { await client.quickInstall("sidestore") }
                    })
                    PillButton(title: "LiveContainer", icon: "square.stack.3d.up", filled: false, fullWidth: true, compact: true, action: {
                        Task { await client.quickInstall("livecontainer_only") }
                    })
                }
                PillButton(title: "Cài SideStore + LiveContainer", icon: "square.stack.3d.up.fill", fullWidth: true, action: {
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
                    .lineLimit(2)
                Text("Sau khi cài LiveContainer:\n• Mở LiveContainer → tab Ứng dụng → dấu + để cài file .ipa ngay trong app, không cần Apple ID.\n• Chạm giữ một ứng dụng → Nhân bản (Clone) để chạy nhiều phiên bản song song.\n• Cài đặt riêng giống LiveContainer: JIT, biểu tượng, tên hiển thị, cách ly dữ liệu, biểu tượng màn hình chính…")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    PillButton(title: "Mở LiveContainer", icon: "play.fill", compact: true, action: openLiveContainer)
                    if client.state?.liveContainerInstalled != true {
                        PillButton(title: "Cài LiveContainer", icon: "arrow.down.circle", filled: false, compact: true, action: {
                            Task { await client.quickInstall("livecontainer_only") }
                        })
                    }
                }
            }
        }
    }

    private func statusChip(_ name: String, installed: Bool) -> some View {
        let text: String = installed ? "\(name): đã cài" : "\(name): chưa cài"
        let color: Color = installed ? Palette.mint : Palette.muted
        let bg: Color = (installed ? Palette.mint : Color.white).opacity(installed ? 0.16 : 0.08)
        return Chip(text: text, color: color, bg: bg)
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
