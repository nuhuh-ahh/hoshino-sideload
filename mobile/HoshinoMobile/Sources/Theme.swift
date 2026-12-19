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
    static let bg = Color(hex: "#04060E")
    static let text = Color(hex: "#F4F6FC")
    static let secondary = Color(hex: "#A2ABC0")
    static let muted = Color(hex: "#6F7890")
    static let accent = Color(hex: "#6E8BFF")
    static let accent2 = Color(hex: "#B18CFF")
    static let mint = Color(hex: "#34D9AE")
    static let amber = Color(hex: "#FFC15A")
    static let red = Color(hex: "#FF6B7A")
    static let sky = Color(hex: "#4CC9FF")
    static let pink = Color(hex: "#FF7AB8")
}

/// Motion curves shared by every animated element (spring physics like recent iOS glass).
enum Motion {
    /// Tab / page transitions: quick, almost critically damped, no wobble.
    static let page = Animation.spring(response: 0.34, dampingFraction: 0.90, blendDuration: 0.10)
    static let spring = Animation.spring(response: 0.38, dampingFraction: 0.82, blendDuration: 0.12)
    static let snappy = Animation.spring(response: 0.24, dampingFraction: 0.80, blendDuration: 0.06)
    static let bouncy = Animation.spring(response: 0.42, dampingFraction: 0.70, blendDuration: 0.16)
    static let gentle = Animation.spring(response: 0.55, dampingFraction: 0.92)
    /// List inserts / removals / reorders: smooth, no overshoot.
    static let list = Animation.spring(response: 0.42, dampingFraction: 0.86, blendDuration: 0.12)
    /// Progress bars: quick follow, no lag.
    static let progress = Animation.spring(response: 0.30, dampingFraction: 0.92)
    static let drift = Animation.easeInOut(duration: 18).repeatForever(autoreverses: true)
}

enum Haptics {
    static func tap() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
    static func select() {
        UISelectionFeedbackGenerator().selectionChanged()
    }
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
    static func error() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }
}

extension View {
    /// Numeric text rolling transition on iOS 17+, plain text on iOS 16.
    @ViewBuilder
    func numericTransition() -> some View {
        if #available(iOS 17.0, *) {
            self.contentTransition(.numericText())
        } else {
            self
        }
    }

    /// SF Symbol bounce on iOS 17+.
    @ViewBuilder
    func symbolBounce<T: Equatable>(_ trigger: T) -> some View {
        if #available(iOS 17.0, *) {
            self.symbolEffect(.bounce, value: trigger)
        } else {
            self
        }
    }

    /// Staggered entrance used by lists: a soft rise + tiny scale-up, capped
    /// delay so long lists never feel slow.
    func staggered(_ appeared: Bool, index: Int) -> some View {
        self
            .opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 18)
            .scaleEffect(appeared ? 1 : 0.97, anchor: .top)
            .animation(Motion.list.delay(Double(min(index, 10)) * 0.035), value: appeared)
    }

    /// Entrance transition for rows inserted/removed from an animated list.
    func rowTransition() -> some View {
        self.transition(
            .asymmetric(
                insertion: .opacity
                    .combined(with: .scale(scale: 0.96, anchor: .top))
                    .combined(with: .move(edge: .top)),
                removal: .opacity.combined(with: .scale(scale: 0.97, anchor: .top))
            )
        )
    }
}

private struct PageActiveKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

extension EnvironmentValues {
    /// True when the page hosting this view is the selected tab. Pages stay
    /// alive in the hierarchy, so they use this to replay their entrance
    /// animation the first time they become visible.
    var pageActive: Bool {
        get { self[PageActiveKey.self] }
        set { self[PageActiveKey.self] = newValue }
    }
}

