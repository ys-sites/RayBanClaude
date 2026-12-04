import SwiftUI
import UIKit

// Tailored Shop Design System (Upgrade 10 — replaces the sci-fi neon HUD).
// Adaptive warm dark/light palette, single Antique Brass accent, New York serif display + SF Pro body,
// flat hairline surfaces, zero glows, zero idle animations.

extension Color {
    /// Color from a 24-bit value like 0xB89352
    init(rgb: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: opacity
        )
    }

    /// Adaptive color for Dark Mode (warm lacquer) and Light Mode (warm off-white)
    static func tailored(dark: UInt32, light: UInt32, opacity: Double = 1) -> Color {
        Color(uiColor: UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: opacity
            )
        })
    }

    /// Warm near-black (dark) / warm cream off-white (light)
    static let hudBackground = Color.tailored(dark: 0x0D0C0A, light: 0xFBF6EE)
    /// Elevated flat card surface
    static let hudSurface = Color.tailored(dark: 0x171512, light: 0xFFFDF8)
    /// Subtle translucent card panel (flat, no neon tint)
    static let hudPanel = Color.tailored(dark: 0x171512, light: 0xFFFDF8, opacity: 0.94)
    /// Single primary accent: Antique Brass (used sparingly, max 2x per screen)
    static let hudCyan = Color.tailored(dark: 0xB89352, light: 0x9B7436)
    /// Secondary warm brass alias (kept for source compatibility)
    static let hudGold = Color.tailored(dark: 0xB89352, light: 0x9B7436)
    /// Hairline borders
    static let hudLine = Color.tailored(dark: 0x2B261F, light: 0xDED2C3)
    static let hudLineStrong = Color.tailored(dark: 0x433B30, light: 0xC6B7A5)
    /// Ink & secondary text
    static let hudInk = Color.tailored(dark: 0xF7F1E5, light: 0x201914)
    static let hudMuted = Color.tailored(dark: 0x9E9382, light: 0x6F6358)
    /// Semantic colors ONLY for real states (grab it / connected, maybe / warning, error / skip)
    static let hudOK = Color.tailored(dark: 0x5FA36A, light: 0x3D7A48)
    static let hudWarn = Color.tailored(dark: 0xD4A24C, light: 0xB07020)
    static let hudBad = Color.tailored(dark: 0xD45B54, light: 0xB33A3A)
    /// Subtle border/ring aliases (no neon glow)
    static let hudGlow = Color.clear
    static let hudRing = Color.tailored(dark: 0x433B30, light: 0xC6B7A5, opacity: 0.45)
    static let hudRingStrong = Color.tailored(dark: 0xB89352, light: 0x9B7436, opacity: 0.7)
    static let hudGrid = Color.clear
    static let hudViewfinder = Color.tailored(dark: 0x1A1714, light: 0xEFE6D8)
}

extension Font {
    /// Quiet sentence-case body/caption label (replaces technical monospace)
    static func hudMono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    /// Apple New York serif for display moments (item names, Jarvis's spoken line, trip titles)
    static func hudDisplay(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    /// Tabular figures for small prices and counters
    static func tailoredNumber(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .default).monospacedDigit()
    }
}

/// Consistent calm corner radius and 1 px hairline
enum HUDMetrics {
    static let radius: CGFloat = 12
    static let hairline: CGFloat = 1
}

// MARK: - Flat Hairline Panel (no glows, no colored left-border bars, no gradients)

struct HUDPanelModifier: ViewModifier {
    var border: Color = .hudLine
    var glow: Color?
    var accent: Color?
    var tint: Color?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
        content
            .background(Color.hudPanel, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: HUDMetrics.hairline))
    }
}

extension View {
    func hudPanel(border: Color = .hudLine, glow: Color? = nil, accent: Color? = nil, tint: Color? = nil) -> some View {
        modifier(HUDPanelModifier(border: border, glow: glow, accent: accent, tint: tint))
    }

    /// Deliberate no-op: glow effects removed in Tailor Shop redesign (anti-AI-slop)
    func hudGlow(_ color: Color = .hudCyan, radius: CGFloat = 0) -> some View {
        self
    }

