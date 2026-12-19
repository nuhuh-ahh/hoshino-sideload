import SwiftUI

struct SourcesView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var urlText = ""

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                GlassCard(padding: 12, radius: 22) {
                    HStack(spacing: 8) {
                        GlassField(placeholder: "https://apps.sidestore.io/", text: $urlText, keyboard: .URL)
                        PillButton(title: "Thêm", icon: "plus", action: addSource)
                    }
                }
                let sources = client.state?.sources ?? []
                if !sources.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(sources) { s in
                                HStack(spacing: 6) {
                                    Text(s.name ?? s.url)
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundColor(Palette.text)
                                        .lineLimit(1)
                                    Text(s.error != nil ? "Lỗi" : "\(s.appCount ?? 0) app")
                                        .font(.system(size: 11))
                                        .foregroundColor(s.error != nil ? Palette.red : Palette.muted)
                                    Button {
                                        Task { await client.sourceRemove(s.url) }
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 13))
                                            .foregroundColor(Palette.muted)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(Capsule().fill(.ultraThinMaterial))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
                            }
                            PillButton(title: "Tải lại", icon: "arrow.clockwise", filled: false, action: {
                                Task { await client.sourceRefresh() }
                            })
                        }
                        .padding(.horizontal, 2)
                        .padding(.vertical, 2)
                    }
                }
                let apps = client.state?.sourceApps ?? []
                if apps.isEmpty {
                    emptyCard
                } else {
                    ForEach(apps) { app in
                        SourceAppRow(app: app, onInstall: { Task { await client.sourceInstall(app) } })
                    }
                }
                if client.state?.installing == true {
                    InstallProgressCard()
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 120)
        }
    }

    private var emptyCard: some View {
        GlassCard(padding: 24) {
            VStack(spacing: 10) {
                ZStack {
                    Circle().fill(Palette.accent.opacity(0.18)).frame(width: 68, height: 68)
                    Image(systemName: "globe").font(.system(size: 28)).foregroundColor(Palette.accent)
                }
                Text("Chưa có ứng dụng từ nguồn").font(.system(size: 16, weight: .semibold)).foregroundColor(Palette.text)
                Text("Thêm URL JSON của nguồn AltStore/SideStore ở trên — ví dụ https://apps.sidestore.io/")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func addSource() {
        let url = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        Task {
            if await client.sourceAdd(url) {
                urlText = ""
                client.toast("Đã thêm nguồn.", kind: "success")
            }
        }
    }
}

struct SourceAppRow: View {
    let app: SourceAppState
    let onInstall: () -> Void

    var body: some View {
        GlassCard(padding: 14, radius: 24) {
            HStack(spacing: 12) {
                iconView
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    Text(developerLine)
                        .font(.system(size: 12))
                        .foregroundColor(Palette.secondary)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Chip(text: "v" + (app.version ?? "?"))
                        if let s = app.size, s > 0 { Chip(text: formatSize(s)) }
                        if let os = app.minOs, !os.isEmpty { Chip(text: "iOS \(os)+") }
                    }
                }
                Spacer(minLength: 4)
                PillButton(title: "Cài", icon: "arrow.down.circle.fill", action: onInstall)
            }
        }
    }

    private var developerLine: String {
        let dev = app.developer ?? ""
        let src = app.sourceName ?? ""
        if dev.isEmpty { return src }
        if src.isEmpty { return dev }
        return dev + " · " + src
    }

    @ViewBuilder
    private var iconView: some View {
        if let iconUrl = app.iconUrl, let url = URL(string: iconUrl) {
            AsyncImage(url: url) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    fallbackIcon
                }
            }
            .frame(width: 50, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
        } else {
            fallbackIcon
        }
    }

    private var fallbackIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LinearGradient(colors: [Palette.accent, Palette.accent2], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text(String(app.name.prefix(1)).uppercased())
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundColor(.white)
        }
        .frame(width: 50, height: 50)
    }
}
