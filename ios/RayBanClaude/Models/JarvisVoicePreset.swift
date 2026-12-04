import Foundation

// MARK: - Reusable JARVIS Voice Preset & Delivery Planner (Kokoro-82M / FluidAudio)

/// Complete reusable voice identity preset for Kokoro-82M on iOS:
/// style-vector blending recipe (linear or length-stratified), speaking speed,
/// formant-preserving pitch settings, editorial EQ/dynamics chain, and butler cadence timing.
struct JarvisVoicePreset: Identifiable, Equatable, Sendable {
    struct VoiceWeight: Equatable, Sendable {
        let voice: String
        let weight: Float
    }

    enum VectorRecipe: Equatable, Sendable {
        case linear([VoiceWeight])
        /// Adapts blend weights across Kokoro's phoneme-length buckets (rows 0..<510):
        /// crisp RP articulation on short replies, poised low-mid authority on longer briefings.
        case stratified(short: [VoiceWeight], mid: [VoiceWeight], long: [VoiceWeight])

        var sourceVoices: [String] {
            var seen = Set<String>()
            var ordered: [String] = []
            let lists: [[VoiceWeight]]
            switch self {
            case .linear(let w): lists = [w]
            case .stratified(let s, let m, let l): lists = [s, m, l]
            }
            for list in lists {
                for item in list where seen.insert(item.voice).inserted {
                    ordered.append(item.voice)
                }
            }
            return ordered
        }
    }

    struct PitchConfig: Equatable, Sendable {
        /// Pitch shift in cents (100 = 1 semitone). Small values (-15...-25) stay clean and natural.
        let cents: Float
        /// AVAudioUnitTimePitch overlap (3...32). Higher overlap (16) preserves vocal formants and crispness.
        let overlap: Float
    }

    struct AudioProcessingProfile: Equatable, Sendable {
        let highPassHz: Float
        let warmthHz: Float
        let warmthGainDB: Float
        let warmthBandwidth: Float
        let mudCutHz: Float
        let mudCutGainDB: Float
        let mudCutBandwidth: Float
        let presenceHz: Float
        let presenceGainDB: Float
        let presenceBandwidth: Float
        let deEssPrimaryHz: Float
        let deEssPrimaryGainDB: Float
        let deEssUpperHz: Float
        let deEssUpperGainDB: Float
        let enableGentleCompression: Bool
        let targetLUFS: Double
        let pitchOverlap: Float

        var usesEditorialEQ: Bool {
            abs(warmthGainDB) > 0.05 || abs(mudCutGainDB) > 0.05 || abs(presenceGainDB) > 0.05
        }

        /// Standard cleanup chain used by stock Kokoro voices, legacy Butler, and Apple TTS
        static let standard = AudioProcessingProfile(
            highPassHz: 80,
            warmthHz: 165, warmthGainDB: 0, warmthBandwidth: 1.0,
            mudCutHz: 380, mudCutGainDB: 0, mudCutBandwidth: 0.9,
            presenceHz: 3_100, presenceGainDB: 0, presenceBandwidth: 1.0,
            deEssPrimaryHz: 6_500, deEssPrimaryGainDB: -3.5,
            deEssUpperHz: 8_500, deEssUpperGainDB: -2.0,
            enableGentleCompression: false,
            targetLUFS: -16.0,
            pitchOverlap: 8.0
        )

        /// Tailored warm-editorial vocal mastering (reusing ys-sites/video audio engineering targets):
        /// clean 80 Hz HPF, subtle chest presence, mud cut for open-ear glasses, RP consonant clarity,
        /// silky de-ess, gentle 1.8:1 vocal glue compression, and -16 LUFS / -1 dBFS limiting.
        static let cinematicJarvis = AudioProcessingProfile(
            highPassHz: 80,
            warmthHz: 165, warmthGainDB: 1.4, warmthBandwidth: 1.0,
            mudCutHz: 380, mudCutGainDB: -1.2, mudCutBandwidth: 0.85,
            presenceHz: 3_100, presenceGainDB: 1.6, presenceBandwidth: 0.95,
            deEssPrimaryHz: 6_500, deEssPrimaryGainDB: -3.2,
            deEssUpperHz: 8_500, deEssUpperGainDB: -1.8,
            enableGentleCompression: true,
            targetLUFS: -16.0,
            pitchOverlap: 16.0
        )
    }