/// Liquid Glass backdrop: deep gradient + slowly drifting colored light blobs.
/// Uses GeometryReader so it never grows the layout beyond the screen.
/// No blend modes or real blurs here — only radial gradients and offsets — so
/// the slow drift stays cheap on older GPUs (iPhone XS) and leaves headroom
/// for smooth page transitions.
struct LiquidBackground: View {
    @State private var drift = false

    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = geo.size.width
            let h: CGFloat = geo.size.height
            let big: CGFloat = max(w, h)
            ZStack {
                LinearGradient(colors: [Color(hex: "#0D1230"), Color(hex: "#070A1A"), Color(hex: "#02030A")], startPoint: .top, endPoint: .bottom)
                blob(Palette.accent.opacity(0.50), size: big * 1.05, x: drift ? -w * 0.30 : -w * 0.42, y: drift ? -h * 0.34 : -h * 0.26)
                blob(Palette.accent2.opacity(0.42), size: big * 0.96, x: drift ? w * 0.34 : w * 0.24, y: drift ? -h * 0.20 : -h * 0.30)
                blob(Palette.mint.opacity(0.22), size: big * 0.90, x: drift ? -w * 0.32 : -w * 0.14, y: drift ? h * 0.40 : h * 0.30)
                blob(Palette.sky.opacity(0.22), size: big * 0.86, x: drift ? w * 0.34 : w * 0.42, y: drift ? h * 0.30 : h * 0.40)
                RadialGradient(colors: [Color.white.opacity(0.09), Color.clear], center: .top, startRadius: 0, endRadius: h * 0.48)
                LinearGradient(colors: [Color.clear, Color.black.opacity(0.48)], startPoint: .center, endPoint: .bottom)
            }
            .frame(width: w, height: h)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            withAnimation(Motion.drift) { drift = true }
        }
    }

    private func blob(_ color: Color, size: CGFloat, x: CGFloat, y: CGFloat) -> some View {
        Circle()
            .fill(RadialGradient(colors: [color, color.opacity(0.35), Color.clear], center: .center, startRadius: 0, endRadius: size * 0.5))
            .frame(width: size, height: size)
            .offset(x: x, y: y)
    }
}

/// Frosted glass card: ultra-thin material + specular sheen + gradient rim + soft shadow.
struct GlassCard<Content: View>: View {
    var padding: CGFloat
    var radius: CGFloat
    var tint: Color?
    let content: Content

    init(padding: CGFloat = 16, radius: CGFloat = 26, tint: Color? = nil, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.radius = radius
        self.tint = tint
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
    }

