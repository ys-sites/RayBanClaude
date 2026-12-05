import Foundation
import UIKit

/// Bounded hardware metadata log. Image bytes and chat text are excluded.
final class CameraDiagnostics: @unchecked Sendable {
    static let shared = CameraDiagnostics()
    private let lock = NSLock()
    private var lines: [String] = []

    func log(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)"
        lock.lock()
        lines.append(line)
        if lines.count > 600 { lines.removeFirst(lines.count - 600) }
        lock.unlock()
        print("[Camera] \(line)")
    }

    func export() -> URL? {
        lock.lock()
        let text = lines.joined(separator: "\n")
        lock.unlock()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Jarvis-camera-diagnostics.txt")
        do { try text.write(to: url, atomically: true, encoding: .utf8); return url }
        catch { return nil }
    }
}

enum GlassesCaptureFailure: Error, Equatable {
    case notArmed, streamTimeout, sessionPausedByMeta, hingesClosed, permissionMissing, blackFrame, sessionInUse
    case sessionFailed(String), permissionCheckFailed
    case unknown(String)

    var message: String {
        switch self {
        case .notArmed: return "Sir, the glasses camera is not armed. Shall I try again?"
        case .streamTimeout: return "Sir, the glasses capture timed out before an image arrived. Shall I try again?"
        case .sessionPausedByMeta: return "Sir, Meta paused the glasses session. Resume it and try again."
        case .hingesClosed: return "Sir, please open the glasses temples and try again."
        case .permissionMissing: return "Sir, allow camera permission in the Meta AI app."
        case .blackFrame: return "Sir, the glasses returned a black frame. Shall I try again?"
        case .sessionInUse: return "Sir, the glasses are busy with another app — leave the Meta AI app and try again."
        case .sessionFailed(let detail): return "Sir, the glasses camera session failed to start. \(detail)"
        case .permissionCheckFailed: return "Sir, the glasses camera permission check failed — the glasses may be off or disconnected. Shall I try again?"
        case .unknown(let detail): return "Sir, the glasses capture failed. \(detail)"
        }
    }
}
