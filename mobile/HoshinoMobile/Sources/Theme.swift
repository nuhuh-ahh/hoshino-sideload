import SwiftUI
import UIKit

extension Color {
    init(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 8 { h.removeFirst(2) }
        var v: UInt64 = 0
        Scanner(string: h).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF) / 255.0
        let g = Double((v >> 8) & 0xFF) / 255.0
        let b = Double(v & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}

enum Palette {
    static let bg = Color(hex: "#05060B")
    static let text = Color(hex: "#F2F5FC")
    static let secondary = Color(hex: "#9AA3B7")
    static let muted = Color(hex: "#6B7489")
    static let accent = Color(hex: "#6C8CFF")
    static let accent2 = Color(hex: "#A78BFA")
    static let mint = Color(hex: "#2FD6A8")
    static let amber = Color(hex: "#F5B84A")
    static let red = Color(hex: "#F26D6D")
    static let sky = Color(hex: "#38BDF8")
    static let pink = Color(hex: "#F472B6")
}

/// Liquid Glass backdrop: dark base + slowly drifting colored glows (radial gradients, no blur filter cost).
struct LiquidBackground: View {
    @State private var drift = false

    var body: some View {
        ZStack {
            Palette.bg
            RadialGradient(colors: [Palette.accent.opacity(0.55), Color.clear], center: .center, startRadius: 0, endRadius: 260)
                .frame(width: 540, height: 540)
                .offset(x: drift ? -120 : -150, y: drift ? -340 : -290)
                .blendMode(.screen)
            RadialGradient(colors: [Palette.accent2.opacity(0.48), Color.clear], center: .center, startRadius: 0, endRadius: 240)
                .frame(width: 500, height: 500)
                .offset(x: drift ? 150 : 110, y: drift ? -170 : -230)
                .blendMode(.screen)
            RadialGradient(colors: [Palette.mint.opacity(0.30), Color.clear], center: .center, startRadius: 0, endRadius: 230)
                .frame(width: 480, height: 480)
                .offset(x: drift ? -140 : -80, y: drift ? 330 : 270)
                .blendMode(.screen)
            RadialGradient(colors: [Palette.sky.opacity(0.26), Color.clear], center: .center, startRadius: 0, endRadius: 220)
                .frame(width: 460, height: 460)
                .offset(x: drift ? 140 : 170, y: drift ? 250 : 320)
                .blendMode(.screen)
            LinearGradient(colors: [Color.black.opacity(0.0), Color.black.opacity(0.42)], startPoint: .center, endPoint: .bottom)
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { drift = true }
        }
    }
}

struct GlassCard<Content: View>: View {
    var padding: CGFloat
    var radius: CGFloat
    let content: Content

    init(padding: CGFloat = 16, radius: CGFloat = 28, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.radius = radius
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.ultraThinMaterial)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(LinearGradient(colors: [Color.white.opacity(0.13), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.5), Color.white.opacity(0.06), Color.white.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.4), radius: 18, x: 0, y: 10)
            )
    }
}

struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.955 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

struct PillButton: View {
    let title: String
    var icon: String? = nil
    var tint: Color = Palette.accent
    var filled: Bool = true
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon = icon {
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                }
                Text(title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(filled ? Color(hex: "#0A0E1C") : Palette.text)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .background(background)
            .shadow(color: filled ? tint.opacity(0.35) : Color.clear, radius: 10, x: 0, y: 6)
            .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(PressableStyle())
        .disabled(disabled)
    }

    @ViewBuilder
    private var background: some View {
        if filled {
            Capsule()
                .fill(LinearGradient(colors: [tint, tint.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8))
        } else {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.12), Color.white.opacity(0.02)], startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
        }
    }
}

struct Chip: View {
    let text: String
    var color: Color = Palette.secondary
    var bg: Color = Color.white.opacity(0.08)

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(color)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Capsule().fill(bg))
    }
}

struct GlassField: View {
    let placeholder: String
    @Binding var text: String
    var secure: Bool = false
    var keyboard: UIKeyboardType = .default

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: Text(placeholder).foregroundColor(Palette.muted))
            } else {
                TextField("", text: $text, prompt: Text(placeholder).foregroundColor(Palette.muted))
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(keyboard)
        .foregroundColor(Palette.text)
        .font(.system(size: 15))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }
}