    private var background: some View {
        shape
            .fill(.ultraThinMaterial)
            .overlay(shape.fill(fillGradient))
            .overlay(shape.fill(tintFill))
            .overlay(shape.fill(specular))
            .overlay(shape.fill(edgeLight))
            .overlay(shape.strokeBorder(borderGradient, lineWidth: 1.1))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).inset(by: 1.2).strokeBorder(Color.white.opacity(0.07), lineWidth: 0.6))
            .shadow(color: Color.black.opacity(0.45), radius: 20, x: 0, y: 12)
            .shadow(color: tintColor.opacity(0.18), radius: 16, x: 0, y: 6)
    }

    private var tintColor: Color {
        tint ?? Color.clear
    }

    private var fillGradient: LinearGradient {
        LinearGradient(colors: [Color.white.opacity(0.17), Color.white.opacity(0.055), Color.white.opacity(0.02)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private var tintFill: LinearGradient {
        LinearGradient(colors: [tintColor.opacity(0.24), tintColor.opacity(0.05), Color.clear], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Bright band across the top edge, like light catching the rim of glass.
    private var specular: LinearGradient {
        LinearGradient(colors: [Color.white.opacity(0.24), Color.white.opacity(0.05), Color.clear], startPoint: .topLeading, endPoint: .center)
    }

    /// Soft radial highlight in the top-leading corner.
    private var edgeLight: RadialGradient {
        RadialGradient(colors: [Color.white.opacity(0.11), Color.clear], center: .topLeading, startRadius: 0, endRadius: 240)
    }

    private var borderGradient: LinearGradient {
        LinearGradient(colors: [Color.white.opacity(0.62), Color.white.opacity(0.08), Color.white.opacity(0.28)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct PressableStyle: ButtonStyle {
    var scale: CGFloat = 0.96

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .brightness(configuration.isPressed ? -0.03 : 0)
            .animation(Motion.snappy, value: configuration.isPressed)
    }
}

struct PillButton: View {
    let title: String
    var icon: String? = nil
    var tint: Color = Palette.accent
    var filled: Bool = true
    var disabled: Bool = false
    var fullWidth: Bool = false
    var compact: Bool = false
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 6) {
                if let icon = icon {
                    Image(systemName: icon)
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: compact ? 13 : 14, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
            }
            .foregroundColor(filled ? Color(hex: "#081020") : Palette.text)
            .padding(.horizontal, compact ? 12 : 15)
            .padding(.vertical, compact ? 8 : 10)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(background)
            .shadow(color: filled ? tint.opacity(0.4) : Color.black.opacity(0.16), radius: filled ? 12 : 8, x: 0, y: 6)
            .opacity(disabled ? 0.42 : 1)
        }
        .buttonStyle(PressableStyle())
        .disabled(disabled)
    }

    @ViewBuilder
    private var background: some View {
        if filled {
            Capsule()
                .fill(LinearGradient(colors: [tint.opacity(0.98), tint.opacity(0.74)], startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.52), Color.white.opacity(0.06), Color.clear], startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.70), Color.white.opacity(0.18)], startPoint: .top, endPoint: .bottom), lineWidth: 0.9))
        } else {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.10)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        }
    }
}

struct Chip: View {
    let text: String
    var icon: String? = nil
    var color: Color = Palette.secondary
    var bg: Color = Color.white.opacity(0.08)

    var body: some View {
        HStack(spacing: 4) {
            if let icon = icon {
                Image(systemName: icon).font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(.system(size: 11, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(LinearGradient(colors: [bg, bg.opacity(0.65)], startPoint: .top, endPoint: .bottom)))
        .overlay(Capsule().strokeBorder(LinearGradient(colors: [color.opacity(0.50), color.opacity(0.14)], startPoint: .top, endPoint: .bottom), lineWidth: 0.8))
    }
}

struct GlassField: View {
    let placeholder: String
    @Binding var text: String
    var secure: Bool = false
    var keyboard: UIKeyboardType = .default
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if secure {
                SecureField("", text: $text, prompt: promptText)
            } else {
                TextField("", text: $text, prompt: promptText)
            }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(keyboard)
        .focused($focused)
        .foregroundColor(Palette.text)
        .font(.system(size: 15))
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(focused ? 0.11 : 0.055)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(focused ? Palette.accent.opacity(0.85) : Color.white.opacity(0.16), lineWidth: focused ? 1.5 : 1))
        .shadow(color: focused ? Palette.accent.opacity(0.35) : Color.clear, radius: 10, x: 0, y: 0)
        .animation(Motion.snappy, value: focused)
    }

    private var promptText: Text {
        Text(placeholder).foregroundColor(Palette.muted)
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
        let c = warn ? Palette.amber : Palette.mint
        return ExpiryInfo(text: "Còn \(days) ngày \(hours) giờ", color: c, bg: c.opacity(0.16))
    }
    let hours = Int(left) / 3600
    let mins = (Int(left) % 3600) / 60
    let danger = left < 6 * 3600
    let c = danger ? Palette.red : Palette.amber
    return ExpiryInfo(text: "Còn \(hours) giờ \(mins) phút", color: c, bg: c.opacity(0.16))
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
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.3), Color.clear], startPoint: .top, endPoint: .center))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous).strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
        .shadow(color: color.opacity(0.35), radius: 8, x: 0, y: 4)
    }

    private var color: Color {
        if let h = colorHex, h.hasPrefix("#"), h.count >= 7 { return Color(hex: h) }
        let palette = ["#6E8BFF", "#34D9AE", "#FFC15A", "#B18CFF", "#FF7AB8", "#4CC9FF", "#FF9A5C"]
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
    case "download": return "Đang tải IPA từ nguồn…"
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

/// Capsule progress bar with gradient fill and glow.
struct GlassProgressBar: View {
    var value: Double
    var tint: Color = Palette.accent
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let w: CGFloat = max(geo.size.width, 1)
            let pct: CGFloat = CGFloat(min(max(value, 0), 1))
            let fillW: CGFloat = pct <= 0 ? 0 : max(w * pct, height)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.10))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6))
                Capsule()
                    .fill(LinearGradient(colors: [tint, Palette.accent2, Palette.sky], startPoint: .leading, endPoint: .trailing))
                    .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.5), Color.clear], startPoint: .top, endPoint: .center)))
                    .frame(width: fillW)
                    .shadow(color: tint.opacity(0.55), radius: 8, x: 0, y: 0)
            }
        }
        .frame(height: height)
        .animation(Motion.progress, value: value)
    }
}