    struct DeliveryTiming: Equatable, Sendable {
        let enabled: Bool
        let leadInMs: Int
        let sentenceGapMs: Int
        let sirGapMs: Int
        let witPivotGapMs: Int
        let clauseGapMs: Int
        /// Minimum words required on BOTH sides of a comma before splitting (prevents clipping ", sir.")
        let minClauseWords: Int
        let openingSpeedMult: Double
        let bodySpeedMult: Double
        let witSpeedMult: Double
        let terminalSpeedMult: Double
        let trimThreshold: Float
        let trimPadMs: Int
        let fadeMs: Double

        static let off = DeliveryTiming(
            enabled: false, leadInMs: 0, sentenceGapMs: 0, sirGapMs: 0, witPivotGapMs: 0,
            clauseGapMs: 0, minClauseWords: 99, openingSpeedMult: 1.0, bodySpeedMult: 1.0,
            witSpeedMult: 1.0, terminalSpeedMult: 1.0, trimThreshold: 0.004, trimPadMs: 12, fadeMs: 5.0
        )

        /// Refined JARVIS butler delivery: keeps vocatives (", sir.") intact inside full sentences,
        /// adds poised inter-sentence beats and dry-wit timing, and eases softly into the terminal clause.
        static let cinematicButler = DeliveryTiming(
            enabled: true, leadInMs: 50, sentenceGapMs: 240, sirGapMs: 270, witPivotGapMs: 340,
            clauseGapMs: 135, minClauseWords: 5, openingSpeedMult: 0.98, bodySpeedMult: 0.99,
            witSpeedMult: 0.96, terminalSpeedMult: 0.95, trimThreshold: 0.004, trimPadMs: 12, fadeMs: 5.0
        )

        /// Upstream broduer/Jarvis LVM (Apache-2.0) cadence with vocative protection
        static let lvmMeasured = DeliveryTiming(
            enabled: true, leadInMs: 60, sentenceGapMs: 240, sirGapMs: 240, witPivotGapMs: 260,
            clauseGapMs: 130, minClauseWords: 4, openingSpeedMult: 0.99, bodySpeedMult: 1.00,
            witSpeedMult: 0.98, terminalSpeedMult: 0.96, trimThreshold: 0.004, trimPadMs: 12, fadeMs: 5.0
        )
    }

    let id: String
    let displayName: String
    let subtitle: String
    /// Bump when changing a recipe so cached `<id>.bin` files regenerate cleanly on-device
    let recipeVersion: Int
    let recipe: VectorRecipe
    let defaultSpeed: Double
    let pitch: PitchConfig
    let audioProfile: AudioProcessingProfile
    let timing: DeliveryTiming

    // MARK: - Canonical Presets

    /// Primary cinematic JARVIS preset (Stratified British authority + dynamic butler cadence + editorial EQ)
    static let cinematicId = "bm_jarvis"
    /// Warmer conversational JARVIS preset (4-voice Dry-Wit Velvet with 10% Fable inflection)
    static let velvetId = "bm_jarvis_velvet"
    /// Verified community Apache-2.0 broduer/Jarvis Prime vector (55% Lewis + 30% Daniel + 15% George)
    static let lvmPrimeId = "bm_jarvis_lvm"
    /// Legacy Butler preset preserved intact as fallback
    static let legacyButlerId = "bm_butler"

    static let cinematic = JarvisVoicePreset(
        id: cinematicId,
        displayName: "JARVIS – UK, cinematic (recommended)",
        subtitle: "Stratified British authority, poised butler cadence & warm-editorial mastering.",
        recipeVersion: 2,
        recipe: .stratified(
            short: [
                VoiceWeight(voice: "bm_daniel", weight: 0.40),
                VoiceWeight(voice: "bm_lewis", weight: 0.35),
                VoiceWeight(voice: "bm_george", weight: 0.20),
                VoiceWeight(voice: "bm_fable", weight: 0.05),
            ],
            mid: [
                VoiceWeight(voice: "bm_lewis", weight: 0.48),
                VoiceWeight(voice: "bm_daniel", weight: 0.30),
                VoiceWeight(voice: "bm_george", weight: 0.15),
                VoiceWeight(voice: "bm_fable", weight: 0.07),
            ],
            long: [
                VoiceWeight(voice: "bm_lewis", weight: 0.54),
                VoiceWeight(voice: "bm_daniel", weight: 0.28),
                VoiceWeight(voice: "bm_george", weight: 0.18),
            ]
        ),
        defaultSpeed: 0.97,
        pitch: PitchConfig(cents: -25, overlap: 16.0),
        audioProfile: .cinematicJarvis,
        timing: .cinematicButler
    )

