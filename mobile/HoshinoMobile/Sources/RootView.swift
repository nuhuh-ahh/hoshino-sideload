import SwiftUI
import UIKit

enum Tab: String, CaseIterable, Identifiable {
    case apps, sources, install, account, settings
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apps: return "Ứng dụng"
        case .sources: return "Nguồn"
        case .install: return "Cài IPA"
        case .account: return "Tài khoản"
        case .settings: return "Cài đặt"
        }
    }

    var icon: String {
        switch self {
        case .apps: return "square.stack.3d.up.fill"
        case .sources: return "globe"
        case .install: return "arrow.down.app.fill"
        case .account: return "person.crop.circle.fill"
        case .settings: return "gearshape.fill"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var client: BridgeClient
    @State private var tab: Tab = .apps
    @State private var bannerDismissed = false
    @Namespace private var tabNs

    var body: some View {
        ZStack {
            LiquidBackground()
            VStack(spacing: 0) {
                HeaderBar(tab: tab)
                pageContainer
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bottomOverlay
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .preferredColorScheme(.dark)
        .sheet(item: $client.pendingTfa) { req in
            TwoFactorSheet(params: req.params).environmentObject(client)
        }
        .sheet(item: $client.pendingMaxCerts) { req in
            MaxCertsSheet(certs: req.certs).environmentObject(client)
        }
        .onAppear {
            _ = client.loadConfigFromDocuments()
            client.localHasPairing = LocalCore.shared.hasPairingFile
            if client.isConfigured || client.hasLocalPairing {
                client.connect(announce: false)
            }
        }
    }

    /// All five pages stay alive in one ZStack: switching only animates opacity +
    /// a small horizontal parallax offset, so no view tree is rebuilt, scroll
    /// positions are kept and back-and-forth switching is instant and smooth.
    private var pageContainer: some View {
        ZStack {
            pageLayer(.apps) { AppsView() }
            pageLayer(.sources) { SourcesView() }
            pageLayer(.install) { InstallView() }
            pageLayer(.account) { AccountView() }
            pageLayer(.settings) { SettingsView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay(alignment: .top) { topFade }
        .overlay(alignment: .bottom) { bottomFade }
    }

    @ViewBuilder
    private func pageLayer<Content: View>(_ t: Tab, @ViewBuilder content: () -> Content) -> some View {
        let sel: Bool = tab == t
        let delta: CGFloat = pageOffset(for: t)
        content()
            .environment(\.pageActive, sel)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(sel ? 1 : 0)
            .scaleEffect(sel ? 1 : 0.972, anchor: .center)
            .offset(x: delta)
            .allowsHitTesting(sel)
            .accessibilityHidden(!sel)
            .zIndex(sel ? 1 : 0)
            .animation(Motion.page, value: tab)
    }

    private func pageOffset(for t: Tab) -> CGFloat {
        if t == tab { return 0 }
        let cur: Int = Tab.allCases.firstIndex(of: tab) ?? 0
        let mine: Int = Tab.allCases.firstIndex(of: t) ?? 0
        return mine < cur ? -32 : 32
    }

    private var topFade: some View {
        LinearGradient(colors: [Palette.bg.opacity(0.85), Palette.bg.opacity(0)], startPoint: .top, endPoint: .bottom)
            .frame(height: 14)
            .allowsHitTesting(false)
    }

    private var bottomFade: some View {
        LinearGradient(colors: [Palette.bg.opacity(0), Palette.bg.opacity(0.92)], startPoint: .top, endPoint: .bottom)
            .frame(height: 118)
            .allowsHitTesting(false)
    }

    private var bottomOverlay: some View {
        VStack(spacing: 8) {
            Spacer(minLength: 0)
            if !client.connected && tab != .settings && !bannerDismissed {
                ConnectionBanner(onSettings: { go(.settings) }, onClose: { dismissBanner() })
                    .padding(.horizontal, 14)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            ToastStack()
                .padding(.horizontal, 18)
            GlassTabBar(selected: $tab, ns: tabNs)
                .padding(.horizontal, 14)
                .padding(.top, 2)
        }
        .padding(.bottom, 2)
        .animation(Motion.spring, value: client.connected)
        .animation(Motion.snappy, value: bannerDismissed)
    }

    private func go(_ target: Tab) {
        guard tab != target else { return }
        Haptics.select()
        withAnimation(Motion.page) { tab = target }
    }

    private func dismissBanner() {
        Haptics.tap()
        withAnimation(Motion.snappy) { bannerDismissed = true }
    }
}

struct HeaderBar: View {
    let tab: Tab

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundColor(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                    .animation(Motion.snappy, value: tab)
                Text(subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .contentTransition(.opacity)
                    .animation(Motion.snappy, value: tab)
            }
            Spacer(minLength: 6)
            DevicePill()
        }
        .padding(.horizontal, 18)
        .padding(.top, 4)
        .padding(.bottom, 10)
    }

    private var title: String { tab == .apps ? "Hoshino" : tab.title }

    private var subtitle: String {
        switch tab {
        case .apps: return "Liquid Glass · quản lý & làm mới ứng dụng"
        case .sources: return "Nguồn AltStore / SideStore"
        case .install: return "Cài IPA, SideStore & LiveContainer"
        case .account: return "Apple ID, team & Anisette"
        case .settings: return "Pairing file, làm mới tự động & kết nối"
        }
    }
}

struct DevicePill: View {
    @EnvironmentObject var client: BridgeClient

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(dotColor)
                .frame(width: 7, height: 7)
                .shadow(color: dotColor.opacity(0.75), radius: 4, x: 0, y: 0)
            pillText
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.18), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
        )
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.42), Color.white.opacity(0.10)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.28), radius: 8, x: 0, y: 4)
        .animation(Motion.snappy, value: client.connected)
    }

    private var dotColor: Color {
        if client.connected { return Palette.mint }
        return Palette.muted
    }

    @ViewBuilder
    private var pillText: some View {
        if let d = client.state?.device {
            Text(d.name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Palette.text)
                .lineLimit(1)
            if let b = d.battery, b >= 0 {
                Text("\(b)%")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(b <= 20 ? Palette.red : Palette.mint)
                    .numericTransition()
            }
        } else {
            Text(client.connected ? "Chưa có máy" : "Chưa kết nối")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Palette.secondary)
                .lineLimit(1)
        }
    }
}