struct InstallProgressCard: View {
    @EnvironmentObject var client: BridgeClient

    var body: some View {
        GlassCard(padding: 14, radius: 24, tint: Palette.accent) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(stageLabel(client.installPhase, client.installProgress))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .lineLimit(1)
                    Spacer()
                    Text("\(Int(client.installProgress * 100))%")
                        .font(.system(size: 14, weight: .bold, design: .rounded))
                        .foregroundColor(Palette.accent)
                        .numericTransition()
                        .animation(Motion.snappy, value: Int(client.installProgress * 100))
                }
                GlassProgressBar(value: client.installProgress)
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

struct EmptyStateCard: View {
    let icon: String
    let title: String
    let message: String

    var body: some View {
        GlassCard(padding: 24) {
            VStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: [Palette.accent.opacity(0.38), Palette.accent2.opacity(0.14)], startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 70, height: 70)
                    Circle()
                        .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
                        .frame(width: 70, height: 70)
                    Image(systemName: icon).font(.system(size: 27, weight: .semibold)).foregroundColor(Palette.text)
                }
                .shadow(color: Palette.accent.opacity(0.35), radius: 14, x: 0, y: 6)
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundColor(Palette.text)
                Text(message)
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(2)
            }
            .frame(maxWidth: .infinity)
        }
    }
}

struct ToastStack: View {
    @EnvironmentObject var client: BridgeClient

    var body: some View {
        VStack(spacing: 8) {
            ForEach(client.toasts) { t in
                HStack(spacing: 7) {
                    Image(systemName: iconFor(t.kind)).font(.system(size: 12, weight: .bold)).foregroundColor(colorFor(t.kind))
                    Text(t.text)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Palette.text)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    Capsule()
                        .fill(.ultraThinMaterial)
                        .overlay(Capsule().fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
                )
                .overlay(Capsule().strokeBorder(LinearGradient(colors: [colorFor(t.kind).opacity(0.7), colorFor(t.kind).opacity(0.22)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
                .shadow(color: Color.black.opacity(0.4), radius: 16, x: 0, y: 8)
                .shadow(color: colorFor(t.kind).opacity(0.18), radius: 12, x: 0, y: 4)
                .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)), removal: .opacity.combined(with: .scale(scale: 0.92))))
            }
        }
        .animation(Motion.bouncy, value: client.toasts)
        .allowsHitTesting(false)
    }

    private func colorFor(_ kind: String) -> Color {
        switch kind {
        case "success": return Palette.mint
        case "error": return Palette.red
        case "warn": return Palette.amber
        default: return Palette.sky
        }
    }

    private func iconFor(_ kind: String) -> String {
        switch kind {
        case "success": return "checkmark.circle.fill"
        case "error": return "exclamationmark.triangle.fill"
        case "warn": return "exclamationmark.circle.fill"
        default: return "info.circle.fill"
        }
    }
}