    static let velvetWit = JarvisVoicePreset(
        id: velvetId,
        displayName: "JARVIS – Velvet Wit (UK, warmer)",
        subtitle: "4-voice Lewis/Daniel/George/Fable blend with subtle dry-wit inflection.",
        recipeVersion: 2,
        recipe: .linear([
            VoiceWeight(voice: "bm_lewis", weight: 0.46),
            VoiceWeight(voice: "bm_daniel", weight: 0.28),
            VoiceWeight(voice: "bm_george", weight: 0.16),
            VoiceWeight(voice: "bm_fable", weight: 0.10),
        ]),
        defaultSpeed: 0.97,
        pitch: PitchConfig(cents: -15, overlap: 16.0),
        audioProfile: .cinematicJarvis,
        timing: .cinematicButler
    )

    static let lvmPrime = JarvisVoicePreset(
        id: lvmPrimeId,
        displayName: "Jarvis LVM Prime – UK (Apache-2.0)",
        subtitle: "broduer/Jarvis Prime vector (55% Lewis, 30% Daniel, 15% George) with measured pacing.",
        recipeVersion: 2,
        recipe: .linear([
            VoiceWeight(voice: "bm_lewis", weight: 0.55),
            VoiceWeight(voice: "bm_daniel", weight: 0.30),
            VoiceWeight(voice: "bm_george", weight: 0.15),
        ]),
        defaultSpeed: 1.00,
        pitch: PitchConfig(cents: 0, overlap: 8.0),
        audioProfile: .standard,
        timing: .lvmMeasured
    )

    static let legacyButler = JarvisVoicePreset(
        id: legacyButlerId,
        displayName: "Butler (Legacy) – UK, male (fallback)",
        subtitle: "Original George + Lewis + Daniel blend at −90 cents.",
        recipeVersion: 1,
        recipe: .linear([
            VoiceWeight(voice: "bm_george", weight: 0.40),
            VoiceWeight(voice: "bm_lewis", weight: 0.30),
            VoiceWeight(voice: "bm_daniel", weight: 0.30),
        ]),
        defaultSpeed: 1.00,
        pitch: PitchConfig(cents: -90, overlap: 8.0),
        audioProfile: .standard,
        timing: .off
    )

    static let all: [JarvisVoicePreset] = [cinematic, velvetWit, lvmPrime, legacyButler]

    static func preset(for voiceId: String) -> JarvisVoicePreset? {
        all.first { $0.id == voiceId }
    }

    // MARK: - Style-Vector Computation (510 x 256 Float32 FluidAudio layout)

    /// Builds the flattened Float32 voice pack buffer from loaded source packs.
    func buildStorage(from sourcePacks: [String: [Float]], rows: Int, cols: Int) -> [Float]? {
        let expected = rows * cols
        for name in recipe.sourceVoices {
            guard let buf = sourcePacks[name], buf.count == expected else { return nil }
        }
        switch recipe {
        case .linear(let weights):
            return Self.weightedSum(weights, packs: sourcePacks, count: expected)
        case .stratified(let shortW, let midW, let longW):
            guard let vShort = Self.weightedSum(shortW, packs: sourcePacks, count: expected),
                  let vMid = Self.weightedSum(midW, packs: sourcePacks, count: expected),
                  let vLong = Self.weightedSum(longW, packs: sourcePacks, count: expected) else { return nil }
            var out = [Float](repeating: 0, count: expected)
            for row in 0..<rows {
                let offset = row * cols
                if row <= 40 {
                    for c in 0..<cols { out[offset + c] = vShort[offset + c] }
                } else if row < 80 {
                    let t = Float(0.5 * (1.0 - cos(.pi * Double(row - 40) / 40.0)))
                    let inv = 1.0 - t
                    for c in 0..<cols { out[offset + c] = inv * vShort[offset + c] + t * vMid[offset + c] }
                } else if row <= 150 {
                    for c in 0..<cols { out[offset + c] = vMid[offset + c] }
                } else if row < 210 {
                    let t = Float(0.5 * (1.0 - cos(.pi * Double(row - 150) / 60.0)))
                    let inv = 1.0 - t
                    for c in 0..<cols { out[offset + c] = inv * vMid[offset + c] + t * vLong[offset + c] }
                } else {
                    for c in 0..<cols { out[offset + c] = vLong[offset + c] }
                }
            }
            return out
        }
    }

