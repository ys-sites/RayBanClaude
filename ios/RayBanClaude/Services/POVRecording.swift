import Foundation
import AVFoundation
import Combine
import Photos
import UIKit

// MARK: - POV Recording (JARVIS first-person video)
//
// Records one synchronized MP4 from three sources:
//   1. Video — the Ray-Ban Meta camera stream (compressed HEVC passthrough, as in
//      Meta's official CameraAccess sample) or the iPhone camera (H.264 re-encode).
//   2. Microphone — the exact PCM buffers already flowing to speech recognition
//      (the AVAudioEngine input tap in SpeechManager). No second mic session, so
//      nothing fights the Bluetooth HFP link.
//   3. JARVIS voice — the original synthesized WAV/MP3 captured in SpeechManager
//      right before playback. Never recorded acoustically through the glasses mic.
//
// Sync: one wall-clock origin (recording start). Video timestamps are rebased to
// the first frame (CameraAccess pattern, monotonic DTS clamp); audio presentation
// times are wall-clock elapsed minus paused time. Pauses are cut out of the file
// timeline on every track, so audio and video stay aligned across pause/resume.
//
// Privacy: recording starts only on an explicit user action (voice command or tap).
// The glasses' own recording indicator lights when the DAT stream starts — the app
// never suppresses it — and a red badge stays visible in the app while recording.
// Files stay in the app's Documents folder until the user explicitly exports or
// shares one.
//
// Background / lock: the Meta SDK ends the camera session when the app backgrounds
// (CameraAccess README), so a recording cannot survive the iPhone locking. The
// manager finalizes the file cleanly instead of losing it — see finalizeForBackground().

enum POVRecordingState: String, Equatable {
    case idle
    case recording
    case paused
}

/// Which microphone the recording should prefer. The recording always captures the
/// microphone the speech pipeline is actually using (the recognition tap) and labels
/// the file with the real route — this setting only steers the audio session the
/// same way Settings → Voice quality already does. `.automatic` changes nothing.
enum POVMicSource: String, Codable, CaseIterable, Identifiable {
    case automatic
    case glasses
    case iPhone

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .glasses: return "Glasses mic"
        case .iPhone: return "iPhone mic"
        }
    }

    /// Voice quality that routes the microphone this way (nil = leave it alone).
    var voiceQuality: VoiceQuality? {
        switch self {
        case .automatic: return nil
        case .glasses: return .standard
        case .iPhone: return .highQualityPhoneMic
        }
    }
}

/// Recording quality. The glasses stream is HEVC passthrough, so it always keeps
/// its native resolution; this setting controls the iPhone-camera re-encode and the
/// output bitrate cap used when re-encoding is involved.
enum POVQuality: String, Codable, CaseIterable, Identifiable {
    case high
    case medium
    case low

    var id: String { rawValue }

    var label: String {
        switch self {
        case .high: return "High (1080p)"
        case .medium: return "Medium (720p)"
        case .low: return "Low (480p)"
        }
    }

    /// iPhone re-encode size (width, height) and video bitrate.
    var iPhoneSize: (width: Int, height: Int) {
        switch self {
        case .high: return (1920, 1080)
        case .medium: return (1280, 720)
        case .low: return (854, 480)
        }
    }

    var iPhoneBitRate: Int {
        switch self {
        case .high: return 8_000_000
        case .medium: return 4_000_000
        case .low: return 2_000_000
        }
    }
}

/// One saved POV recording (metadata index; the file lives in Documents/POVRecordings).
struct POVRecording: Codable, Identifiable, Equatable {
    let id: UUID
    let fileName: String
    let startedAt: Date
    let duration: TimeInterval
    let videoSource: String
    let micLabel: String
    let jarvisIncluded: Bool
    let fileSize: Int
    /// Stopped by lock/background/disconnect instead of an explicit stop.
    let wasInterrupted: Bool
    let interruptionNote: String?

    var displayName: String {
        let day = POVRecordingManager.dayFormatter.string(from: startedAt)
        let time = POVRecordingManager.timeFormatter.string(from: startedAt)
        return "\(day) \(time)"
    }

    var durationLabel: String { POVRecordingManager.formatDuration(duration) }

    var sizeLabel: String {
        let mb = Double(fileSize) / 1_000_000
        return mb >= 1 ? String(format: "%.1f MB", mb) : "\(fileSize / 1000) KB"
    }
}

enum POVRecordingError: LocalizedError {
    case noVideoSource
    case cameraDidNotStart
    case writerFailed(String)
    case nothingRecorded
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVideoSource: return "No camera available for recording"
        case .cameraDidNotStart: return "The camera did not start – try again"
        case .writerFailed(let message): return "Recording failed: \(message)"
        case .nothingRecorded: return "Nothing was recorded"
        case .exportFailed(let message): return "Export failed: \(message)"
        }
    }
}

// MARK: - Manager