struct ExpiryInfo {
    let text: String
    let color: Color
    let bg: Color
}

func expiryInfo(_ expiresAt: String?) -> ExpiryInfo {
    guard let date = parseIsoDate(expiresAt) else {
        return ExpiryInfo(text: "Chưa cài", color: Palette.secondary, bg: Color.white.opacity(0.08))
    }
    let left = date.timeIntervalSinceNow
    if left <= 0 {
        return ExpiryInfo(text: "Đã hết hạn", color: Palette.red, bg: Palette.red.opacity(0.16))
    }
    if left >= 86400 {
        let days = Int(left) / 86400
        let hours = (Int(left) % 86400) / 3600
        let warn = left < 36 * 3600
        return ExpiryInfo(text: "Còn \(days) ngày \(hours) giờ", color: warn ? Palette.amber : Palette.mint, bg: (warn ? Palette.amber : Palette.mint).opacity(0.16))
    }
    let hours = Int(left) / 3600
    let mins = (Int(left) % 3600) / 60
    let danger = left < 6 * 3600
    return ExpiryInfo(text: "Còn \(hours) giờ \(mins) phút", color: danger ? Palette.red : Palette.amber, bg: (danger ? Palette.red : Palette.amber).opacity(0.16))
}

struct AppIcon: View {
    let name: String
    let bundleId: String
    let colorHex: String?
    let base64: String?
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [color, color.opacity(0.72)], startPoint: .topLeading, endPoint: .bottomTrailing))
            if let img = decodedImage {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                    .foregroundColor(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
    }

    private var color: Color {
        if let h = colorHex, h.hasPrefix("#"), h.count >= 7 { return Color(hex: h) }
        let palette = ["#6C8CFF", "#2FD6A8", "#F5B84A", "#A78BFA", "#F472B6", "#38BDF8", "#FB923C"]
        var hash = 17
        for b in bundleId.unicodeScalars { hash = (hash &* 31 &+ Int(b.value)) & 0x7fffffff }
        return Color(hex: palette[hash % palette.count])
    }

    private var decodedImage: UIImage? {
        guard let b64 = base64, !b64.isEmpty, let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }
}

func stageLabel(_ phase: String, _ value: Double) -> String {
    switch phase {
    case "prepare": return "Đang chuẩn bị…"
    case "sign":
        if value < 0.12 { return "Đang lấy chứng chỉ ký…" }
        if value < 0.32 { return "Đang tạo App ID & profile…" }
        return "Đang ký ứng dụng…"
    case "upload": return "Đang truyền IPA sang iPhone…"
    case "installing": return "iPhone đang cài đặt…"
    case "done": return "Hoàn tất!"
    default: return "Đang xử lý…"
    }
}

struct InstallProgressCard: View {
    @EnvironmentObject var client: BridgeClient

    var body: some View {
        GlassCard(padding: 14, radius: 24) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(stageLabel(client.installPhase, client.installProgress))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(client.installProgress * 100))%")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundColor(Palette.accent)
                }
                ProgressView(value: min(max(client.installProgress, 0), 1))
                    .progressViewStyle(.linear)
                    .tint(Palette.accent)
                if !client.lastLogLine.isEmpty {
                    Text(client.lastLogLine)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(Palette.muted)
                        .lineLimit(1)
                }
            }
        }
    }
}

struct ToastStack: View {
    @EnvironmentObject var client: BridgeClient

    var body: some View {
        VStack(spacing: 8) {
            ForEach(client.toasts) { t in
                Text(t.text)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(colorFor(t.kind))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(.ultraThinMaterial))
                    .overlay(Capsule().strokeBorder(colorFor(t.kind).opacity(0.5), lineWidth: 1))
                    .shadow(color: Color.black.opacity(0.3), radius: 10, x: 0, y: 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: client.toasts)
        .allowsHitTesting(false)
    }

    private func colorFor(_ kind: String) -> Color {
        switch kind {
        case "success": return Palette.mint
        case "error": return Palette.red
        case "warn": return Palette.amber
        default: return Palette.text
        }
    }
}
