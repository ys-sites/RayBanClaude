import Foundation

// MARK: - POV recording voice commands (local only)
//
// These are intercepted in SessionViewModel.handleUserSpeech BEFORE any Claude
// routing, so they never cost a Claude API request. Phrases are matched
// case-insensitively on the recognized transcript; "Jarvis" is optional because
// the wake-word path strips it before the text reaches the parser, while
// tap-to-talk keeps it. Only an exact start/stop/pause/resume/save/duration
// phrase matches — a sentence that merely contains the word "recording" does not.
//
// Privacy: a recording starts ONLY from one of these commands or from the
// Recording section's tap control. Nothing else in the app starts one.

enum POVRecordingCommand: Equatable {
    case start
    case stop
    case pause
    case resume
    case save
    case duration
}

enum RecordingCommand {
    /// Returns the recording command in `text`, or nil when the text is not a
    /// recording command (normal speech — route it to Claude as usual).
    static func parse(text: String) -> POVRecordingCommand? {
        let cleaned = text
            .lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "jarvis", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: ".", with: "")
            .replacingOccurrences(of: "!", with: "")
            .replacingOccurrences(of: "?", with: "")
            .trimmingCharacters(in: .whitespaces)
        // Collapse repeated spaces (e.g. "start  recording").
        let normalized = cleaned.split(separator: " ").joined(separator: " ")
        switch normalized {
        case "start recording", "start the recording", "begin recording":
            return .start
        case "stop recording", "stop the recording", "end recording":
            return .stop
        case "pause recording", "pause the recording":
            return .pause
        case "resume recording", "resume the recording", "continue recording":
            return .resume
        case "save the video", "save video", "save the recording", "save recording":
            return .save
        case "how long have we been recording", "how long are we recording",
             "how long have you been recording", "recording time", "how long is the recording":
            return .duration
        default:
            return nil
        }
    }
}