@MainActor
final class POVRecordingManager: ObservableObject {
    static let shared = POVRecordingManager()

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        return f
    }()

    static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()

    nonisolated static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    @Published private(set) var state: POVRecordingState = .idle
    @Published private(set) var elapsed: TimeInterval = 0
    /// Live microphone route label (from the audio session, refreshed on the timer tick).
    @Published private(set) var micLabel: String = "—"
    @Published private(set) var videoSourceLabel: String = "—"
    @Published private(set) var recordings: [POVRecording] = []
    @Published private(set) var storageBytes: Int = 0
    @Published private(set) var lastError: String?
    @Published private(set) var lastSaved: POVRecording?
    /// Why the recording paused on its own (disconnect, interruption) — shown in the UI.
    @Published private(set) var interruptionNote: String?

    @Published var micSource: POVMicSource = POVMicSource(rawValue: UserDefaults.standard.string(forKey: "POVRecordingMicSource") ?? "") ?? .automatic {
        didSet { UserDefaults.standard.set(micSource.rawValue, forKey: "POVRecordingMicSource") }
    }
    @Published var quality: POVQuality = POVQuality(rawValue: UserDefaults.standard.string(forKey: "POVRecordingQuality") ?? "") ?? .high {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "POVRecordingQuality") }
    }
    @Published var includeJarvisVoice: Bool = UserDefaults.standard.object(forKey: "POVRecordingIncludeJarvis") as? Bool ?? true {
        didSet { UserDefaults.standard.set(includeJarvisVoice, forKey: "POVRecordingIncludeJarvis") }
    }

    var isRecording: Bool { state == .recording }
    var isPaused: Bool { state == .paused }
    var isActive: Bool { state != .idle }
    /// True when this recording is using the glasses camera (checked before resuming).
    var recordingFromGlasses: Bool { videoSource == .rayBan }
    /// Voice quality from before the recording started — the SVM restores it on stop.
    var previousVoiceQuality: VoiceQuality?
    /// Called when an armed recording is aborted (camera never delivered a frame).
    /// The SVM uses it to release the camera/mic keep-alive flags.
    var onAborted: (() -> Void)?
    var elapsedLabel: String { Self.formatDuration(elapsed) }

    /// Elapsed time in words for a spoken answer ("1 minute and 23 seconds").
    var elapsedSpoken: String {
        let total = Int(elapsed.rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours) hour\(hours == 1 ? "" : "s")") }
        if minutes > 0 { parts.append("\(minutes) minute\(minutes == 1 ? "" : "s")") }
        if seconds > 0 || parts.isEmpty { parts.append("\(seconds) second\(seconds == 1 ? "" : "s")") }
        return parts.joined(separator: " and ")
    }

    var storageLabel: String {
        let mb = Double(storageBytes) / 1_000_000
        return mb >= 1000 ? String(format: "%.2f GB", mb / 1000) : String(format: "%.1f MB", mb)
    }

    private let writer = POVRecordingWriter()
    private var startDate: Date?
    private var videoSource: FrameSourceType = .iPhone
    private var elapsedTimer: Timer?
    private var cameraTimeoutTask: Task<Void, Never>?
    private var thumbnailCache: [UUID: UIImage] = [:]

    static var recordingsFolder: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("POVRecordings", isDirectory: true)
    }

    private static let indexFileName = "recordings.json"
    /// Give up arming if the camera produces no frame in this time.
    private let cameraStartTimeout: TimeInterval = 20

    init() {
        loadIndex()
        refreshStorage()
    }

    // MARK: - Control (called from UI / voice commands / SessionViewModel)

    /// Arms the writer; the file starts on the first video frame (CameraAccess pattern:
    /// start on the first keyframe so the track opens on a decodable frame).
    func start(videoSource: FrameSourceType, micLabel: String) {
        guard state == .idle else { return }
        lastError = nil
        lastSaved = nil
        interruptionNote = nil
        self.videoSource = videoSource
        self.videoSourceLabel = videoSource.shortLabel
        self.micLabel = micLabel
        let now = Date()
        startDate = now
        elapsed = 0
        writer.arm(videoSource: videoSource, quality: quality, includeJarvisVoice: includeJarvisVoice, startDate: now)
        state = .recording
        startElapsedTimer()
        cameraTimeoutTask?.cancel()
        cameraTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.state == .recording else { return }
            await self.abortArmedRecording(reason: POVRecordingError.cameraDidNotStart.errorDescription)
        }
    }

    func pause() {
        guard state == .recording else { return }
        writer.pause()
        state = .paused
    }

    func pauseForInterruption(reason: String) {
        guard state == .recording else { return }
        interruptionNote = reason
        pause()
    }

    func resume() {
        guard state == .paused else { return }
        writer.resume()
        interruptionNote = nil
        state = .recording
    }

    /// Stops and saves. Returns the saved recording, or nil when nothing was captured.
    @discardableResult
    func stop() async -> POVRecording? {
        guard state != .idle else { return nil }
        return await finish(interrupted: false, note: nil)
    }

    /// Stops without keeping the file (discards the partial recording).
    func discard() async {
        guard state != .idle else { return }
        cameraTimeoutTask?.cancel()
        cameraTimeoutTask = nil
        stopElapsedTimer()
        await writer.discard()
        resetToIdle()
    }

    /// Lock / background: the DAT session ends, so finalize now instead of losing the file.
    func finalizeForBackground() async -> POVRecording? {
        guard state != .idle else { return nil }
        return await finish(interrupted: true, note: "Stopped when the iPhone locked or the app went to the background")
    }

    private func finish(interrupted: Bool, note: String?) async -> POVRecording? {
        cameraTimeoutTask?.cancel()
        cameraTimeoutTask = nil
        stopElapsedTimer()
        let startedAt = startDate ?? Date()
        let duration = elapsed
        let url = await writer.finish()
        guard let url else {
            resetToIdle()
            lastError = POVRecordingError.nothingRecorded.errorDescription
            return nil
        }
        let saved = saveRecording(fileURL: url, startedAt: startedAt, duration: duration,
                                  interrupted: interrupted, note: note)
        resetToIdle()
        lastSaved = saved
        return saved
    }

    private func abortArmedRecording(reason: String?) async {
        cameraTimeoutTask?.cancel()
        cameraTimeoutTask = nil
        stopElapsedTimer()
        await writer.discard()
        resetToIdle()
        lastError = reason
        onAborted?()
    }

    private func resetToIdle() {
        startDate = nil
        elapsed = 0
        interruptionNote = nil
        state = .idle
    }

    // MARK: - Frame / audio hooks (called from RayBanManager, CameraManager, SpeechManager)

    /// Glasses HEVC sample buffer, forwarded from the DAT video-frame publisher.
    /// Same stream the AI visual analysis reads — no second camera session.
    func appendGlassesSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard state == .recording else { return }
        cameraTimeoutTask?.cancel()
        cameraTimeoutTask = nil
        writer.appendVideo(sampleBuffer, fromGlasses: true)
    }

    /// iPhone camera sample buffer, forwarded from the AVCapture session.
    func appendIPhoneSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard state == .recording else { return }
        cameraTimeoutTask?.cancel()
        cameraTimeoutTask = nil
        writer.appendVideo(sampleBuffer, fromGlasses: false)
    }

    /// Microphone PCM from the speech-recognition input tap (the mic the app is
    /// actually using). Buffers arrive on the audio thread; the writer is lock-guarded.
    func appendMicBuffer(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard state == .recording else { return }
        let samples = SpeechAudioChain.extractMonoFloatSamples(from: buffer)
        guard !samples.isEmpty else { return }
        let rate = buffer.format.sampleRate
        // Stream time from the tap's own clock keeps mic/audio sync sample-accurate
        // even when this buffer reaches us late; fall back to wall clock if the
        // AVAudioTime is unusable.
        let streamTime: Double
        if time.isSampleTimeValid, time.sampleRate > 0 {
            streamTime = Double(time.sampleTime) / time.sampleRate
        } else {
            streamTime = Date().timeIntervalSince(startDate ?? Date())
        }
        writer.appendMic(samples: samples, sampleRate: rate, streamTime: streamTime, receivedAt: Date())
    }

    /// One synthesized JARVIS utterance (exact WAV/MP3 from the speech pipeline,
    /// captured in SpeechManager right before playback starts).
    func appendJarvisAudio(_ data: Data, at date: Date) {
        guard state == .recording, includeJarvisVoice else { return }
        guard let pcm = POVRecordingWriter.decodeVoiceAudio(data) else { return }
        writer.appendJarvis(samples: pcm.samples, sampleRate: pcm.sampleRate, at: date)
    }

    // MARK: - Elapsed timer

    private func startElapsedTimer() {
        stopElapsedTimer()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let start = self.startDate, self.state == .recording else { return }
                self.elapsed = Date().timeIntervalSince(start) - self.writer.accumulatedPause
                self.micLabel = AudioSessionManager.shared.microphoneLabel
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }
}

