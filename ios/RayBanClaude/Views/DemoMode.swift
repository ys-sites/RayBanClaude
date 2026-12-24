import SwiftUI

/// Demo mode for screenshots (simulator without camera, PC and glasses).
/// Start with `-demo`, optionally with one of `-demoScan`, `-demoSetup`, `-demoFinds`, `-demoChat`, `-demoConfirm`, `-demoSettings`.
enum DemoMode {
    private static let arguments = ProcessInfo.processInfo.arguments

    static var isActive: Bool { arguments.contains("-demo") }
    static var showConfirmation: Bool { has("-demoConfirm") }
    static var showScan: Bool { has("-demoScan") }
    static var showSetup: Bool { has("-demoSetup") }

    static var startTab: AppTab {
        if has("-demoFinds") { return .finds }
        if has("-demoChat") || showConfirmation { return .chat }
        if has("-demoSettings") { return .settings }
        return .home
    }

    private static func has(_ argument: String) -> Bool { isActive && arguments.contains(argument) }
}

/// Mocked-up camera picture: a rack in a thrift shop
struct DemoSceneView: View {
    private let shirts: [UInt32] = [0x8C5A3C, 0x3F5B4A, 0xD9C7A8, 0x6D1229, 0x40506B]

    var body: some View {
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(rgb: 0xE9DDD3), Color(rgb: 0xC9B8AA)], startPoint: .top, endPoint: .bottom)
            Capsule().fill(Color(rgb: 0x6B625C)).frame(height: 8).padding(.top, 70)
            HStack(spacing: -34) {
                ForEach(shirts, id: \.self) { color in
                    Image(systemName: "tshirt.fill")
                        .font(.system(size: 118))
                        .foregroundStyle(Color(rgb: color))
                        .shadow(color: .black.opacity(0.25), radius: 6, x: 4)
                }
            }
            .padding(.top, 84)
        }
        .clipped()
    }
}
