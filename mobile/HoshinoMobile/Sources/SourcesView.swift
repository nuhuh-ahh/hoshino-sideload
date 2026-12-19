import SwiftUI

struct SourcesView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var urlText = ""
    @State private var appeared = false
    @Environment(\.pageActive) private var pageActive

    private var sources: [SourceState] { client.state?.sources ?? [] }
    private var apps: [SourceAppState] { client.state?.sourceApps ?? [] }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 12) {
                addCard
                if !sources.isEmpty {
                    chipsRow
                }
                if apps.isEmpty {
                    EmptyStateCard(icon: "globe",
                                   title: "Chưa có ứng dụng từ nguồn",
                                   message: "Thêm URL JSON của nguồn AltStore/SideStore ở trên — ví dụ https://apps.sidestore.io/")
                        .staggered(appeared, index: 0)
                } else {
                    ForEach(Array(apps.enumerated()), id: \.offset) { pair in
                        SourceAppRow(app: pair.element, onInstall: {
                            Task { await client.sourceInstall(pair.element) }
                        })
                        .staggered(appeared, index: pair.offset)
                    }
                }
                if client.state?.installing == true {
                    InstallProgressCard()
                }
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

    private var addCard: some View {
        GlassCard(padding: 12, radius: 24) {
            HStack(spacing: 8) {
                GlassField(placeholder: "https://apps.sidestore.io/", text: $urlText, keyboard: .URL)
                PillButton(title: "Thêm", icon: "plus", action: addSource)
            }
        }
    }

    private var chipsRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sources) { s in
                    sourceChip(s)
                }
                PillButton(title: "Tải lại", icon: "arrow.clockwise", filled: false, compact: true, action: {
                    Task { await client.sourceRefresh() }
                })
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    private func sourceChip(_ s: SourceState) -> some View {
        let failed: Bool = s.error != nil
        let countText: String = failed ? "Lỗi" : "\(s.appCount ?? 0) app"
        return HStack(spacing: 6) {
            Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark.seal.fill")
                .font(.system(size: 10, weight: .bold))
                .foregroundColor(failed ? Palette.red : Palette.mint)
            Text(s.name ?? s.url)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Palette.text)
                .lineLimit(1)
            Text(countText)
                .font(.system(size: 11))
                .foregroundColor(failed ? Palette.red : Palette.muted)
            Button {
                Haptics.tap()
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
        .overlay(Capsule().fill(Color.white.opacity(0.05)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
    }

    private func addSource() {
        let url = urlText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return }
        Task {
            if await client.sourceAdd(url) {
                urlText = ""
                Haptics.success()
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
                PillButton(title: "Cài", icon: "arrow.down.circle.fill", compact: true, action: onInstall)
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
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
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