// MARK: - Store (saved recordings index + storage + export)

extension POVRecordingManager {
    private var indexURL: URL? {
        Self.recordingsFolder?.appendingPathComponent(Self.indexFileName)
    }

    private func loadIndex() {
        guard let url = indexURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([POVRecording].self, from: data) else {
            recordings = []
            return
        }
        // Drop entries whose file is gone (e.g. deleted in Files).
        recordings = decoded.filter { recording in
            guard let folder = Self.recordingsFolder else { return false }
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent(recording.fileName).path)
        }
    }

    private func saveIndex() {
        guard let url = indexURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(recordings).write(to: url, options: .atomic)
    }

    private func saveRecording(fileURL: URL, startedAt: Date, duration: TimeInterval,
                               interrupted: Bool, note: String?) -> POVRecording? {
        guard let folder = Self.recordingsFolder else { return nil }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let id = UUID()
            let fileName = "\(id.uuidString).mp4"
            let destination = folder.appendingPathComponent(fileName)
            try FileManager.default.moveItem(at: fileURL, to: destination)
            let size = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? Int) ?? 0
            let recording = POVRecording(
                id: id, fileName: fileName, startedAt: startedAt, duration: duration,
                videoSource: videoSourceLabel, micLabel: micLabel,
                jarvisIncluded: includeJarvisVoice, fileSize: size,
                wasInterrupted: interrupted, interruptionNote: note)
            recordings.insert(recording, at: 0)
            saveIndex()
            refreshStorage()
            Task.detached(priority: .background) { [weak self] in
                await self?.generateThumbnail(for: recording, at: destination)
            }
            return recording
        } catch {
            lastError = POVRecordingError.writerFailed(error.localizedDescription).errorDescription
            return nil
        }
    }

    func delete(_ recording: POVRecording) {
        guard let folder = Self.recordingsFolder else { return }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(recording.fileName))
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(thumbFileName(for: recording)))
        recordings.removeAll { $0.id == recording.id }
        thumbnailCache.removeValue(forKey: recording.id)
        saveIndex()
        refreshStorage()
    }

    func refreshStorage() {
        guard let folder = Self.recordingsFolder else { storageBytes = 0; return }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        storageBytes = files.reduce(0) { sum, url in
            sum + ((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
    }

    func fileURL(for recording: POVRecording) -> URL? {
        Self.recordingsFolder?.appendingPathComponent(recording.fileName)
    }

    private func thumbFileName(for recording: POVRecording) -> String {
        "\(recording.id.uuidString)-thumb.jpg"
    }

    func thumbnail(for recording: POVRecording) -> UIImage? {
        if let cached = thumbnailCache[recording.id] { return cached }
        guard let folder = Self.recordingsFolder else { return nil }
        let url = folder.appendingPathComponent(thumbFileName(for: recording))
        guard let data = try? Data(contentsOf: url), let image = UIImage(data: data) else { return nil }
        thumbnailCache[recording.id] = image
        return image
    }

    private func generateThumbnail(for recording: POVRecording, at fileURL: URL) async {
        let asset = AVAsset(url: fileURL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 480, height: 480)
        do {
            let time = CMTime(seconds: min(1.0, max(0, recording.duration / 2)), preferredTimescale: 600)
            let cgImage = try await generator.image(at: time).image
            let image = UIImage(cgImage: cgImage)
            guard let folder = Self.recordingsFolder,
                  let data = image.jpegData(compressionQuality: 0.7) else { return }
            try? data.write(to: folder.appendingPathComponent(thumbFileName(for: recording)), options: .atomic)
            await MainActor.run { [weak self] in self?.thumbnailCache[recording.id] = image }
        } catch {
            // No thumbnail is fine — the gallery falls back to a placeholder.
        }
    }

    /// Saves a recording to the iPhone Photos library. Explicit user action only.
    func exportToPhotos(_ recording: POVRecording) async -> Bool {
        guard let url = fileURL(for: recording) else { return false }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            lastError = "Photos permission is needed to save the video"
            return false
        }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .video, fileURL: url, options: nil)
            }
            return true
        } catch {
            lastError = POVRecordingError.exportFailed(error.localizedDescription).errorDescription
            return false
        }
    }
}

