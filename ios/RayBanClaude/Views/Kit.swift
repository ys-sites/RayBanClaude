import SwiftUI

// Building blocks of the look: hero wash, pill buttons, chips, cards, titles with one underlined word.

/// Pink-to-lavender wash that fades into the page ground
struct HeroWash: View {
    var body: some View {
        LinearGradient(colors: [.hudHeroPink, .hudHeroLavender.opacity(0.75), .hudHeroPink],
                       startPoint: .topLeading, endPoint: .topTrailing)
            .mask(LinearGradient(colors: [.black, .black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom))
            .background(Color.hudBackground)
            .allowsHitTesting(false)
    }
}

/// The main action of a screen: full-width burgundy pill with an arrow
struct PrimaryPill: View {
    let title: String
    var icon: String?
    var isBusy = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if isBusy { ProgressView().tint(.hudOnAccent) }
                if let icon, !isBusy { Image(systemName: icon).font(.system(size: 16, weight: .semibold)) }
                Text(title).font(.hudDisplay(18, weight: .semibold))
                if icon == nil, !isBusy { Image(systemName: "arrow.right").font(.system(size: 14, weight: .semibold)) }
            }
            .foregroundStyle(Color.hudOnAccent)
            .frame(maxWidth: .infinity, minHeight: 54)
            .background(LinearGradient(colors: [.hudCyan, .hudCyan, .hudGold], startPoint: .leading, endPoint: .trailing),
                        in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PressedStyle())
        .disabled(isBusy)
    }
}

/// White pill for everything that is not the main action
struct SecondaryPill: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.hudCyan)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(Color.hudSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
                .contentShape(Capsule())
        }
        .buttonStyle(PressedStyle())
    }
}

struct PressedStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

/// Filter or suggestion chip; the selected one is burgundy
struct ChipButton: View {
    let title: String
    var isSelected = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSelected ? Color.hudOnAccent : Color.hudInk)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(isSelected ? Color.hudCyan : Color.hudSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(isSelected ? Color.clear : Color.hudLine, lineWidth: HUDMetrics.hairline))
        }
        .buttonStyle(PressedStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Small pale pink tag ("Spotted", "In basket")
struct TintTag: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.hudCyan)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.hudTint, in: Capsule())
    }
}

extension View {
    /// Large white card with a soft shadow
    func card(padding: CGFloat = 16) -> some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.cardRadius, style: .continuous)
        return self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.hudSurface, in: shape)
            .overlay(shape.strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
            .shadow(color: Color.hudCyan.opacity(0.08), radius: 14, y: 6)
    }
}

/// Heading whose key word is burgundy with a hand-drawn line under it
struct AccentTitle: View {
    var before = ""
    let word: String
    var after = ""
    var secondLine = ""
    var size: CGFloat = 34

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                if !before.isEmpty { Text(before) }
                Text(word)
                    .foregroundStyle(Color.hudGold)
                    .overlay(alignment: .bottom) {
                        HandDrawnLine()
                            .stroke(Color.hudGold, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .frame(height: 5)
                            .offset(y: 3)
                    }
                if !after.isEmpty { Text(after) }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            if !secondLine.isEmpty { Text(secondLine).minimumScaleFactor(0.7) }
        }
        .font(.hudDisplay(size, weight: .bold))
        .tracking(-0.6)
        .foregroundStyle(Color.hudInk)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(before)\(word)\(after) \(secondLine)")
        .accessibilityAddTraits(.isHeader)
    }
}

private struct HandDrawnLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY + 1))
        path.addCurve(to: CGPoint(x: rect.maxX, y: rect.midY),
                      control1: CGPoint(x: rect.width * 0.3, y: rect.minY - 1),
                      control2: CGPoint(x: rect.width * 0.65, y: rect.maxY + 1))
        return path
    }
}

/// White round icon, big number, small label
struct StatTile: View {
    let icon: String
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Color.hudCyan)
                .frame(width: 34, height: 34)
                .background(Color.hudSurface, in: Circle())
                .overlay(Circle().strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
            Text(value).font(.hudDisplay(24, weight: .bold)).foregroundStyle(Color.hudInk)
            Text(label).font(.footnote).foregroundStyle(Color.hudMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Quiet explanatory box
struct InfoBox: View {
    let text: String
    var icon = "info.circle"

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.hudCyan)
            Text(text).font(.footnote).foregroundStyle(Color.hudMuted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.hudSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
            .strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
    }
}

/// Photo of a find, or a clothes icon on pale pink
struct FindPhoto: View {
    let image: UIImage?

    var body: some View {
        Color.hudTint
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "tshirt").font(.system(size: 34, weight: .light)).foregroundStyle(Color.hudGold.opacity(0.5))
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
    }
}

// MARK: - Tab bar

enum AppTab: CaseIterable {
    case home, finds, chat, settings

    var title: String {
        switch self {
        case .home: return "Home"
        case .finds: return "Finds"
        case .chat: return "Chat"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .home: return "house"
        case .finds: return "tag"
        case .chat: return "bubble.left"
        case .settings: return "gearshape"
        }
    }
}

struct AppTabBar: View {
    @Binding var selection: AppTab

    var body: some View {
        HStack(spacing: 0) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                let isActive = tab == selection
                Button { selection = tab } label: {
                    VStack(spacing: 4) {
                        Image(systemName: tab.icon)
                            .symbolVariant(isActive ? .fill : .none)
                            .font(.system(size: 20, weight: .regular))
                            .frame(height: 24)
                        Text(tab.title).font(.caption2.weight(isActive ? .semibold : .medium))
                    }
                    .foregroundStyle(isActive ? Color.hudCyan : Color.hudMuted)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressedStyle())
                .accessibilityLabel(tab.title)
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        }
        .padding(.top, 6)
        .background(Color.hudSurface.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Color.hudLine).frame(height: HUDMetrics.hairline) }
    }
}
