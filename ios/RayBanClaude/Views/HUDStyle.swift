import SwiftUI
import UIKit

// Design tokens: soft pink-to-lavender ground, one burgundy accent, white cards, Outfit headings, SF Pro body.
// The names (hudCyan …) are historical; every screen uses them, so changing a value here changes the whole app.
// Reusable building blocks (pills, cards, hero) live in Kit.swift.

extension Color {
    /// Color from a 24-bit value like 0x6D1229
    init(rgb: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255.0,
            green: Double((rgb >> 8) & 0xFF) / 255.0,
            blue: Double(rgb & 0xFF) / 255.0,
            opacity: opacity
        )
    }

    /// Adaptive color for Dark Mode and Light Mode (the app itself always runs light)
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

    /// Page ground
    static let hudBackground = Color.tailored(dark: 0x140D12, light: 0xFDF8F9)
    /// Card surface
    static let hudSurface = Color.tailored(dark: 0x1E151B, light: 0xFFFFFF)
    static let hudPanel = Color.tailored(dark: 0x1E151B, light: 0xFFFFFF, opacity: 0.96)
    /// Pale pink fill for tags, selected rows and placeholders
    static let hudTint = Color.tailored(dark: 0x2F1C25, light: 0xFBEDF1)
    /// Top and end of the hero wash
    static let hudHeroPink = Color.tailored(dark: 0x2A131C, light: 0xFDE4EA)
    static let hudHeroLavender = Color.tailored(dark: 0x271B3A, light: 0xD9C4FB)
    /// Primary accent: burgundy
    static let hudCyan = Color.tailored(dark: 0xE58AA2, light: 0x6D1229)
    /// Lighter burgundy for secondary emphasis
    static let hudGold = Color.tailored(dark: 0xE9A0B4, light: 0x912338)
    /// Text and icons on the accent color
    static let hudOnAccent = Color.tailored(dark: 0x2A0610, light: 0xFFFFFF)
    /// Hairline borders
    static let hudLine = Color.tailored(dark: 0x33242C, light: 0xF0DDE4)
    static let hudLineStrong = Color.tailored(dark: 0x4A3540, light: 0xE0CAD3)
    /// Ink & secondary text
    static let hudInk = Color.tailored(dark: 0xF8EFF3, light: 0x171322)
    static let hudMuted = Color.tailored(dark: 0xA99DAF, light: 0x6A5F73)
    /// Semantic colors ONLY for real states (dark enough to be read as text on white)
    static let hudOK = Color.tailored(dark: 0x34D399, light: 0x047857)
    static let hudWarn = Color.tailored(dark: 0xFBBF24, light: 0xB45309)
    static let hudBad = Color.tailored(dark: 0xFB7185, light: 0xE11D48)
    static let hudGlow = Color.clear
    static let hudRing = Color.tailored(dark: 0x4A3540, light: 0xE0CAD3, opacity: 0.6)
    static let hudRingStrong = Color.tailored(dark: 0xE58AA2, light: 0x6D1229, opacity: 0.7)
    static let hudGrid = Color.clear
    static let hudViewfinder = Color.tailored(dark: 0x2A1B23, light: 0xF7E6EC)
}

extension Font {
    /// Quiet sentence-case body/caption label (replaces technical monospace)
    static func hudMono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    /// Outfit for headings, item names and numbers that matter (scales with Dynamic Type)
    static func hudDisplay(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        let face: String
        switch weight {
        case .bold, .heavy, .black: face = "Outfit-Bold"
        case .semibold: face = "Outfit-SemiBold"
        default: face = "Outfit-Medium"
        }
        return .custom(face, size: size)
    }

    /// Tabular figures for small prices and counters
    static func tailoredNumber(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .default).monospacedDigit()
    }
}

/// Consistent calm corner radius and 1 px hairline
enum HUDMetrics {
    static let radius: CGFloat = 16
    static let cardRadius: CGFloat = 22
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
            .shadow(color: Color.hudCyan.opacity(0.05), radius: 6, y: 2)
    }
}

extension View {
    func hudPanel(border: Color = .hudLine, glow: Color? = nil, accent: Color? = nil, tint: Color? = nil) -> some View {
        modifier(HUDPanelModifier(border: border, glow: glow, accent: accent, tint: tint))
    }

    /// Deliberate no-op: the design has no glows (kept because many views call it)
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
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(filled ? Color.hudOnAccent : color)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(filled ? color : Color.hudSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(filled ? color : Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

// MARK: - Navigation Bar Appearance

@MainActor
enum HUDAppearance {
    static func apply() {
        let largeTitleFont = UIFont(name: "Outfit-Bold", size: 32) ?? UIFont.systemFont(ofSize: 32, weight: .bold)
        let titleFont = UIFont(name: "Outfit-SemiBold", size: 18) ?? UIFont.systemFont(ofSize: 17, weight: .semibold)
        let bar = UINavigationBar.appearance()
        bar.largeTitleTextAttributes = [
            .font: largeTitleFont,
            .foregroundColor: UIColor(Color.hudInk),
        ]
        bar.titleTextAttributes = [
            .font: titleFont,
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