// MARK: - Writer (AVAssetWriter; thread-safe, called from SDK / audio / main threads)

/// Owns the AVAssetWriter for one recording. All state behind one lock; appends are
/// cheap and never touch the UI. Follows Meta's CameraAccess sample: HEVC passthrough
/// for glasses frames (start on the first keyframe), AAC audio tracks, wall-clock
/// anchored presentation times, monotonic DTS clamp, silence gap-fill for mic gaps.
final class POVRecordingWriter: @unchecked Sendable {
    private let lock = NSLock()

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelAdaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var micInput: AVAssetWriterInput?
    private var jarvisInput: AVAssetWriterInput?

    private var outputURL: URL?
    private var videoSource: FrameSourceType = .iPhone
    private var quality: POVQuality = .high
    private var includeJarvisVoice = true
    private var startDate = Date()
    private var isStarted = false
    private var isFinished = false
    private var framesWritten = 0

    // Video timeline (CameraAccess pattern): rebase to the first frame's PTS, clamp DTS monotonic.
    private var videoOriginPTS: CMTime?
    private var videoTimescale: CMTimeScale = 600
    private var lastVideoDTS: CMTime?
    private var videoPauseOffset = CMTime.zero

    // Pause bookkeeping: paused time is cut out of every track's timeline.
    private var pausedAt: Date?
    private var _accumulatedPause: TimeInterval = 0
    var accumulatedPause: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return _accumulatedPause
    }

    // Mic timeline: anchored to the first buffer's stream time + wall arrival.
    private var micOriginStreamTime: Double?
    private var micOriginWallElapsed: TimeInterval?
    private var micLastPTS = CMTime.zero
    private var micFormat: AudioStreamBasicDescription?
    private var micSamplesWritten: Int64 = 0

    // JARVIS timeline: wall-clock PTS (playback start) minus paused time.
    private var jarvisFormat: AudioStreamBasicDescription?
    private var jarvisLastPTS = CMTime.zero

    private static let micSilenceGapThreshold: TimeInterval = 1.0
    private static let micSilenceGapCap: TimeInterval = 10.0
    private static let silenceSamplesPerBuffer = 1024

    func arm(videoSource: FrameSourceType, quality: POVQuality, includeJarvisVoice: Bool, startDate: Date) {
        lock.lock(); defer { lock.unlock() }
        resetLocked()
        self.videoSource = videoSource
        self.quality = quality
        self.includeJarvisVoice = includeJarvisVoice
        self.startDate = startDate
    }

    private func resetLocked() {
        writer = nil
        videoInput = nil
        pixelAdaptor = nil
        micInput = nil
        jarvisInput = nil
        outputURL = nil
        isStarted = false
        isFinished = false
        framesWritten = 0
        videoOriginPTS = nil
        videoTimescale = 600
        lastVideoDTS = nil
        videoPauseOffset = .zero
        pausedAt = nil
        _accumulatedPause = 0
        micOriginStreamTime = nil
        micOriginWallElapsed = nil
        micLastPTS = .zero
        micFormat = nil
        micSamplesWritten = 0
        jarvisFormat = nil
        jarvisLastPTS = .zero
    }

    func pause() {
        lock.lock(); defer { lock.unlock() }
        guard pausedAt == nil else { return }
        pausedAt = Date()
    }

    func resume() {
        lock.lock(); defer { lock.unlock() }
        guard let paused = pausedAt else { return }
        let gap = Date().timeIntervalSince(paused)
        _accumulatedPause += gap
        // Video timeline skips the pause too (offset in the video timescale).
        videoPauseOffset = CMTimeAdd(videoPauseOffset, CMTime(seconds: gap, preferredTimescale: videoTimescale))
        pausedAt = nil
    }

    // MARK: Video

    func appendVideo(_ sampleBuffer: CMSampleBuffer, fromGlasses: Bool) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        if !isStarted {
            // Glasses: start on the first HEVC keyframe so the track opens decodable.
            // iPhone: every pixel-buffer frame is usable.
            let canStart = fromGlasses ? sampleBuffer.isHEVCKeyframe() : CMSampleBufferGetImageBuffer(sampleBuffer) != nil
            guard canStart else { lock.unlock(); return }
            guard startWriterLocked(firstFrame: sampleBuffer, fromGlasses: fromGlasses) else { lock.unlock(); return }
        }
        let input = videoInput
        let adaptor = pixelAdaptor
        let origin = videoOriginPTS
        let offset = videoPauseOffset
        let lastDTS = lastVideoDTS
        lock.unlock()

        guard let input else { return }
        if fromGlasses {
            appendCompressedFrame(sampleBuffer, input: input, origin: origin, offset: offset, lastDTS: lastDTS)
        } else {
            appendPixelBufferFrame(sampleBuffer, input: input, adaptor: adaptor, origin: origin, offset: offset, lastDTS: lastDTS)
        }
    }

    private func startWriterLocked(firstFrame: CMSampleBuffer, fromGlasses: Bool) -> Bool {
        guard let formatDescription = CMSampleBufferGetFormatDescription(firstFrame) else { return false }
        let stamp = Date().timeIntervalSince1970
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pov_\(Int(stamp)).mp4")
        do {
            let newWriter = try AVAssetWriter(outputURL: url, fileType: .mp4)
            let video = AVAssetWriterInput(mediaType: .video, outputSettings: fromGlasses ? nil : iPhoneVideoSettings(), sourceFormatHint: fromGlasses ? formatDescription : nil)
            video.expectsMediaDataInRealTime = true
            guard newWriter.canAdd(video) else { return false }
            newWriter.add(video)
            var adaptor: AVAssetWriterInputPixelBufferAdaptor?
            if !fromGlasses {
                adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
            }
            var mic: AVAssetWriterInput?
            if let asbd = micFormat {
                mic = Self.audioInput(sampleRate: asbd.mSampleRate)
                if let mic, newWriter.canAdd(mic) { newWriter.add(mic) }
            }
            var jarvis: AVAssetWriterInput?
            if includeJarvisVoice, let asbd = jarvisFormat {
                jarvis = Self.audioInput(sampleRate: asbd.mSampleRate)
                if let jarvis, newWriter.canAdd(jarvis) { newWriter.add(jarvis) }
            }
            guard newWriter.startWriting() else { return false }
            newWriter.startSession(atSourceTime: .zero)
            writer = newWriter
            videoInput = video
            pixelAdaptor = adaptor
            micInput = mic
            jarvisInput = jarvis
            outputURL = url
            videoOriginPTS = CMSampleBufferGetPresentationTimeStamp(firstFrame)
            videoTimescale = videoOriginPTS?.timescale ?? 600
            isStarted = true
            return true
        } catch {
            return false
        }
    }

    private func iPhoneVideoSettings() -> [String: Any] {
        let size = quality.iPhoneSize
        return [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: quality.iPhoneBitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ] as [String: Any],
        ]
    }

    private func appendCompressedFrame(_ sampleBuffer: CMSampleBuffer, input: AVAssetWriterInput,
                                       origin: CMTime?, offset: CMTime, lastDTS: CMTime?) {
        guard let origin else { return }
        let sourcePTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let sourceDTS = CMSampleBufferGetDecodeTimeStamp(sampleBuffer)
        let originalDuration = CMSampleBufferGetDuration(sampleBuffer)
        let frameDuration = (originalDuration.isValid && originalDuration > .zero)
            ? originalDuration : CMTime(value: 1, timescale: 15)
        let isSync = sampleBuffer.isHEVCKeyframe()
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, let writer, writer.status != .failed, input.isReadyForMoreMediaData else { return }
        var dts = sourceDTS.isValid ? CMTimeSubtract(CMTimeSubtract(sourceDTS, origin), offset)
            : CMTimeSubtract(CMTimeSubtract(sourcePTS, origin), offset)
        if let last = lastVideoDTS {
            let floor = CMTimeAdd(last, frameDuration)
            if dts < floor { dts = floor }
        }
        var pts = CMTimeSubtract(CMTimeSubtract(sourcePTS, origin), offset)
        if pts < dts { pts = dts }
        var timing = CMSampleTimingInfo(duration: frameDuration, presentationTimeStamp: pts, decodeTimeStamp: dts)
        var adjusted: CMSampleBuffer?
        guard CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sampleBuffer,
                                                    sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                                    sampleBufferOut: &adjusted) == noErr,
              let adjusted else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(adjusted, createIfNecessary: true) as? [NSMutableDictionary],
           let dict = attachments.first {
            dict[kCMSampleAttachmentKey_NotSync] = !isSync
            dict[kCMSampleAttachmentKey_DependsOnOthers] = !isSync
        }
        if input.append(adjusted) {
            lastVideoDTS = dts
            framesWritten += 1
        }
    }

    private func appendPixelBufferFrame(_ sampleBuffer: CMSampleBuffer, input: AVAssetWriterInput,
                                        adaptor: AVAssetWriterInputPixelBufferAdaptor?,
                                        origin: CMTime?, offset: CMTime, lastDTS: CMTime?) {
        guard let origin, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let sourcePTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let originalDuration = CMSampleBufferGetDuration(sampleBuffer)
        let frameDuration = (originalDuration.isValid && originalDuration > .zero)
            ? originalDuration : CMTime(value: 1, timescale: 30)
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, let writer, writer.status != .failed, input.isReadyForMoreMediaData else { return }
        var pts = CMTimeSubtract(CMTimeSubtract(sourcePTS, origin), offset)
        if let last = lastVideoDTS {
            let floor = CMTimeAdd(last, frameDuration)
            if pts < floor { pts = floor }
        }
        if let adaptor {
            if adaptor.append(pixelBuffer, withPresentationTime: pts) {
                lastVideoDTS = pts
                framesWritten += 1
            }
        }
    }

    // MARK: Audio

    private static func audioInput(sampleRate: Double) -> AVAssetWriterInput {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: sampleRate,
            AVEncoderBitRateKey: 128_000,
        ]
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        return input
    }

    /// Microphone PCM from the recognition tap. `streamTime` is seconds on the tap's
    /// own clock (sampleTime / sampleRate); the first buffer anchors it to wall time.
    func appendMic(samples: [Float], sampleRate: Double, streamTime: Double, receivedAt: Date) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        let elapsed = receivedAt.timeIntervalSince(startDate) - _accumulatedPause
        if micOriginStreamTime == nil {
            micOriginStreamTime = streamTime
            micOriginWallElapsed = elapsed
        }
        guard let originStream = micOriginStreamTime, let originWall = micOriginWallElapsed else {
            lock.unlock(); return
        }
        // Presentation time: wall-clock elapsed at the moment this audio was captured.
        let ptsSeconds = originWall + (streamTime - originStream)
        let pts = CMTime(seconds: max(0, ptsSeconds), preferredTimescale: CMTimeScale(sampleRate))
        if micFormat == nil {
            micFormat = Self.monoFloatASBD(sampleRate: sampleRate)
            if isStarted, let writer, let input = Self.audioInput(sampleRate: sampleRate) as AVAssetWriterInput?,
               writer.canAdd(input) {
                writer.add(input)
                micInput = input
            }
        }
        let input = micInput
        let lastPTS = micLastPTS
        let shouldGapFill = pts.seconds - lastPTS.seconds > Self.micSilenceGapThreshold && lastPTS != .zero
        let format = micFormat
        lock.unlock()

        guard let input, let format else { return }
        if shouldGapFill {
            fillMicSilence(from: lastPTS, to: pts, format: format, input: input)
        }
        appendAudioSamples(samples, sampleRate: sampleRate, at: pts, format: format, input: input, track: .mic)
    }

    /// JARVIS voice PCM (decoded from the synthesized WAV/MP3). `date` is when
    /// playback started, so the voice lands in the file when it was heard.
    func appendJarvis(samples: [Float], sampleRate: Double, at date: Date) {
        lock.lock()
        guard !isFinished else { lock.unlock(); return }
        let pts = CMTime(seconds: max(0, date.timeIntervalSince(startDate) - _accumulatedPause),
                         preferredTimescale: CMTimeScale(sampleRate))
        if jarvisFormat == nil {
            jarvisFormat = Self.monoFloatASBD(sampleRate: sampleRate)
            if isStarted, let writer, includeJarvisVoice,
               let input = Self.audioInput(sampleRate: sampleRate) as AVAssetWriterInput?,
               writer.canAdd(input) {
                writer.add(input)
                jarvisInput = input
            }
        }
        let input = jarvisInput
        let format = jarvisFormat
        lock.unlock()
        guard let input, let format else { return }
        appendAudioSamples(samples, sampleRate: sampleRate, at: pts, format: format, input: input, track: .jarvis)
    }

    private enum AudioTrack { case mic, jarvis }

    private func appendAudioSamples(_ samples: [Float], sampleRate: Double, at pts: CMTime,
                                    format: AudioStreamBasicDescription, input: AVAssetWriterInput, track: AudioTrack) {
        guard let sampleBuffer = Self.audioSampleBuffer(samples: samples, sampleRate: sampleRate, at: pts, format: format) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished, let writer, writer.status != .failed, input.isReadyForMoreMediaData else { return }
        if input.append(sampleBuffer) {
            switch track {
            case .mic:
                micLastPTS = pts
                micSamplesWritten += Int64(samples.count)
            case .jarvis:
                jarvisLastPTS = pts
            }
        }
    }

    private func fillMicSilence(from lastPTS: CMTime, to pts: CMTime, format: AudioStreamBasicDescription, input: AVAssetWriterInput) {
        let gap = pts.seconds - lastPTS.seconds
        guard gap > 0 else { return }
        let capped = min(gap, Self.micSilenceGapCap)
        let sampleRate = format.mSampleRate
        let bufferDuration = Double(Self.silenceSamplesPerBuffer) / sampleRate
        var current = lastPTS.seconds
        let end = lastPTS.seconds + capped
        while current < end {
            let silence = [Float](repeating: 0, count: Self.silenceSamplesPerBuffer)
            let at = CMTime(seconds: current, preferredTimescale: CMTimeScale(sampleRate))
            guard let sb = Self.audioSampleBuffer(samples: silence, sampleRate: sampleRate, at: at, format: format) else { break }
            lock.lock()
            let ok = !isFinished && input.isReadyForMoreMediaData && input.append(sb)
            if ok { micLastPTS = at }
            lock.unlock()
            guard ok else { break }
            current += bufferDuration
        }
    }

    // MARK: Finish

    /// Finalizes the writer. Returns the temp file URL, or nil when nothing was recorded.
    func finish() async -> URL? {
        let (writer, url, started): (AVAssetWriter?, URL?, Bool) = {
            lock.lock(); defer { lock.unlock() }
            if pausedAt != nil {
                let gap = Date().timeIntervalSince(pausedAt!)
                _accumulatedPause += gap
                pausedAt = nil
            }
            isFinished = true
            return (self.writer, outputURL, isStarted)
        }()
        guard started, let writer, let url else {
            await discard()
            return nil
        }
        // Mark inputs finished under the writer lock: appends hold the same lock
        // while they call input.append, so no append can race markAsFinished.
        lock.lock()
        videoInput?.markAsFinished()
        micInput?.markAsFinished()
        jarvisInput?.markAsFinished()
        lock.unlock()
        await writer.finishWriting()
        guard writer.status == .completed, framesWritten > 0 else {
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    func discard() async {
        let url: URL? = {
            lock.lock(); defer { lock.unlock() }
            isFinished = true
            return outputURL
        }()
        if let url { try? FileManager.default.removeItem(at: url) }
        lock.lock(); resetLocked(); lock.unlock()
    }

    // MARK: - Helpers (pure, testable)

    /// Canonical mono-float ASBD for one audio track.
    static func monoFloatASBD(sampleRate: Double) -> AudioStreamBasicDescription {
        AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 32,
            mReserved: 0)
    }

    /// Builds a CMSampleBuffer from mono float PCM at a presentation time.
    static func audioSampleBuffer(samples: [Float], sampleRate: Double, at pts: CMTime,
                                  format: AudioStreamBasicDescription) -> CMSampleBuffer? {
        var formatCopy = format
        var formatDescription: CMFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &formatCopy,
                                             layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &formatDescription) == noErr,
              let formatDesc = formatDescription else { return nil }
        let numSamples = samples.count
        let dataSize = numSamples * Int(format.mBytesPerFrame)
        var blockBuffer: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil,
                                                blockLength: dataSize, blockAllocator: kCFAllocatorDefault,
                                                customBlockSource: nil, offsetToData: 0, dataLength: dataSize,
                                                flags: 0, blockBufferOut: &blockBuffer) == noErr,
              let blockBuf = blockBuffer else { return nil }
        let copyResult = samples.withUnsafeBytes { ptr -> OSStatus in
            guard let base = ptr.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: blockBuf, offsetIntoDestination: 0, dataLength: dataSize)
        }
        guard copyResult == noErr else { return nil }
        let duration = CMTime(value: CMTimeValue(numSamples), timescale: CMTimeScale(sampleRate))
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: blockBuf, dataReady: true,
                                   makeDataReadyCallback: nil, refcon: nil, formatDescription: formatDesc,
                                   sampleCount: numSamples, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                   sampleSizeEntryCount: 0, sampleSizeArray: nil,
                                   sampleBufferOut: &sampleBuffer) == noErr else { return nil }
        return sampleBuffer
    }

    /// Decodes one synthesized JARVIS utterance to mono float PCM.
    /// WAV (Kokoro / Apple, 16-bit mono) is parsed directly; anything else (e.g.
    /// ElevenLabs MP3) is decoded with AVAudioFile via a transient temp file.
    static func decodeVoiceAudio(_ data: Data) -> (samples: [Float], sampleRate: Double)? {
        if let wav = parseWAV(data) { return wav }
        return decodeWithAudioFile(data)
    }

    /// Parses a canonical 16-bit PCM WAV (what SpeechAudioChain.encodeWAV produces).
    static func parseWAV(_ data: Data) -> (samples: [Float], sampleRate: Double)? {
        guard data.count >= 44,
              data[0..<4] == Data("RIFF".utf8), data[8..<12] == Data("WAVE".utf8) else { return nil }
        var offset = 12
        var sampleRate: Double?
        var channels = 1
        var bitsPerSample = 16
        var audioData: Data?
        while offset + 8 <= data.count {
            let chunkID = data[offset..<offset + 4]
            let chunkSize = Int(data[offset + 4]) | (Int(data[offset + 5]) << 8)
                | (Int(data[offset + 6]) << 16) | (Int(data[offset + 7]) << 24)
            let bodyStart = offset + 8
            guard bodyStart + chunkSize <= data.count else { return nil }
            if chunkID == Data("fmt ".utf8), chunkSize >= 16 {
                let format = Int(data[bodyStart]) | (Int(data[bodyStart + 1]) << 8)
                guard format == 1 else { return nil } // PCM only
                channels = Int(data[bodyStart + 2]) | (Int(data[bodyStart + 3]) << 8)
                let rate = Int(data[bodyStart + 4]) | (Int(data[bodyStart + 5]) << 8)
                    | (Int(data[bodyStart + 6]) << 16) | (Int(data[bodyStart + 7]) << 24)
                sampleRate = Double(rate)
                bitsPerSample = Int(data[bodyStart + 14]) | (Int(data[bodyStart + 15]) << 8)
            } else if chunkID == Data("data".utf8) {
                audioData = data[bodyStart..<bodyStart + chunkSize]
            }
            offset = bodyStart + chunkSize + (chunkSize % 2)
        }
        guard let rate = sampleRate, let pcm = audioData, bitsPerSample == 16 else { return nil }
        let frameCount = pcm.count / (2 * max(1, channels))
        var samples = [Float]()
        samples.reserveCapacity(frameCount)
        pcm.withUnsafeBytes { (ptr: UnsafeRawBufferPointer) in
            let int16 = ptr.bindMemory(to: Int16.self)
            for i in 0..<frameCount {
                var sum: Float = 0
                for ch in 0..<channels {
                    sum += Float(Int16(littleEndian: int16[i * channels + ch]))
                }
                samples.append(sum / Float(channels) / Float(Int16.max))
            }
        }
        return (samples, rate)
    }

    private static func decodeWithAudioFile(_ data: Data) -> (samples: [Float], sampleRate: Double)? {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("jarvis_\(UUID().uuidString).audio")
        defer { try? FileManager.default.removeItem(at: temp) }
        do {
            try data.write(to: temp)
            let file = try AVAudioFile(forReading: temp)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                frameCapacity: AVAudioFrameCount(file.length)) else { return nil }
            try file.read(into: buffer)
            let samples = SpeechAudioChain.extractMonoFloatSamples(from: buffer)
            guard !samples.isEmpty else { return nil }
            return (samples, file.processingFormat.sampleRate)
        } catch {
            return nil
        }
    }
}

// MARK: - HEVC keyframe detection (CameraAccess sample)

extension CMSampleBuffer {
    /// True if any NAL unit in the buffer is an HEVC keyframe type (BLA 16–18, IDR 19–20, CRA 21).
    func isHEVCKeyframe() -> Bool {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(self) else { return false }
        let totalLength = CMBlockBufferGetDataLength(dataBuffer)
        var offset = 0
        while offset + 4 < totalLength {
            var nalLengthBE: UInt32 = 0
            guard CMBlockBufferCopyDataBytes(dataBuffer, atOffset: offset, dataLength: 4, destination: &nalLengthBE) == kCMBlockBufferNoErr else { break }
            let nalLength = Int(UInt32(bigEndian: nalLengthBE))
            offset += 4
            guard nalLength > 0, offset + nalLength <= totalLength else { break }
            var nalHeader: UInt8 = 0
            guard CMBlockBufferCopyDataBytes(dataBuffer, atOffset: offset, dataLength: 1, destination: &nalHeader) == kCMBlockBufferNoErr else { break }
            let nalUnitType = (nalHeader >> 1) & 0x3F
            if nalUnitType >= 16 && nalUnitType <= 21 { return true }
            offset += nalLength
        }
        return false
    }
}
