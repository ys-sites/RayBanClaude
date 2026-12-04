import Foundation
import AVFoundation
import FluidAudio

/// Kokoro-82M text-to-speech on the iPhone (CoreML via FluidAudio's `KokoroAneManager`).
///
/// The model is NOT bundled with the app: it is downloaded once (Settings → Language & Voice)
/// into Application Support/fluidaudio (FluidAudio's default on iOS) and loaded from there afterwards.
/// Until then – and whenever loading or synthesis fails – the app speaks with the Apple voice.
@MainActor
final class KokoroSpeech: ObservableObject {
    static let shared = KokoroSpeech()

    enum State: Equatable {
        case notDownloaded
        case downloading(Double)
        /// Downloaded earlier, not loaded into memory yet
        case downloaded
        case loading
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .notDownloaded: return "Not downloaded"
            case .downloading(let fraction): return "Downloading … \(Int(fraction * 100)) %"
            case .downloaded: return "Downloaded"
            case .loading: return "Loading …"
            case .ready: return "Ready"
            case .failed(let message): return message
            }
        }
    }

    @Published private(set) var state: State

    private var manager: KokoroAneManager?
    private var loadTask: Task<Bool, Never>?
    /// Set after the first complete download – the files then stay in Application Support
    private static let downloadedKey = "KokoroModelDownloaded"

    private init() {
        state = UserDefaults.standard.bool(forKey: Self.downloadedKey) ? .downloaded : .notDownloaded
    }

    var isDownloaded: Bool {
        switch state {
        case .notDownloaded, .downloading: return false
        case .failed: return UserDefaults.standard.bool(forKey: Self.downloadedKey)
        case .downloaded, .loading, .ready: return true
        }
    }

    var isReady: Bool { state == .ready }

    /// Download the model (about 100 MB, once) and load it. Shows progress in `state`.
    func download(voice: String) {
        guard loadTask == nil else { return }
        state = .downloading(0)
        loadTask = Task { [weak self] in
            do {
                try await KokoroAneResourceDownloader.ensureModels { progress in
                    let fraction = progress.fractionCompleted
                    Task { @MainActor in KokoroSpeech.shared.downloadProgressed(fraction) }
                }
                UserDefaults.standard.set(true, forKey: Self.downloadedKey)
            } catch {
                print("[Kokoro] Download failed: \(error)")
                self?.state = .failed("Download failed – check the internet connection and try again")
                self?.loadTask = nil
                return false
            }
            self?.loadTask = nil
            return await self?.load(voice: voice) ?? false
        }
    }

    private func downloadProgressed(_ fraction: Double) {
        guard case .downloading = state else { return }
        state = .downloading(min(max(fraction, 0), 1))
    }

    /// Load the downloaded model into memory (a few seconds). Safe to call repeatedly.
    @discardableResult
    func load(voice: String) async -> Bool {
        if state == .ready { return true }
        guard isDownloaded else { return false }
        if let loadTask { return await loadTask.value }
        state = .loading
        let task = Task<Bool, Never> { [weak self] in
            do {
                // A blended preset must exist as a file before FluidAudio looks for it
                try await KokoroSpeech.ensureBlend(for: voice)
                let manager = KokoroAneManager(defaultVoice: voice)
                // Finds the cached models; fetches only small missing pieces (G2P, voice pack)
                try await manager.initialize(preloadVoices: [voice])
                self?.manager = manager
                self?.state = .ready
                return true
            } catch {
                print("[Kokoro] Loading failed: \(error)")
                self?.state = .failed("Could not load the voice – using the Apple voice")
                return false
            }
        }
        loadTask = task
        let ok = await task.value
        loadTask = nil
        return ok
    }

    /// Synthesize one piece of text → 24 kHz WAV processed through the preset's delivery planner
    /// and on-device mastering chain (formant-preserving pitch, warm-editorial EQ, de-ess, −16 LUFS).
    /// - Parameters:
    ///   - isFirstChunk: Adds subtle lead-in breath only on the opening streamed chunk.
    ///   - leadingPauseMs: Optional inter-sentence pause prepended to streamed continuation chunks.
    func synthesize(_ text: String, voice: String, speed: Double,
                    isFirstChunk: Bool = true, leadingPauseMs: Int = 0) async throws -> Data {
        guard let manager, state == .ready else { throw KokoroSpeechError.notReady }
        let preset = JarvisVoicePreset.preset(for: voice)
        let calibratedBase = speed * (preset?.defaultSpeed ?? 1.0)
        let clamped = min(max(calibratedBase, KokoroVoiceOption.speedRange.lowerBound), KokoroVoiceOption.speedRange.upperBound)
        try await Self.ensureBlend(for: voice)

        let cents = preset?.pitch.cents ?? 0
        let profile = preset?.audioProfile ?? .standard
        let timing = preset?.timing ?? .off

        var assembled: [Float] = []
        var sampleRate: Double = 24_000

        if timing.enabled {
            let segments = JarvisDeliveryPlanner.plan(text: text, baseSpeed: clamped, timing: timing)
            guard !segments.isEmpty else { return Data() }
            let leadMs = isFirstChunk ? timing.leadInMs : leadingPauseMs
            var addedLead = false
            for seg in segments {
                try Task.checkCancellation()
                let result = try await manager.synthesizeDetailed(text: seg.text, voice: voice, speed: Float(seg.speed))
                sampleRate = Double(result.sampleRate)
                if !addedLead {
                    addedLead = true
                    if leadMs > 0 {
                        assembled.append(contentsOf: [Float](repeating: 0, count: Int(sampleRate * Double(leadMs) / 1000.0)))
                    }
                }
                let trimmed = JarvisDeliveryPlanner.trimSilence(result.samples, sampleRate: sampleRate,
                                                                threshold: timing.trimThreshold, padMs: timing.trimPadMs)
                let faded = JarvisDeliveryPlanner.applyCosineFades(trimmed, sampleRate: sampleRate, fadeMs: timing.fadeMs)
                assembled.append(contentsOf: faded)
                if seg.gapAfterMs > 0 {
                    assembled.append(contentsOf: [Float](repeating: 0, count: Int(sampleRate * Double(seg.gapAfterMs) / 1000.0)))
                }
            }
        } else {
            let result = try await manager.synthesizeDetailed(text: text, voice: voice, speed: Float(clamped))
            sampleRate = Double(result.sampleRate)
            if leadingPauseMs > 0 {
                assembled.append(contentsOf: [Float](repeating: 0, count: Int(sampleRate * Double(leadingPauseMs) / 1000.0)))
            }
            assembled.append(contentsOf: result.samples)
        }

        guard !assembled.isEmpty else { return Data() }
        let finalSamples = assembled
        let finalRate = sampleRate
        // Offline AVAudioEngine mastering chain off the main thread
        return await Task.detached(priority: .userInitiated) {
            SpeechAudioChain.processToWAV(samples: finalSamples, sampleRate: finalRate,
                                          pitchCents: cents, profile: profile)
        }.value
    }

    // MARK: - Blended JARVIS & Butler presets

    /// Preset voice ids already verified/built on disk in this app session
    private static var builtPresets: Set<String> = []
    private static let versionKeyPrefix = "KokoroPresetVersion_"

    /// For any blended/stratified preset (`bm_jarvis`, `bm_jarvis_velvet`, `bm_jarvis_lvm`, `bm_butler`):
    /// ensures the British source voice packs exist (~0.5 MB each, once) and writes `<voice>.bin` atomically.
    private static func ensureBlend(for voice: String) async throws {
        guard let preset = JarvisVoicePreset.preset(for: voice) else { return }
        if builtPresets.contains(voice) { return }

        let repoDir = try await KokoroAneResourceDownloader.ensureModels()
        let target = repoDir.appendingPathComponent("\(voice).bin")
        let versionKey = Self.versionKeyPrefix + voice
        let storedVersion = UserDefaults.standard.integer(forKey: versionKey)
        if storedVersion == preset.recipeVersion, FileManager.default.fileExists(atPath: target.path) {
            builtPresets.insert(voice)
            return
        }

        let rows = KokoroAneConstants.voicePackRows
        let cols = KokoroAneConstants.voicePackCols
        let expectedCount = rows * cols
        var loadedPacks: [String: [Float]] = [:]
        for sourceVoice in preset.recipe.sourceVoices {
            let url = try await KokoroAneResourceDownloader.ensureVoicePack(sourceVoice, repoDirectory: repoDir)
            let pack = try KokoroAneVoicePack.load(from: url)
            guard pack.storage.count == expectedCount else { throw KokoroSpeechError.badVoicePack }
            loadedPacks[sourceVoice] = pack.storage
        }
        guard let storage = preset.buildStorage(from: loadedPacks, rows: rows, cols: cols) else {
            throw KokoroSpeechError.badVoicePack
        }
        // Validates the size before anything is written
        let pack = try KokoroAneVoicePack(storage: storage)
        try pack.binaryData.write(to: target, options: .atomic)
        UserDefaults.standard.set(preset.recipeVersion, forKey: versionKey)
        builtPresets.insert(voice)
    }

    /// Delete the downloaded model to free storage.
    func deleteModel() async {
        loadTask?.cancel()
        loadTask = nil
        await manager?.cleanup()
        manager = nil
        if let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: support.appendingPathComponent("fluidaudio"))
        }
        UserDefaults.standard.set(false, forKey: Self.downloadedKey)
        for preset in JarvisVoicePreset.all {
            UserDefaults.standard.removeObject(forKey: Self.versionKeyPrefix + preset.id)
        }
        Self.builtPresets.removeAll()
        state = .notDownloaded
    }

    /// Kokoro (English variant) only speaks English – other languages use the Apple voice.
    static func supports(languageCode: String) -> Bool {
        languageCode.lowercased().hasPrefix("en")
    }

    /// "First sentence" + "rest", so the first sentence can play while the rest is synthesized.
    static func splitFirstSentence(_ text: String) -> (first: String, rest: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var firstEnd: String.Index?
        trimmed.enumerateSubstrings(in: trimmed.startIndex..., options: [.bySentences, .substringNotRequired]) { _, range, _, stop in
            firstEnd = range.upperBound
            stop = true
        }
        guard let firstEnd, firstEnd < trimmed.endIndex else { return (trimmed, nil) }
        let head = String(trimmed[..<firstEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rest = String(trimmed[firstEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !head.isEmpty, !rest.isEmpty else { return (trimmed, nil) }
        return (head, rest)
    }
}

enum KokoroSpeechError: Error {
    case notReady
    case badVoicePack
}

/// Delegates offline pitch shifting + audio cleanup to `SpeechAudioChain`.
enum PitchShifter {
    static func wav(samples: [Float], sampleRate: Int, cents: Float) throws -> Data {
        SpeechAudioChain.processToWAV(samples: samples, sampleRate: Double(sampleRate), pitchCents: cents)
    }
}