    /// Native calm iOS grouped list background
    func hudList() -> some View {
        scrollContentBackground(.hidden)
            .background(Color.hudBackground.ignoresSafeArea())
            .tint(.hudCyan)
    }

    /// Flat list row surface with warm hairline separator
    func hudSection() -> some View {
        listRowBackground(Color.hudSurface)
            .listRowSeparatorTint(.hudLine)
    }
}

/// Kept minimal for viewfinder corner alignment in DemoMode (no glow)
struct HUDCorners: Shape {
    var length: CGFloat = 10

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let corners: [(CGPoint, CGFloat, CGFloat)] = [
            (CGPoint(x: rect.minX, y: rect.minY), 1, 1),
            (CGPoint(x: rect.maxX, y: rect.minY), -1, 1),
            (CGPoint(x: rect.minX, y: rect.maxY), 1, -1),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1, -1),
        ]
        for (point, dx, dy) in corners {
            path.move(to: CGPoint(x: point.x + dx * length, y: point.y))
            path.addLine(to: point)
            path.addLine(to: CGPoint(x: point.x, y: point.y + dy * length))
        }
        return path
    }
}

/// Pure flat warm backdrop (decorative sci-fi grid & radial glow removed)
struct HUDBackdrop: View {
    var spacing: CGFloat = 40

    var body: some View {
        Color.hudBackground.allowsHitTesting(false)
    }
}

/// Quiet sentence-case section header
struct HUDLabel: View {
    let text: String
    var color: Color = .hudMuted

    init(_ text: String, color: Color = .hudMuted) {
        self.text = text
        self.color = color
    }

    var body: some View {
        Text(text)
            .font(.footnote.weight(.medium))
            .foregroundStyle(color)
            .textCase(nil)
    }
}

extension Section where Parent == HUDLabel, Content: View, Footer == EmptyView {
    init(hud title: String, @ViewBuilder content: () -> Content) {
        self.init(content: content, header: { HUDLabel(title) })
    }
}

/// Subtle numbered step badge (no glow)
struct HUDStepBadge: View {
    let number: Int

    var body: some View {
        Text("\(number)")
            .font(.tailoredNumber(13, weight: .semibold))
            .foregroundStyle(Color.hudInk)
            .frame(width: 24, height: 24)
            .background(Color.hudSurface, in: Circle())
            .overlay(Circle().strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
    }
}

// MARK: - Buttons

struct HUDButtonStyle: ButtonStyle {
    var color: Color = .hudCyan
    var filled = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(filled ? Color.hudBackground : color)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(filled ? color : Color.hudSurface, in: shape)
            .overlay(shape.strokeBorder(filled ? color : Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
            .opacity(configuration.isPressed ? 0.78 : 1)
    }
}

// MARK: - Removed Idle Animations

/// Intentionally empty: rotating sci-fi reactor rings removed per animation discipline (no idle motion).
struct ReactorRings: View {
    let diameter: CGFloat
    var body: some View { EmptyView() }
}

// MARK: - Navigation Bar Appearance (New York serif large titles, SF Pro inline, zero glow)

@MainActor
enum HUDAppearance {
    static func apply() {
        let serifDescriptor = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .largeTitle).withDesign(.serif)
        let largeTitleFont = serifDescriptor.map { UIFont(descriptor: $0, size: 32) } ?? UIFont.systemFont(ofSize: 32, weight: .medium)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [
            .font: largeTitleFont,
            .foregroundColor: UIColor(Color.hudInk),
        ]
        bar.titleTextAttributes = [
            .font: UIFont.systemFont(ofSize: 17, weight: .semibold),
            .foregroundColor: UIColor(Color.hudInk),
        ]
    }
}


// MARK: - Shared Keyboard Dismissal Helpers (Prompt 12 Section 9)

extension View {
    /// Adds a tailored "Done ⌄" button above the iOS keyboard and interactive swipe-down dismissal.
    func hudKeyboardDismissible() -> some View {
        self
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button {
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    } label: {
                        HStack(spacing: 4) {
                            Text("Done")
                                .font(.hudMono(12, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(Color.hudGold)
                    }
                }
            }
    }
}
