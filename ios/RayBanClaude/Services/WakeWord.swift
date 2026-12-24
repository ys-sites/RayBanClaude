import Foundation
import AVFoundation

/// Detects the wake word (“Hey Jarvis”, with “Hey Claude” kept as a fallback) in speech recognition text
/// and returns the rest of the sentence as the command.
enum WakeWord {
    struct Match: Equatable {
        /// The actual command starts here in the original text
        let commandStart: String.Index
    }

    /// Word sequences (already normalized: lowercase, no accents)
    static let phrases: [[String]] = [
        ["hey", "jarvis"], ["hi", "jarvis"], ["ok", "jarvis"], ["okay", "jarvis"], ["hello", "jarvis"],
        ["yo", "jarvis"], ["he", "jarvis"], ["hey", "jarves"], ["hey", "jarvas"], ["hey", "jarv"],
        ["hey", "javis"], ["hey", "charvis"], ["hey", "garvis"], ["jarvis"],
        ["hey", "claude"], ["hey", "cloud"], ["hey", "claud"], ["hey", "klaud"], ["hey", "clod"], ["hey", "klod"],
        ["hey", "claudi"], ["hey", "klaudi"],
        ["oye", "claude"], ["oye", "claud"], ["oye", "clod"], ["oye", "claudi"], ["ey", "claude"], ["ei", "claude"], ["hola", "claude"],
        ["hi", "claude"], ["hallo", "claude"], ["hello", "claude"], ["ok", "claude"], ["okay", "claude"], ["he", "claude"], ["hei", "claude"],
        ["claudi"], ["klaudi"], ["claudie"], ["klaudie"], ["clodi"], ["glaudi"],
    ]

    /// Helps the speech recognizer spell these words correctly
    static let contextualStrings = ["Hey Jarvis", "Jarvis", "Hey Claude", "Claude",
                                    "start thrifting", "stop thrifting", "thrift mode"]

    /// Display text in the app
    static let displayName = "“Hey Jarvis”"

    static func normalize(_ word: String) -> String {
        word.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US")).lowercased()
    }

    /// Earliest wake word in the text, or nil
    static func match(in text: String) -> Match? {
        var words: [(word: String, range: Range<String.Index>)] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { substring, range, _, _ in
            if let substring { words.append((normalize(substring), range)) }
        }
        for start in words.indices {
            for phrase in phrases where start + phrase.count <= words.count {
                let candidate = words[start..<(start + phrase.count)].map(\.word)
                if candidate == phrase {
                    return Match(commandStart: words[start + phrase.count - 1].range.upperBound)
                }
            }
        }
        return nil
    }

    /// Command after the wake word, without leading punctuation (“Hey Claude, what do you see?” → “what do you see?”)
    static func command(in text: String) -> String? {
        guard let match = match(in: text) else { return nil }
        let trimSet = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
        return String(text[match.commandStart...]).trimmingCharacters(in: trimSet)
    }
}

/// Short synthesized feedback sounds generated purely in code (no licensed audio):
/// - Hit found: bright, rising shimmer (< 250 ms, ~−12 dBFS)
/// - Saved: soft, warm two-note confirmation (< 270 ms, ~−12 dBFS)
/// - Scan sent: tiny damped micro-tick (< 35 ms, ~−12 dBFS)
/// - Wake word: crisp two-note listening chime (< 200 ms, ~−12 dBFS)
@MainActor
final class Chime {
    static let shared = Chime()
    private var player: AVAudioPlayer?

    private static let sampleRate = 44_100.0
    /// Target peak calibration ≈ −12 dBFS (10^(-12/20) ≈ 0.2512)
    private static let targetPeak: Double = 0.2512

    /// Wake word acknowledgement: clean rising fifth (G5 → D6, 190 ms, −12 dBFS)
    private let wakeWav = Chime.makeWakeChime()
    /// Hit found: bright, rising 3-note harmonic arpeggio (C6 → E6 → G6, 240 ms, −12 dBFS)
    private let findWav = Chime.makeHitFoundChime()
    /// Saved: soft, warm two-note confirmation (D5 → A5, 260 ms, −12 dBFS)
    private let savedWav = Chime.makeSavedChime()
    /// Scan sent: tiny damped percussive tick (28 ms, −12 dBFS)
    private let tickWav = Chime.makeScanTick()

    func play() { play(wakeWav, volume: 1.0) }

    func playFind() { play(findWav, volume: 1.0) }

    func playSaved() { play(savedWav, volume: 1.0) }

    func playTick() { play(tickWav, volume: 0.75) }

    private func play(_ data: Data, volume: Float) {
        do {
            let player = try AVAudioPlayer(data: data)
            player.volume = volume
            player.play()
            self.player = player
        } catch {
            print("[Chime] Playback failed: \(error)")
        }
    }

