import Foundation
import UIKit
import UserNotifications

/// Something that keeps a live scan from working and that the user has to hear about.
/// (Before, scan errors were only printed: Jarvis just stayed silent.)
enum ScanProblem: Equatable {
    case badKey, noCredit, offline, busy

    private static let unauthorized = 401
    private static let paymentRequired = 402
    private static let forbidden = 403
    private static let tooManyRequests = 429
    private static let serverErrors = 500...599

    /// HTTP status of a Claude API reply, or nil if it is nothing the user can act on
    init?(status: Int) {
        switch status {
        case Self.unauthorized, Self.forbidden: self = .badKey
        case Self.paymentRequired: self = .noCredit
        case Self.tooManyRequests, Self.serverErrors: self = .busy
        default: return nil
        }
    }

    init?(error: Error) {
        switch error {
        case ThriftScanClient.ScanError.offline, ClaudeOneShot.RequestError.offline: self = .offline
        case ThriftScanClient.ScanError.badResponse(let status): self.init(status: status)
        case ClaudeOneShot.RequestError.badResponse(let status): self.init(status: status)
        default: return nil
        }
    }

    /// The API reports an empty balance as a plain 400 – treat it like "payment required"
    static func status(_ status: Int, body: Data) -> Int {
        let text = String(data: body, encoding: .utf8)?.lowercased() ?? ""
        return text.contains("credit balance") ? paymentRequired : status
    }

    /// No point in scanning on
    var isFatal: Bool { self == .badKey || self == .noCredit }

    var spoken: String {
        switch self {
        case .badKey: return "Sir, Claude doesn't accept the API key, so I've stopped scanning. Please check it in Settings."
        case .noCredit: return "Sir, the Claude account has run out of credit, so I've stopped scanning."
        case .offline: return "Sir, I've lost the internet connection. I'll carry on as soon as it's back."
        case .busy: return "Sir, Claude is busy at the moment. I'll keep trying."
        }
    }
}

/// Decides when a problem is worth saying: fatal ones at once, hiccups only when they last – and only once.
struct ScanProblemTracker {
    private var failuresInARow = 0
    private var reported = false
    private let patience = 3

    mutating func succeeded() {
        failuresInARow = 0
        reported = false
    }

    /// - Returns: the problem if the user should hear about it now
    mutating func failed(_ problem: ScanProblem) -> ScanProblem? {
        failuresInARow += 1
        guard !reported, problem.isFatal || failuresInARow >= patience else { return nil }
        reported = true
        return problem
    }
}

/// How Jarvis opens when he has spotted something: "Hey sir, I spotted this …" – varied, so it doesn't sound canned
enum FindLead {
    private static let openers = ["I spotted", "have a look at", "I like", "don't miss"]
    private static let pluralItems: Set<String> = [
        "jeans", "pants", "trousers", "shorts", "chinos", "cargos", "joggers", "slacks", "overalls", "corduroys",
        "boots", "shoes", "sneakers", "loafers", "trainers", "sandals", "glasses", "sunglasses", "gloves", "socks",
    ]

    /// "this" or "these", judged by the item's last word
    static func pointer(for item: String) -> String {
        let last = item.lowercased().components(separatedBy: CharacterSet.letters.inverted).last { !$0.isEmpty } ?? ""
        return pluralItems.contains(last) ? "these" : "this"
    }

    /// - Parameters:
    ///   - address: "Sir, " / "Alex, " / "" (the user's setting)
    ///   - index: running number of the find, picks the wording
    static func text(address: String, item: String, index: Int) -> String {
        let name = address.trimmingCharacters(in: CharacterSet(charactersIn: ", "))
        let spokenName = name == "Sir" ? "sir" : name
        let greeting = spokenName.isEmpty ? "Hey, " : "Hey \(spokenName), "
        return "\(greeting)\(openers[abs(index) % openers.count]) \(pointer(for: item)) "
    }
}

/// A find as the home screen shows it
struct SpottedFind: Identifiable, Equatable {
    let id: UUID
    /// The saved item behind it (one item can be spotted twice)
    let itemId: UUID
    let title: String
    let line: String
    /// "about $40–60", empty for pieces picked for their looks
    let price: String
    let image: UIImage?
    let date: Date
}

/// Shows a find on the lock screen. The glasses may pause app audio while their camera streams,
/// so the voice alone is not enough when the phone is in the pocket.
enum FindNotifier {
    static func post(_ find: SpottedFind) {
        let content = UNMutableNotificationContent()
        content.title = find.title
        content.body = find.line
        // Does nothing without permission (the setup screen asks for it)
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "find-\(find.id.uuidString)", content: content, trigger: nil))
    }
}

/// Finds waiting for a quiet moment. Nothing is dropped just because someone was talking.
struct PendingFinds {
    private var waiting: [(text: String, since: Date)] = []
    /// Too old to be useful – the user has walked on (it stays in the finds list)
    private let validity: TimeInterval = 25
    /// In a busy shop somebody always talks – after this long Jarvis speaks anyway
    private let patience: TimeInterval = 8
    private let maxWaiting = 2

    mutating func add(_ text: String, now: Date = Date()) {
        waiting.append((text, now))
        if waiting.count > maxWaiting { waiting.removeFirst(waiting.count - maxWaiting) }
    }

    mutating func clear() { waiting = [] }

    /// The next find to speak, or nil if there is none or the conversation nearby should finish first
    mutating func next(othersTalking: Bool, now: Date = Date()) -> String? {
        waiting.removeAll { now.timeIntervalSince($0.since) > validity }
        guard let first = waiting.first, !othersTalking || now.timeIntervalSince(first.since) >= patience else { return nil }
        waiting.removeFirst()
        return first.text
    }
}
