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
    @Namespace private var tabNs

    var body: some View {
        ZStack {
            LiquidBackground()
            VStack(spacing: 0) {
                HeaderBar(tab: tab)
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
                .animation(.spring(response: 0.42, dampingFraction: 0.82), value: tab)
            }
            VStack {
                Spacer()
                if !client.connected && tab != .settings {
                    ConnectionBanner().padding(.horizontal, 16).padding(.bottom, 88)
                }
            }
            VStack {
                Spacer()
                ToastStack().padding(.bottom, 96).padding(.horizontal, 20)
            }
            VStack {
                Spacer()
                GlassTabBar(selected: $tab, ns: tabNs)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 4)
            }
        }
        .preferredColorScheme(.dark)
        .sheet(item: $client.pendingTfa) { req in
            TwoFactorSheet(params: req.params).environmentObject(client)
        }
        .sheet(item: $client.pendingMaxCerts) { req in
            MaxCertsSheet(certs: req.certs).environmentObject(client)
        }
        .onAppear {
            if client.isConfigured {
                client.connect()
            } else if client.loadConfigFromDocuments() {
                client.connect()
            }
        }
    }

    private var pageTransition: AnyTransition {
        .asymmetric(insertion: .opacity.combined(with: .offset(y: 16)), removal: .opacity)
    }
}

struct HeaderBar: View {
    let tab: Tab

    var body: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundColor(Palette.text)
                Text(subtitle)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(Palette.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            DevicePill()
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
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
                .fill(client.connected ? Palette.mint : Palette.muted)
                .frame(width: 7, height: 7)
            if let d = client.state?.device {
                Text(d.name)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Palette.text)
                    .lineLimit(1)
                if let b = d.battery, b >= 0 {
                    Text("\(b)%")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(b <= 20 ? Palette.red : Palette.mint)
                }
            } else {
                Text(client.connected ? "Chưa có máy" : "Chưa kết nối")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Palette.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Capsule().fill(.ultraThinMaterial))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
    }
}

struct GlassTabBar: View {
    @Binding var selected: Tab
    var ns: Namespace.ID

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tab.allCases) { t in
                Button {
                    if selected != t {
                        UIImpactFeedbackGenerator(style: .soft).impactOccurred()
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) { selected = t }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.icon).font(.system(size: 18, weight: .semibold))
                        Text(t.title).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                    }
                    .foregroundColor(selected == t ? Palette.text : Palette.secondary.opacity(0.85))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        ZStack {
                            if selected == t {
                                Capsule()
                                    .fill(.ultraThinMaterial)
                                    .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.24), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.38), lineWidth: 1))
                                    .matchedGeometryEffect(id: "tab", in: ns)
                            }
                        }
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .background(
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.45), radius: 20, x: 0, y: 10)
        )
    }
}

struct ConnectionBanner: View {
    @EnvironmentObject var client: BridgeClient

    var body: some View {
        GlassCard(padding: 14, radius: 22) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark").foregroundColor(Palette.amber)
                    Text(client.connecting ? "Đang kết nối tới máy tính…" : "Chưa kết nối máy tính")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Palette.text)
                }
                if let e = client.lastError, !client.connected {
                    Text(e)
                        .font(.system(size: 12))
                        .foregroundColor(Palette.secondary)
                        .lineLimit(2)
                }
                HStack(spacing: 8) {
                    GlassField(placeholder: "http://192.168.1.5:8765", text: $client.serverUrl, keyboard: .URL)
                    GlassField(placeholder: "Mã kết nối", text: $client.token).frame(width: 116)
                }
                HStack(spacing: 8) {
                    PillButton(title: "Kết nối", icon: "link", action: { client.connect() })
                    PillButton(title: "Đọc cấu hình", icon: "doc.badge.arrow.up", filled: false, action: {
                        if client.loadConfigFromDocuments() {
                            client.connect()
                        } else {
                            client.toast("Không thấy hoshino-bridge.json trong Documents. Trên máy tính hãy bấm \"Gửi pairing + cấu hình cho Hoshino Mobile\".", kind: "warn")
                        }
                    })
                }
            }
        }
    }
}