    // MARK: - Procedural sfx-generator recipes (under 300 ms each, calibrated to −12 dBFS)

    /// Bright rising shimmer: three overlapping harmonic bell notes (C6, E6, G6), 240 ms total
    private static func makeHitFoundChime() -> Data {
        let total = Int(sampleRate * 0.24)
        var buffer = [Double](repeating: 0, count: total)
        let notes: [(start: Double, duration: Double, freq: Double)] = [
            (0.00, 0.13, 1046.50), // C6
            (0.055, 0.14, 1318.51), // E6
            (0.11, 0.13, 1567.98), // G6
        ]
        for note in notes {
            addTone(to: &buffer, startSec: note.start, durationSec: note.duration,
                    freq: note.freq, overtone2: 0.28, overtone3: 0.08, attackSec: 0.004, decayRate: 18.0)
        }
        return encodeNormalizedWAV(buffer)
    }

    /// Soft two warm notes: gentle D5 → A5 ascending fifth with mellow timbre, 260 ms total
    private static func makeSavedChime() -> Data {
        let total = Int(sampleRate * 0.26)
        var buffer = [Double](repeating: 0, count: total)
        addTone(to: &buffer, startSec: 0.00, durationSec: 0.14,
                freq: 587.33, overtone2: 0.14, overtone3: 0.0, attackSec: 0.012, decayRate: 11.0) // D5
        addTone(to: &buffer, startSec: 0.095, durationSec: 0.165,
                freq: 880.00, overtone2: 0.12, overtone3: 0.0, attackSec: 0.014, decayRate: 10.5) // A5
        return encodeNormalizedWAV(buffer)
    }

    /// Tiny tick: short 28 ms damped glass/wood micro-click at 1850 Hz
    private static func makeScanTick() -> Data {
        let total = Int(sampleRate * 0.028)
        var buffer = [Double](repeating: 0, count: total)
        for i in 0..<total {
            let t = Double(i) / sampleRate
            let attack = min(1.0, t / 0.0015)
            let decay = exp(-t * 145.0)
            let body = sin(2.0 * .pi * 1850.0 * t) + 0.35 * sin(2.0 * .pi * 3700.0 * t)
            buffer[i] = body * attack * decay
        }
        return encodeNormalizedWAV(buffer)
    }

    /// Crisp listening chime (G5 → D6), 190 ms total
    private static func makeWakeChime() -> Data {
        let total = Int(sampleRate * 0.19)
        var buffer = [Double](repeating: 0, count: total)
        addTone(to: &buffer, startSec: 0.00, durationSec: 0.09,
                freq: 783.99, overtone2: 0.16, overtone3: 0.0, attackSec: 0.006, decayRate: 16.0)
        addTone(to: &buffer, startSec: 0.07, durationSec: 0.12,
                freq: 1174.66, overtone2: 0.18, overtone3: 0.0, attackSec: 0.006, decayRate: 15.0)
        return encodeNormalizedWAV(buffer)
    }

    private static func addTone(to buffer: inout [Double], startSec: Double, durationSec: Double,
                                freq: Double, overtone2: Double, overtone3: Double,
                                attackSec: Double, decayRate: Double) {
        let startIdx = Int(startSec * sampleRate)
        let count = Int(durationSec * sampleRate)
        let fadeOut = max(1, Int(0.012 * sampleRate))
        for i in 0..<count {
            let idx = startIdx + i
            guard idx >= 0, idx < buffer.count else { continue }
            let t = Double(i) / sampleRate
            let attack = min(1.0, t / max(attackSec, 0.001))
            let tailFade = min(1.0, Double(count - i) / Double(fadeOut))
            let env = attack * exp(-t * decayRate) * tailFade
            let wave = sin(2.0 * .pi * freq * t)
                + overtone2 * sin(2.0 * .pi * freq * 2.0 * t)
                + overtone3 * sin(2.0 * .pi * freq * 3.0 * t)
            buffer[idx] += wave * env
        }
    }

    /// Normalizes peak to −12 dBFS and writes 16-bit mono PCM WAV
    private static func encodeNormalizedWAV(_ buffer: [Double]) -> Data {
        let peak = buffer.reduce(0.0) { max($0, abs($1)) }
        let scale = peak > 1e-6 ? (targetPeak / peak) : 0.0
        var data = Data()
        data.reserveCapacity(44 + buffer.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let byteCount = UInt32(buffer.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate) * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(byteCount)
        for sample in buffer {
            let clamped = max(-1.0, min(1.0, sample * scale))
            append(Int16((clamped * Double(Int16.max)).rounded()))
        }
        return data
    }
}
