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
            if client.isConfigured {
                client.connect(announce: false)
            } else if client.loadConfigFromDocuments() {
                client.connect(announce: false)
            }
        }
    }

    private var pageContainer: some View {
        ZStack {
            switch tab {
            case .apps: AppsView().transition(pageTransition)
            case .sources: SourcesView().transition(pageTransition)
            case .install: InstallView().transition(pageTransition)
            case .account: AccountView().transition(pageTransition)
            case .settings: SettingsView().transition(pageTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.spring, value: tab)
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
        .animation(Motion.spring, value: tab)
    }

    private var pageTransition: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 14)).combined(with: .scale(scale: 0.985)),
            removal: .opacity.combined(with: .scale(scale: 1.012))
        )
    }

    private func go(_ target: Tab) {
        guard tab != target else { return }
        Haptics.select()
        withAnimation(Motion.spring) { tab = target }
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
                Text(subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Palette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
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
                .shadow(color: dotColor.opacity(0.7), radius: 4, x: 0, y: 0)
            pillText
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
        )
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
        .shadow(color: Color.black.opacity(0.25), radius: 8, x: 0, y: 4)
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
                withAnimation(Motion.spring) { selected = t }
            }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: t.icon)
                    .font(.system(size: 17, weight: .semibold))
                    .symbolBounce(isSel)
                Text(t.title)
                    .font(.system(size: 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundColor(isSel ? Palette.text : Palette.secondary.opacity(0.85))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(selectedPill(isSel: isSel))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle(scale: 0.92))
    }

    @ViewBuilder
    private func selectedPill(isSel: Bool) -> some View {
        ZStack {
            if isSel {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.30), Color.white.opacity(0.06)], startPoint: .top, endPoint: .bottom)))
                    .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.62), Color.white.opacity(0.12)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .shadow(color: Palette.accent.opacity(0.35), radius: 10, x: 0, y: 4)
                    .matchedGeometryEffect(id: "tabPill", in: ns)
            }
        }
    }

    private var barBackground: some View {
        Capsule()
            .fill(.ultraThinMaterial)
            .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
            .shadow(color: Color.black.opacity(0.5), radius: 22, x: 0, y: 10)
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
                Text(client.connecting ? "Đang kết nối tới máy tính…" : "Chưa kết nối máy tính")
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
                            .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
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
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Palette.amber.opacity(0.35), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.35), radius: 14, x: 0, y: 8)
        )
    }
}
