import Foundation

/// What is still missing before "Hey Jarvis, start thrifting" works, in the order it has to happen.
struct GlassesSetup: Equatable {
    enum Step: Int, CaseIterable, Identifiable {
        case claude, microphone, link, wear, picture

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .claude: return "Add your Claude key"
            case .microphone: return "Allow the microphone"
            case .link: return "Link your glasses"
            case .wear: return "Put your glasses on"
            case .picture: return "Take a test picture"
            }
        }
    }

    var hasClaudeKey = false
    var micAllowed = false
    var isLinked = false
    var isConnected = false
    /// A picture from the glasses has arrived at least once – the only real proof that everything works
    var hasSeenPicture = false

    func isDone(_ step: Step) -> Bool {
        switch step {
        case .claude: return hasClaudeKey
        case .microphone: return micAllowed
        case .link: return isLinked
        case .wear: return isConnected
        case .picture: return hasSeenPicture && isLinked
        }
    }

    var next: Step? { Step.allCases.first { !isDone($0) } }
    var isReady: Bool { next == nil }
    var doneCount: Int { Step.allCases.filter { isDone($0) }.count }

    /// Everything was set up before; the glasses are just in their case right now
    var isOnlyAsleep: Bool { next == .wear && isDone(.picture) }
}

/// Asks Claude whether it accepts a key (lists the models – costs nothing)
enum ClaudeKeyCheck {
    enum Outcome: Equatable {
        case accepted, rejected
        /// No answer (offline, Claude busy) – the key may still be fine
        case unknown
    }

    private static let endpoint = URL(string: "https://api.anthropic.com/v1/models?limit=1")
    private static let timeout: TimeInterval = 10

    static func outcome(status: Int) -> Outcome {
        switch status {
        case 200: return .accepted
        case 401, 403: return .rejected
        default: return .unknown
        }
    }

    static func run(key: String) async -> Outcome {
        guard let endpoint else { return .unknown }
        var request = URLRequest(url: endpoint)
        request.timeoutInterval = timeout
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return .unknown }
        return outcome(status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