    private static func weightedSum(_ weights: [VoiceWeight], packs: [String: [Float]], count: Int) -> [Float]? {
        let total = weights.reduce(Float(0)) { $0 + $1.weight }
        guard total > 0 else { return nil }
        var out = [Float](repeating: 0, count: count)
        for item in weights {
            guard let src = packs[item.voice], src.count == count else { return nil }
            let scale = item.weight / total
            for i in 0..<count { out[i] += src[i] * scale }
        }
        return out
    }
}

// MARK: - Prosody-Aware Delivery Planner (Streaming-Safe)

enum JarvisDeliveryPlanner {
    struct Segment: Equatable, Sendable {
        let text: String
        let speed: Double
        let gapAfterMs: Int
    }

    private static let maxSegments = 10
    private static let sentenceEnd: Set<Character> = [".", "!", "?", "…"]
    private static let clauseEnd: Set<Character> = [",", ";", ":", "—"]
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "sr", "jr", "st", "no", "vs", "e.g", "i.e",
    ]
    private static let witPivots = ["though ", "however", "actually", "still,", "i suspect", "though i"]

    /// Builds a clause/sentence synthesis plan preserving vocatives (", sir.") intact.
    static func plan(text: String, baseSpeed: Double, timing: JarvisVoicePreset.DeliveryTiming) -> [Segment] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        guard timing.enabled else {
            return [Segment(text: trimmed, speed: clampSpeed(baseSpeed), gapAfterMs: 0)]
        }

        let units = mergeOverflow(splitUnits(trimmed, minClauseWords: timing.minClauseWords))
        guard !units.isEmpty else { return [] }

        return units.enumerated().map { idx, unit in
            let low = unit.lowercased()
            let nextLow = (idx + 1 < units.count) ? units[idx + 1].lowercased() : ""
            let isLast = idx == units.count - 1

            let mult: Double
            if units.count == 1 {
                mult = timing.openingSpeedMult
            } else if idx == 0 {
                mult = timing.openingSpeedMult
            } else if isLast {
                mult = timing.terminalSpeedMult
            } else if witPivots.contains(where: { low.hasPrefix($0) }) {
                mult = timing.witSpeedMult
            } else {
                mult = timing.bodySpeedMult
            }

            let gap: Int
            if isLast {
                gap = 0
            } else if let lastChar = unit.last, sentenceEnd.contains(lastChar) {
                if witPivots.contains(where: { nextLow.hasPrefix($0) }) {
                    gap = timing.witPivotGapMs
                } else if low.hasSuffix("sir.") || low.hasSuffix("sir?") || low.hasSuffix("sir!") {
                    gap = timing.sirGapMs
                } else {
                    gap = timing.sentenceGapMs
                }
            } else {
                gap = timing.clauseGapMs
            }

            return Segment(text: unit, speed: clampSpeed(baseSpeed * mult), gapAfterMs: gap)
        }
    }

    /// Computes the inter-sentence pause between streamed chunk 1 (`first`) and chunk 2 (`rest`).
    static func streamingBridgeGapMs(after firstSentence: String, before nextChunk: String,
                                     timing: JarvisVoicePreset.DeliveryTiming) -> Int {
        guard timing.enabled else { return 0 }
        let prevLow = firstSentence.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let nextLow = nextChunk.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if witPivots.contains(where: { nextLow.hasPrefix($0) }) {
            return timing.witPivotGapMs
        }
        if prevLow.hasSuffix("sir.") || prevLow.hasSuffix("sir?") || prevLow.hasSuffix("sir!") {
            return timing.sirGapMs
        }
        return timing.sentenceGapMs
    }

    /// Trims Kokoro's internal leading/trailing near-silence so inserted pauses stay crisp and never drag.
    static func trimSilence(_ samples: [Float], sampleRate: Double, threshold: Float = 0.004, padMs: Int = 12) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return samples }
        guard let firstLoud = samples.firstIndex(where: { abs($0) > threshold }),
              let lastLoud = samples.lastIndex(where: { abs($0) > threshold }) else {
            return []
        }
        let pad = Int(sampleRate * Double(padMs) / 1000.0)
        let start = max(0, firstLoud - pad)
        let end = min(samples.count - 1, lastLoud + pad)
        guard start <= end else { return [] }
        return Array(samples[start...end])
    }

    /// Applies short cosine fade-in / fade-out (5 ms) so spliced clauses never click.
    static func applyCosineFades(_ samples: [Float], sampleRate: Double, fadeMs: Double = 5.0) -> [Float] {
        guard samples.count > 4, sampleRate > 0 else { return samples }
        let n = min(Int(sampleRate * fadeMs / 1000.0), samples.count / 2)
        guard n > 0 else { return samples }
        var out = samples
        let denom = Double(max(1, n - 1))
        for i in 0..<n {
            let gain = Float(0.5 * (1.0 - cos(.pi * Double(i) / denom)))
            out[i] *= gain
            out[out.count - 1 - i] *= gain
        }
        return out
    }

    // MARK: - Helpers

    private static func splitUnits(_ text: String, minClauseWords: Int) -> [String] {
        let chars = Array(text)
        let n = chars.count
        var units: [String] = []
        var start = 0
        var i = 0

        while i < n {
            let ch = chars[i]
            if sentenceEnd.contains(ch), !isDecimalOrAbbreviation(chars, index: i) {
                var end = i + 1
                while end < n, sentenceEnd.contains(chars[end]) { end += 1 }
                if end >= n || chars[end] == " " {
                    let piece = String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !piece.isEmpty { units.append(piece) }
                    start = end
                    i = end
                    continue
                }
            } else if clauseEnd.contains(ch) {
                if i + 1 >= n || chars[i + 1] == " " {
                    let left = String(chars[start...i]).trimmingCharacters(in: .whitespacesAndNewlines)
                    // Look ahead to the next sentence stop to ensure neither side is a tiny vocative (", sir.")
                    var stopIdx = i + 1
                    while stopIdx < n, !sentenceEnd.contains(chars[stopIdx]) { stopIdx += 1 }
                    let right = String(chars[min(i + 1, n)..<stopIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if wordCount(left) >= minClauseWords && wordCount(right) >= minClauseWords {
                        units.append(left)
                        start = i + 1
                        i += 1
                        continue
                    }
                }
            }
            i += 1
        }
        if start < n {
            let tail = String(chars[start..<n]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { units.append(tail) }
        }
        return units
    }

    private static func isDecimalOrAbbreviation(_ chars: [Character], index: Int) -> Bool {
        guard chars[index] == "." else { return false }
        let before = String(chars[..<index]).trimmingCharacters(in: .whitespaces)
        guard !before.isEmpty else { return true }
        let lastWord = before.split(separator: " ").last.map { String($0).lowercased() } ?? ""
        if abbreviations.contains(lastWord) { return true }
        if lastWord.count == 1, lastWord.first?.isLetter == true { return true }
        if before.last?.isNumber == true, index + 1 < chars.count, chars[index + 1].isNumber {
            return true
        }
        return false
    }

    private static func wordCount(_ s: String) -> Int {
        s.split(whereSeparator: \.isWhitespace).count
    }

    private static func mergeOverflow(_ units: [String]) -> [String] {
        guard units.count > maxSegments else { return units }
        var kept = Array(units.prefix(maxSegments - 1))
        kept.append(units[(maxSegments - 1)...].joined(separator: " "))
        return kept
    }

    private static func clampSpeed(_ value: Double) -> Double {
        min(max(value, KokoroVoiceOption.speedRange.lowerBound), KokoroVoiceOption.speedRange.upperBound)
    }
}
