import Foundation

/// English-only text for errors shown in the UI (on screen or spoken).
///
/// `Error.localizedDescription` comes from the system or the Meta DAT SDK and is
/// localized in the app's development region — which used to be German
/// (`CFBundleDevelopmentRegion` was `de`), so users saw e.g.
/// "Alle gefundenen Geräte sind ausgeschaltet oder getrennt" on screen.
/// Only trust a description that is plain English; otherwise use the fixed
/// English fallback the call site supplies. Diagnostics (`print`) keep the
/// raw description — this helper is for user-visible strings only.
enum UserFacingError {
    /// Punctuation allowed alongside ASCII letters and digits: en/em dash,
    /// curly quotes, ellipsis, bullet, middle dot.
    private static let extraAllowed: Set<Unicode.Scalar> = ["–", "—", "‘", "’", "“", "”", "…", "•", "·"]

    static func isPlainEnglish(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { $0.isASCII || extraAllowed.contains($0) }
    }

    /// The error's own description when it is plain English, otherwise `fallback`.
    /// Never returns a non-English string.
    static func message(for error: Error, fallback: String) -> String {
        let description = error.localizedDescription
        return isPlainEnglish(description) ? description : fallback
    }
}
