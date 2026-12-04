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

    /// Synthesize one piece of text → 24 kHz WAV. Throws if the model is not ready.
    func synthesize(_ text: String, voice: String, speed: Double) async throws -> Data {
        guard let manager, state == .ready else { throw KokoroSpeechError.notReady }
        let clamped = min(max(speed, KokoroVoiceOption.speedRange.lowerBound), KokoroVoiceOption.speedRange.upperBound)
        try await Self.ensureBlend(for: voice)
        let cents = KokoroVoiceOption.pitchCents(for: voice)
        guard cents != 0 else {
            return try await manager.synthesize(text: text, voice: voice, speed: Float(clamped))
        }
        let result = try await manager.synthesizeDetailed(text: text, voice: voice, speed: Float(clamped))
        let samples = result.samples
        let sampleRate = result.sampleRate
        // Pitch shift off the main thread (a few milliseconds per sentence)
        return try await Task.detached(priority: .userInitiated) {
            try PitchShifter.wav(samples: samples, sampleRate: sampleRate, cents: cents)
        }.value
    }

    // MARK: - Blended presets (Butler)

    /// Butler blend already written in this app session
    private static var blendReady = false

    /// For a blended preset: download the source voices (about 0.5 MB each, once) and write
    /// the weighted average of their style vectors as `bm_butler.bin` next to the other voice packs.
    private static func ensureBlend(for voice: String) async throws {
        guard voice == KokoroVoiceOption.butlerId, !blendReady else { return }
        // Returns the existing model folder without downloading again
        let repoDir = try await KokoroAneResourceDownloader.ensureModels()
        let target = repoDir.appendingPathComponent("\(voice).bin")
        let expectedCount = KokoroAneConstants.voicePackRows * KokoroAneConstants.voicePackCols
        var blend = [Float](repeating: 0, count: expectedCount)
        for source in KokoroVoiceOption.butlerBlend {
            let url = try await KokoroAneResourceDownloader.ensureVoicePack(source.voice, repoDirectory: repoDir)
            let pack = try KokoroAneVoicePack.load(from: url)
            guard pack.storage.count == expectedCount else { throw KokoroSpeechError.badVoicePack }
            for index in blend.indices {
                blend[index] += pack.storage[index] * source.weight
            }
        }
        // Validates the size before anything is written
        let pack = try KokoroAneVoicePack(storage: blend)
        try pack.binaryData.write(to: target, options: .atomic)
        blendReady = true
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
        Self.blendReady = false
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

/// Lowers (or raises) the pitch of synthesized speech without changing its speed,
/// with Apple's time-pitch unit rendered offline, and wraps the result as 16-bit WAV.
enum PitchShifter {
    /// Render in pieces of this many frames
    private static let chunkFrames: AVAudioFrameCount = 4096
    /// Extra render time so the unit's internal delay doesn't cut off the last syllable
    private static let tailSeconds = 0.15

    static func wav(samples: [Float], sampleRate: Int, cents: Float) throws -> Data {
        let shifted = cents == 0 ? samples : try shift(samples, sampleRate: sampleRate, cents: cents)
        return wavData(shifted, sampleRate: sampleRate)
    }

    private static func shift(_ samples: [Float], sampleRate: Int, cents: Float) throws -> [Float] {
        guard !samples.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let inputChannel = input.floatChannelData?[0] else { return samples }
        input.frameLength = AVAudioFrameCount(samples.count)
        for index in samples.indices { inputChannel[index] = samples[index] }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let pitch = AVAudioUnitTimePitch()
        pitch.pitch = cents
        engine.attach(player)
        engine.attach(pitch)
        engine.connect(player, to: pitch, format: format)
        engine.connect(pitch, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunkFrames)
        try engine.start()
        defer {
            player.stop()
            engine.stop()
        }
        player.scheduleBuffer(input, completionHandler: nil)
        player.play()

        guard let chunk = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunkFrames) else {
            return samples
        }
        let total = AVAudioFramePosition(samples.count) + AVAudioFramePosition(Double(sampleRate) * tailSeconds)
        var output: [Float] = []
        output.reserveCapacity(Int(total))
        while engine.manualRenderingSampleTime < total {
            let remaining = AVAudioFrameCount(total - engine.manualRenderingSampleTime)
            let status = try engine.renderOffline(min(chunkFrames, remaining), to: chunk)
            guard status == .success, let channel = chunk.floatChannelData?[0] else { break }
            output.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(chunk.frameLength)))
        }
        return output.isEmpty ? samples : output
    }

    /// 16-bit mono PCM WAV
    private static func wavData(_ samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(byteCount)
        for sample in samples {
            append(Int16(max(-1, min(1, sample)) * Float(Int16.max)))
        }
        return data
    }
}