struct GlassTabBar: View {
    @Binding var selected: Tab
    var ns: Namespace.ID

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases) { t in
                tabButton(t)
            }
        }
        .padding(5)
        .background(barBackground)
    }

    private func tabButton(_ t: Tab) -> some View {
        let isSel: Bool = selected == t
        return Button {
            if selected != t {
                Haptics.select()
                withAnimation(Motion.page) { selected = t }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: t.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .scaleEffect(isSel ? 1.08 : 1)
                    .symbolBounce(isSel)
                Text(t.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .opacity(isSel ? 1 : 0.80)
            }
            .foregroundColor(isSel ? Palette.text : Palette.secondary)
            .scaleEffect(isSel ? 1 : 0.96)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selectedPill(isSel: isSel))
            .contentShape(Rectangle())
            .animation(Motion.snappy, value: isSel)
        }
        .buttonStyle(PressableStyle(scale: 0.92))
    }

    @ViewBuilder
    private func selectedPill(isSel: Bool) -> some View {
        ZStack {
            if isSel {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.34), Color.white.opacity(0.07)], startPoint: .top, endPoint: .bottom)))
                    .overlay(Capsule().fill(LinearGradient(colors: [Palette.accent.opacity(0.26), Color.clear], startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.7), Color.white.opacity(0.14)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: Palette.accent.opacity(0.42), radius: 12, x: 0, y: 4)
                    .shadow(color: Color.black.opacity(0.25), radius: 6, x: 0, y: 3)
                    .matchedGeometryEffect(id: "tabPill", in: ns)
            }
        }
    }

    private var barBackground: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.02), Color.black.opacity(0.10)], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.08), Color.white.opacity(0.22)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .overlay(Capsule().inset(by: 1.2).strokeBorder(Color.white.opacity(0.06), lineWidth: 0.6))
            .shadow(color: Color.black.opacity(0.55), radius: 24, x: 0, y: 12)
            .shadow(color: Palette.accent.opacity(0.14), radius: 18, x: 0, y: 6)
    }
}

struct ConnectionBanner: View {
    @EnvironmentObject var client: BridgeClient
    var onSettings: () -> Void
    var onClose: () -> Void

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(Palette.amber)
            VStack(alignment: .leading, spacing: 1) {
                Text(bannerTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Palette.text)
                    .lineLimit(1)
                if let e = client.lastError {
                    Text(e)
                        .font(.system(size: 11))
                        .foregroundColor(Palette.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            Button {
                Haptics.tap()
                onSettings()
            } label: {
                Text("Cài đặt")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(hex: "#081020"))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(LinearGradient(colors: [Palette.accent, Palette.accent.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.45), Color.clear], startPoint: .top, endPoint: .center)))
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.8))
                    )
            }
            .buttonStyle(PressableStyle(scale: 0.93))
            Button {
                Haptics.tap()
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundColor(Palette.secondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.white.opacity(0.08)))
            }
            .buttonStyle(PressableStyle(scale: 0.9))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(LinearGradient(colors: [Color.white.opacity(0.14), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(LinearGradient(colors: [Palette.amber.opacity(0.55), Palette.amber.opacity(0.18)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.38), radius: 16, x: 0, y: 8)
        )
    }

    private var bannerTitle: String {
        if client.localMode {
            if client.connecting { return "Đang khởi động bộ xử lý trên iPhone…" }
            return "Chế độ trên iPhone chưa sẵn sàng"
        }
        return client.connecting ? "Đang kết nối tới máy tính…" : "Chưa kết nối máy tính"
    }
}
