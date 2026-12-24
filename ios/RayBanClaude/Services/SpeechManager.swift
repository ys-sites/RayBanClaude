import Foundation
import Speech
import AVFoundation

// MARK: - ElevenLabs voices (optional, paid)

struct ElevenLabsVoice: Identifiable, Hashable {
    let id: String
    let name: String
    let description: String

    /// With the eleven_flash_v2_5 model, all voices also speak German.
    static let allVoices: [ElevenLabsVoice] = [
        ElevenLabsVoice(id: "XB0fDUnXU5powFXDhCwa", name: "Charlotte", description: "Warm, female"),
        ElevenLabsVoice(id: "21m00Tcm4TlvDq8ikWAM", name: "Rachel", description: "Calm, female"),
        ElevenLabsVoice(id: "EXAVITQu4vr4xnSDxMaL", name: "Sarah", description: "Soft, female"),
        ElevenLabsVoice(id: "MF3mGyEYCl7XYWbV9V6O", name: "Elli", description: "Young, female"),
        ElevenLabsVoice(id: "29vD33N1CtxCmqQRPOHJ", name: "Drew", description: "Balanced, male"),
        ElevenLabsVoice(id: "2EiwWnXFnvU5JabPnv8n", name: "Clyde", description: "Deep, male"),
        ElevenLabsVoice(id: "TxGEqnHWrfWFTfGW9XjX", name: "Josh", description: "Young, male"),
        ElevenLabsVoice(id: "pNInz6obpgDQGcFmaJgB", name: "Adam", description: "Clear, male"),
    ]

    static func voice(for id: String) -> ElevenLabsVoice {
        allVoices.first { $0.id == id } ?? allVoices[0]
    }
}

/// Direct ElevenLabs call from the iPhone (gateway mode only; in channel mode the PC generates the audio)
struct ElevenLabsTTSClient {
    let apiKey: String

    func synthesize(text: String, voiceId: String) async throws -> Data {
        guard let url = URL(string: "https://api.elevenlabs.io/v1/text-to-speech/\(voiceId)/stream") else {
            throw URLError(.badURL)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg", forHTTPHeaderField: "Accept")
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.timeoutInterval = 15
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "text": String(text.prefix(2500)),
            "model_id": "eleven_flash_v2_5",
            "voice_settings": ["stability": 0.5, "similarity_boost": 0.75],
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            // Provider error text only goes to the log, not the UI
            print("[Speech] ElevenLabs error: \(String(data: data, encoding: .utf8) ?? "-")")
            throw URLError(.badServerResponse)
        }
        return data
    }
}

// MARK: - MP3 playback

@MainActor
final class AudioDataPlayer: NSObject, AVAudioPlayerDelegate {
    static let shared = AudioDataPlayer()
    private var player: AVAudioPlayer?
    private var completion: (() -> Void)?

    /// Plays in the existing `.playAndRecord` session – no switching to `.playback`
    /// (that broke the Bluetooth route on the glasses). The voice-quality setting decides
    /// whether playback uses call audio (Standard) or A2DP (high quality).
    func play(data: Data, completion: @escaping () -> Void) {
        stop()
        do {
            try AudioSessionManager.shared.beginPlayback()
            guard !data.isEmpty else { throw NSError(domain: "JarvisPlayback", code: 1) }
            let player = try AVAudioPlayer(data: data)
            guard player.duration.isFinite, player.duration > 0, player.format.sampleRate > 0,
                  player.format.channelCount > 0 else { throw NSError(domain: "JarvisPlayback", code: 2) }
            player.delegate = self
            self.player = player
            self.completion = completion
            guard player.prepareToPlay(), player.play() else {
                AudioSessionManager.shared.recordError("Playback start", error: NSError(domain: "JarvisPlayback", code: 3))
                finish()
                return
            }
            CameraDiagnostics.shared.log("Playback started duration=\(player.duration) " + AudioSessionManager.shared.diagnosticReport)
        } catch {
            AudioSessionManager.shared.recordError("Playback", error: error)
            completion()
        }
    }

    /// Cancels without triggering the completion callback (otherwise listening would start twice).
    func stop() {
        completion = nil
        player?.stop()
        player = nil
    }

    private func finish() {
        let done = completion
        completion = nil
        player = nil
        done?()
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            guard self.player === player else { return }
            if !flag { AudioSessionManager.shared.recordError("Playback completion", error: NSError(domain: "JarvisPlayback", code: 4)) }
            self.finish()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor in
            guard self.player === player else { return }
            AudioSessionManager.shared.recordError("Audio decode", error: error ?? NSError(domain: "JarvisPlayback", code: 5))
            self.finish()
        }
    }
}

// MARK: - Speech input and output

/// Listening mode: standby (waits for “Hey Jarvis”), command (records the sentence),
/// or bargeIn (monitors while Jarvis speaks so the user can cut in naturally like a human conversation).
enum ListenMode: Equatable {
    case standby
    case command
    case bargeIn
}

@MainActor
final class SpeechManager: NSObject, ObservableObject {
    @Published private(set) var transcribedText: String = ""
    @Published private(set) var listenMode: ListenMode?
    @Published private(set) var isSpeaking: Bool = false

    var isListening: Bool { listenMode != nil }

    /// Recognized command after a speech pause
    var onSpeechPause: ((String) -> Void)?
    /// Wake word recognized – the command is now being recorded
    var onWakeWord: (() -> Void)?
    /// Speech output finished naturally (not on cancellation)
    var onSpeechFinished: (() -> Void)?
    /// Short diagnostic note when the PC's voice audio could not be used (shown in the transcript)
    var onVoiceNote: ((String) -> Void)?
    /// Command listening ended without a command (error, timeout, nothing said)
    var onListeningStopped: ((String?) -> Void)?
    /// User cut in while Jarvis was speaking – playback stopped immediately and listening continues seamlessly
    var onBargeIn: ((String) -> Void)?
    /// POV recording: one synthesized JARVIS utterance (exact bytes, before playback).
    /// Fired from `play(_:next:)` — every voice path flows through there.
    var onJarvisVoiceAudio: ((Data, Date) -> Void)?
    /// POV recording: raw mic PCM + tap time from the recognition tap.
    /// Only forwarded while `povRecordingActive` is true (no idle cost).
    var onMicBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    /// POV recording in progress — when true, the mic tap also feeds the recorder.
    var povRecordingActive: Bool {
        get { sink.micHookEnabled }
        set { sink.micHookEnabled = newValue }
    }

    /// Wake word active? Then it returns to standby after every command.
    var wakeWordEnabled = false
    /// Allow cutting Jarvis off mid-sentence so he pauses immediately and listens like a human butler
    var bargeInEnabled = true
    var allowsMicrophoneDuringSpeech = true
    /// Timestamp of ambient speech heard in standby without a wake word (prevents interrupting human chats)
    private var lastAmbientSpeechAt: Date = .distantPast
    /// Normalized words Jarvis is currently saying (echo guard so Jarvis never interrupts himself)
    private var currentlySpokenWords: Set<String> = []
    private static let bargeInKeywords: Set<String> = [
        "stop", "wait", "hold", "quiet", "pause", "no", "actually", "jarvis", "claude", "excuse", "never", "cancel", "shut", "shh", "hang", "sorry", "nope",
    ]

    /// True if someone nearby was just talking (without addressing Jarvis) – holds unprompted remarks
    var isHumanConversationActive: Bool {
        Date().timeIntervalSince(lastAmbientSpeechAt) < 4.5
    }

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    /// Recording runs continuously (also with the iPhone locked) – only the recognition switches.
    /// It used to be stopped after every sentence; in the background iOS then won't let it restart.
    private var audioEngine = AVAudioEngine()
    private let sink = RecognitionSink()
    private var tapInstalled = false
    private var languageCode: String = ClaudeConfig.defaultLanguage

    private var elevenLabsClient: ElevenLabsTTSClient?
    private var elevenLabsVoiceId: String = ElevenLabsVoice.allVoices[0].id
    private let appleSynthesizer = AVSpeechSynthesizer()
    /// Dedicated synthesizer for offline PCM buffer capture (keeps delegate callbacks separate from direct fallback)
    private let appleBufferSynthesizer = AVSpeechSynthesizer()
    private var appleDirectSpeaking = false
    private var voiceEngine: VoiceEngine = .apple
    private var kokoroVoice: String = KokoroVoiceOption.defaultId
    private var kokoroSpeed: Double = 1.0
    /// Persona voice (Stylist → Butler): spoken with Kokoro whenever the Kokoro model is downloaded,
    /// whatever the main voice engine is. nil = the normal voice.
    var personaVoice: String?
    /// Every answer gets a number – a cancelled answer must not play its remaining parts
    private var speechGeneration = 0

    private var silenceTimer: Timer?
    private var noSpeechTimer: Timer?
    private var standbyRefreshTimer: Timer?
    private var pauseThreshold: TimeInterval = 1.5
    private var pauseHandled = false
    /// Command came via the wake word → only the part after it counts
    private var viaWakeWord = false
    /// Every recognition session gets a number – callbacks from old sessions are ignored
    private var generation = 0
    private var standbyRetries = 0

    /// Restart standby regularly: recognition via Apple's servers is limited to about a minute;
    /// on-device the limit doesn't apply – then less often (otherwise the text grows endlessly, and in the
    /// background every restart is more likely to fail)
    private let standbyRefreshInterval: TimeInterval = 50
    private let onDeviceStandbyRefreshInterval: TimeInterval = 240
    /// How long to wait for the command after the wake word
    private let wakeCommandTimeout: TimeInterval = 7

    override init() {
        super.init()
        appleSynthesizer.delegate = self
        setLanguage(languageCode)
        // Glasses connected/disconnected, phone call, etc.: the input format changes, the recording must be set up again
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] notification in
            let engine = notification.object as? AVAudioEngine
            Task { @MainActor in
                guard let self, self.audioEngine === engine else { return }
                self.engineConfigurationChanged()
            }
        }
    }

    // MARK: Settings

    /// Language for recognition and voice (used to be fixed to English – German was not understood).
    func setLanguage(_ code: String) {
        languageCode = code
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: code))
    }

    func configureElevenLabs(apiKey: String, voiceId: String) {
        elevenLabsClient = apiKey.isEmpty ? nil : ElevenLabsTTSClient(apiKey: apiKey)
        elevenLabsVoiceId = voiceId
    }

    func configureVoice(engine: VoiceEngine, kokoroVoice: String, kokoroSpeed: Double) {
        voiceEngine = engine
        self.kokoroVoice = kokoroVoice
        self.kokoroSpeed = kokoroSpeed
        // Load the downloaded model in the background so the first answer doesn't wait for it
        if engine == .kokoro, KokoroSpeech.supports(languageCode: languageCode), KokoroSpeech.shared.isDownloaded {
            Task { await KokoroSpeech.shared.load(voice: kokoroVoice) }
        }
    }

    func setPauseThreshold(_ threshold: TimeInterval) {
        pauseThreshold = threshold
    }

    /// Both permissions already given (never asks)
    static var isAuthorized: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized
            && AVAudioApplication.shared.recordPermission == .granted
    }

    func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        let mic = await AVAudioApplication.requestRecordPermission()
        return speech == .authorized && mic
    }

    // MARK: Listening (Apple speech recognition, on-device when possible)

    /// Waits for the wake word. Without the wake word setting, it just stops.
    func enterStandby() {
        guard wakeWordEnabled, !isSpeaking else {
            stopListening()
            return
        }
        do {
            try startListening(mode: .standby)
        } catch {
            scheduleStandbyRestart()
        }
    }

    /// - Parameter noSpeechTimeout: If no word comes within this time, listening ends (e.g. after an answer).
    func startListening(mode: ListenMode = .command, noSpeechTimeout: TimeInterval? = nil) throws {
        if mode != .bargeIn && isSpeaking { stopSpeaking() }
        stopListening()

        guard let recognizer = speechRecognizer, recognizer.isAvailable else {
            throw SpeechError.recognizerUnavailable(languageCode)
        }
        try ensureEngineRunning()

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        request.contextualStrings = WakeWord.contextualStrings
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true // Privacy: speech does not leave the iPhone
        }
        recognitionRequest = request
        sink.set(request)

        generation += 1
        let session = generation
        pauseHandled = false
        viaWakeWord = false
        transcribedText = ""
        listenMode = mode

        if mode == .standby {
            let interval = request.requiresOnDeviceRecognition ? onDeviceStandbyRefreshInterval : standbyRefreshInterval
            standbyRefreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, self.generation == session, self.listenMode == .standby else { return }
                    self.enterStandby()
                }
            }
        } else if mode == .command, let noSpeechTimeout {
            startNoSpeechTimer(noSpeechTimeout, session: session)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.generation == session, self.listenMode != nil else { return }
                if let text { self.handleTranscript(text, isFinal: isFinal) }
                if failed && !self.pauseHandled { self.handleRecognitionEnd() }
            }
        }
    }

    func stopListening() {
        generation += 1 // discard in-flight callbacks
        silenceTimer?.invalidate()
        silenceTimer = nil
        noSpeechTimer?.invalidate()
        noSpeechTimer = nil
        standbyRefreshTimer?.invalidate()
        standbyRefreshTimer = nil
        sink.set(nil) // recording continues but no longer goes to any recognition
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        listenMode = nil
        transcribedText = ""
    }

    // MARK: Recording (runs continuously while listening)

    /// Start recording if it isn't running yet – with the format of the active route
    /// (iPhone 48 kHz, glasses/HFP 8–16 kHz).
    private func ensureEngineRunning() throws {
        try AudioSessionManager.shared.configureForVoiceChat()
        if !tapInstalled {
            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.channelCount > 0, format.sampleRate > 0 else {
                throw SpeechError.inputNotReady
            }
            inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [sink] buffer, when in
                sink.append(buffer, at: when)
            }
            tapInstalled = true
        }
        if !audioEngine.isRunning {
            audioEngine.prepare()
            try audioEngine.start()
        }
    }

    /// Release the microphone and deactivate the Bluetooth HFP audio session so iOS drops the active audio indicator
    func releaseMicrophone() {
        stopListening()
        if audioEngine.isRunning { audioEngine.stop() }
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        AudioSessionManager.shared.deactivate()
    }

    func resetAudioEngine() {
        releaseMicrophone()
        audioEngine = AVAudioEngine()
    }

    /// Route or format changed – set up recording again and continue where we left off
    private func engineConfigurationChanged() {
        let mode = listenMode
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if audioEngine.isRunning { audioEngine.stop() }
        switch mode {
        case .standby: enterStandby()
        case .command: handleRecognitionEnd()
        case .bargeIn, nil: break
        }
    }

    private func handleTranscript(_ text: String, isFinal: Bool) {
        switch listenMode {
        case .standby:
            standbyRetries = 0
            // Nothing is shown in standby – only listening for the wake word
            guard let command = WakeWord.command(in: text) else {
                // Non-wake-word speech detected → user is likely talking to someone; hold unprompted remarks
                if text.split(whereSeparator: \.isWhitespace).count >= 2 {
                    lastAmbientSpeechAt = Date()
                }
                return
            }
            listenMode = .command
            viaWakeWord = true
            standbyRefreshTimer?.invalidate()
            standbyRefreshTimer = nil
            Chime.shared.play()
            onWakeWord?()
            transcribedText = command
            if command.isEmpty {
                startNoSpeechTimer(wakeCommandTimeout, session: generation)
            } else {
                resetSilenceTimer()
            }
        case .bargeIn:
            // User spoke while Jarvis was talking: filter out Jarvis's own echo, then interrupt immediately
            let heardWords = text.lowercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
            guard !heardWords.isEmpty else { return }
            let hasWake = WakeWord.match(in: text) != nil
            let hasInterruptCue = heardWords.contains { Self.bargeInKeywords.contains($0) }
            let novelWords = heardWords.filter { !currentlySpokenWords.contains($0) && $0.count >= 2 }
            guard hasWake || hasInterruptCue || novelWords.count >= 2 else { return }

            // Stop Jarvis immediately, keep mic open, and preserve every word the user just spoke!
            haltPlaybackOnly()
            listenMode = .command
            viaWakeWord = hasWake
            let command = hasWake ? (WakeWord.command(in: text) ?? "") : text
            transcribedText = command
            onBargeIn?(command)
            if command.isEmpty {
                startNoSpeechTimer(wakeCommandTimeout, session: generation)
            } else {
                resetSilenceTimer()
                if isFinal { handlePause() }
            }
        case .command:
            noSpeechTimer?.invalidate()
            noSpeechTimer = nil
            transcribedText = viaWakeWord ? (WakeWord.command(in: text) ?? text) : text
            guard !transcribedText.isEmpty else { return }
            resetSilenceTimer()
            if isFinal { handlePause() }
        case nil:
            break
        }
    }

    /// Recognition ended (error, silence, Apple's time limit)
    private func handleRecognitionEnd() {
        if listenMode == .standby {
            scheduleStandbyRestart()
            return
        }
        if listenMode == .bargeIn {
            stopListening()
            return
        }
        let heard = transcribedText
        stopListening()
        onListeningStopped?(heard.isEmpty ? nil : heard)
    }

    /// Restart standby with a growing pause if recognition fails repeatedly
    private func scheduleStandbyRestart() {
        stopListening()
        standbyRetries += 1
        let delay = min(0.3 * Double(standbyRetries), 5.0)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.listenMode == nil, !self.isSpeaking, self.wakeWordEnabled else { return }
            self.enterStandby()
        }
    }

    private func startNoSpeechTimer(_ timeout: TimeInterval, session: Int) {
        noSpeechTimer?.invalidate()
        noSpeechTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == session, self.transcribedText.isEmpty else { return }
                self.stopListening()
                self.onListeningStopped?(nil)
            }
        }
    }

    private func resetSilenceTimer() {
        silenceTimer?.invalidate()
        let session = generation
        silenceTimer = Timer.scheduledTimer(withTimeInterval: pauseThreshold, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == session else { return }
                self.handlePause()
            }
        }
    }

    /// Pause or final result – passed on only ONCE per utterance (used to be doubled at times).
    private func handlePause() {
        guard !pauseHandled, listenMode == .command else { return }
        let text = transcribedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        pauseHandled = true
        stopListening()
        onSpeechPause?(text)
    }

    // MARK: Speaking

    /// Local speech output with the engine chosen in Settings. Rewrites text for the ear in code first
    /// (numbers/prices as words, max 20 words per sentence), then runs Kokoro and Apple audio through
    /// the on-device AVAudioEngine mastering chain (80 Hz HPF, gentle de-ess, −16 LUFS).
    /// - Parameter kokoroVoiceOverride: Optional voice id used for in-Settings preview auditioning.
    func speak(_ text: String, kokoroVoiceOverride: String? = nil) {
        stopSpeaking()
        let spoken = SpeechTextFormatter.formatForEar(text, languageCode: languageCode)
        guard !spoken.isEmpty else { return }
        currentlySpokenWords = Set(spoken.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))
        isSpeaking = true
        startBargeInIfSupported()
        let generation = speechGeneration
        if let override = kokoroVoiceOverride, KokoroSpeech.supports(languageCode: languageCode), KokoroSpeech.shared.isDownloaded {
            speakWithKokoro(spoken, generation: generation, voice: override)
            return
        }
        if let persona = personaVoice, KokoroSpeech.supports(languageCode: languageCode), KokoroSpeech.shared.isDownloaded {
            speakWithKokoro(spoken, generation: generation, voice: persona)
            return
        }
        switch voiceEngine {
        case .elevenLabs:
            guard let client = elevenLabsClient else {
                speakWithApple(spoken, generation: generation)
                return
            }
            Task {
                do {
                    let audio = try await client.synthesize(text: spoken, voiceId: elevenLabsVoiceId)
                    guard isCurrent(generation) else { return }
                    play(audio)
                } catch {
                    guard isCurrent(generation) else { return }
                    speakWithApple(spoken, generation: generation)
                }
            }
        case .kokoro where KokoroSpeech.supports(languageCode: languageCode):
            speakWithKokoro(spoken, generation: generation, voice: kokoroVoice)
        case .kokoro, .apple:
            speakWithApple(spoken, generation: generation)
        }
    }

    /// Local diagnostics bypass Claude and speech recognition.
    func testAppleVoice() {
        stopListening()
        stopSpeaking()
        allowsMicrophoneDuringSpeech = false
        isSpeaking = true
        speakWithApple("Sir, this is the Apple voice audio test.", generation: speechGeneration)
    }

    func testJarvisVoice() async {
        stopListening()
        stopSpeaking()
        allowsMicrophoneDuringSpeech = false
        guard KokoroSpeech.shared.isDownloaded else {
            onVoiceNote?("Download the Kokoro model before testing JARVIS voice")
            return
        }
        await KokoroSpeech.shared.load(voice: personaVoice ?? kokoroVoice)
        guard KokoroSpeech.shared.isReady else { onVoiceNote?("Kokoro failed to load"); return }
        isSpeaking = true
        speakWithKokoro("Sir, this is the JARVIS voice audio test.", generation: speechGeneration, voice: personaVoice ?? kokoroVoice)
    }

    func testTone() {
        stopListening()
        stopSpeaking()
        allowsMicrophoneDuringSpeech = false
        isSpeaking = true
        let rate = 24000.0
        let samples = (0..<12000).map { Float(sin(2 * Double.pi * 440 * Double($0) / rate) * 0.15) }
        play(SpeechAudioChain.processToWAV(samples: samples, sampleRate: rate))
    }

    /// Kokoro: the first sentence plays as soon as it is ready, the rest is synthesized meanwhile.
    private func speakWithKokoro(_ text: String, generation: Int, voice: String) {
        let kokoro = KokoroSpeech.shared
        guard kokoro.isReady else {
            // Not downloaded, still downloading or still loading → Apple voice for this answer
            if kokoro.isDownloaded { Task { await kokoro.load(voice: voice) } }
            speakWithApple(text, generation: generation)
            return
        }
        let parts = KokoroSpeech.splitFirstSentence(text)
        let speed = kokoroSpeed
        let bridgeGapMs: Int
        if let restText = parts.rest, let preset = JarvisVoicePreset.preset(for: voice) {
            bridgeGapMs = JarvisDeliveryPlanner.streamingBridgeGapMs(after: parts.first, before: restText, timing: preset.timing)
        } else {
            bridgeGapMs = 0
        }
        Task {
            let first: Data
            do {
                first = try await kokoro.synthesize(parts.first, voice: voice, speed: speed, isFirstChunk: true)
            } catch {
                print("[Speech] Kokoro failed: \(error)")
                guard isCurrent(generation) else { return }
                onVoiceNote?("Kokoro voice failed – using the Apple voice")
                speakWithApple(text, generation: generation)
                return
            }
            guard isCurrent(generation) else { return }
            // Start the rest right away – it is ready (or nearly) when the first sentence ends
            let rest: Task<Data?, Never>? = parts.rest.map { restText in
                Task { try? await kokoro.synthesize(restText, voice: voice, speed: speed, isFirstChunk: false, leadingPauseMs: bridgeGapMs) }
            }
            play(first) { [weak self] in
                guard let self, self.isCurrent(generation) else { return }
                guard let rest, let restText = parts.rest else {
                    self.finishSpeaking()
                    return
                }
                Task {
                    let audio = await rest.value
                    guard self.isCurrent(generation) else { return }
                    if let audio {
                        self.play(audio)
                    } else {
                        self.speakWithApple(restText, generation: generation)
                    }
                }
            }
        }
    }

    /// Play voice audio (MP3) that arrived inside the PC's reply.
    func playAudioData(_ data: Data) {
        stopSpeaking()
        isSpeaking = true
        play(data)
    }

    /// Play audio generated by the PC (channel mode, with token header).
    func playRemoteAudio(request: URLRequest, fallbackText: String) {
        stopSpeaking()
        isSpeaking = true
        let generation = speechGeneration
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                guard isCurrent(generation) else { return }
                play(data)
            } catch {
                print("[Speech] Audio from the PC could not be played (\(error.localizedDescription)) – iPhone voice")
                onVoiceNote?("Voice audio from the PC failed (\(UserFacingError.message(for: error, fallback: "unknown error"))) – using the iPhone voice")
                guard isCurrent(generation) else { return }
                let formatted = SpeechTextFormatter.formatForEar(fallbackText, languageCode: languageCode)
                speakWithApple(formatted.isEmpty ? fallbackText : formatted, generation: generation)
            }
        }
    }

    /// Starts on-device barge-in listening while Jarvis speaks (only when audio stays in duplex `.voiceChat` with AEC).
    private func startBargeInIfSupported() {
        guard bargeInEnabled, allowsMicrophoneDuringSpeech else { return }
        let audio = AudioSessionManager.shared
        // Experimental A2DP-while-speaking tears down the mic during playback; skip barge-in only in that mode
        if audio.quality == .highQualityWhileSpeaking && !audio.whileSpeakingDisabled && !audio.glassesSessionOpen {
            return
        }
        try? startListening(mode: .bargeIn)
    }

    /// Stops audio output immediately during barge-in WITHOUT closing the active microphone recognition session.
    private func haltPlaybackOnly() {
        speechGeneration += 1
        appleDirectSpeaking = false
        currentlySpokenWords = []
        AudioDataPlayer.shared.stop()
        if appleSynthesizer.isSpeaking { appleSynthesizer.stopSpeaking(at: .immediate) }
        if appleBufferSynthesizer.isSpeaking { appleBufferSynthesizer.stopSpeaking(at: .immediate) }
        isSpeaking = false
        AudioSessionManager.shared.endPlayback()
    }

    func stopSpeaking() {
        if listenMode == .bargeIn { stopListening() }
        haltPlaybackOnly()
    }

    private func isCurrent(_ generation: Int) -> Bool {
        isSpeaking && generation == speechGeneration
    }

    private func finishSpeaking() {
        guard isSpeaking else { return }
        if listenMode == .bargeIn { stopListening() }
        currentlySpokenWords = []
        isSpeaking = false
        AudioSessionManager.shared.endPlayback()
        onSpeechFinished?()
    }

    /// All synthesized audio goes through `AudioDataPlayer`, so the voice-quality setting applies.
    /// - Parameter next: what happens after this piece (default: speaking is finished)
    private func play(_ audio: Data, next: (() -> Void)? = nil) {
        // POV recording: tap the ORIGINAL synthesized bytes before Bluetooth
        // playback — JARVIS's voice is never recorded acoustically via the mic.
        onJarvisVoiceAudio?(audio, Date())
        prepareOutput()
        AudioDataPlayer.shared.play(data: audio) { [weak self] in
            if let next { next() } else { self?.finishSpeaking() }
        }
    }

    /// Renders Apple TTS into PCM buffers, runs it through `SpeechAudioChain` (80 Hz HPF, gentle de-ess,
    /// −16 LUFS), and plays via `AudioDataPlayer`. Falls back to direct `speak()` if buffer capture fails.
    private func speakWithApple(_ text: String, generation: Int) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice(for: languageCode)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate

        let collector = ApplePCMCollector()
        appleBufferSynthesizer.write(utterance) { [weak self] buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer else { return }
            if pcm.frameLength > 0 {
                collector.append(pcm)
                return
            }
            guard let captured = collector.finishOnce() else { return }
            Task.detached(priority: .userInitiated) { [weak self] in
                let wav = SpeechAudioChain.processToWAV(samples: captured.samples, sampleRate: captured.sampleRate)
                await self?.finishAppleBufferPlayback(wav: wav, fallbackText: text, generation: generation)
            }
        }
    }

    private func finishAppleBufferPlayback(wav: Data, fallbackText: String, generation: Int) {
        guard isCurrent(generation) else { return }
        if wav.count > 44 {
            play(wav)
        } else {
            speakWithAppleDirect(fallbackText)
        }
    }

    /// Direct fallback if a specific iOS voice does not deliver PCM buffers via `write(_:toBufferCallback:)`
    private func speakWithAppleDirect(_ text: String) {
        appleDirectSpeaking = true
        prepareOutput()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = Self.bestVoice(for: languageCode)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        appleSynthesizer.speak(utterance)
    }

    /// Experimental voice quality: release the glasses microphone and switch to A2DP before playback.
    /// If that fails, fall back to Standard for the rest of the app session.
    private func prepareOutput() {
        let audio = AudioSessionManager.shared
        do {
            if audio.quality == .highQualityWhileSpeaking, !audio.whileSpeakingDisabled, !audio.isInPlaybackSetup,
               !audio.glassesSessionOpen {
                releaseMicrophone() // listening is paused anyway; it restarts after the answer
            }
            try audio.beginPlayback()
        } catch {
            print("[Audio] High-quality playback setup failed: \(error)")
            audio.disableWhileSpeaking()
            try? audio.configureForVoiceChat()
            onVoiceNote?("High-quality voice failed – back to Standard voice quality for now")
        }
    }

    /// Best installed voice for the language (Premium > Enhanced > Standard)
    private static func bestVoice(for code: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == code }
        return voices.first { $0.quality == .premium }
            ?? voices.first { $0.quality == .enhanced }
            ?? AVSpeechSynthesisVoice(language: code)
    }
}

extension SpeechManager: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.appleDirectSpeaking else { return }
            self.appleDirectSpeaking = false
            self.finishSpeaking()
        }
    }
}

/// Thread-safe PCM accumulator for `AVSpeechSynthesizer.write(_:toBufferCallback:)` so Apple speech
/// passes through the exact same `SpeechAudioChain` as Kokoro.
private final class ApplePCMCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var sampleRate: Double = 22_050
    private var finished = false

    func append(_ buffer: AVAudioPCMBuffer) {
        let extracted = SpeechAudioChain.extractMonoFloatSamples(from: buffer)
        guard !extracted.isEmpty else { return }
        let rate = buffer.format.sampleRate
        lock.lock()
        if !finished {
            if rate > 0 { sampleRate = rate }
            samples.append(contentsOf: extracted)
        }
        lock.unlock()
    }

    func finishOnce() -> (samples: [Float], sampleRate: Double)? {
        lock.lock()
        defer { lock.unlock() }
        guard !finished else { return nil }
        finished = true
        return (samples, sampleRate)
    }
}

/// Passes the audio buffers of the continuous recording on to the currently active recognition.
/// Called from the audio thread – hence a lock instead of the main actor.
final class RecognitionSink: @unchecked Sendable {
    private let lock = NSLock()
    private var request: SFSpeechAudioBufferRecognitionRequest?

    func set(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        self.request = request
        lock.unlock()
    }

    /// Raw mic PCM + its tap time, for POV recording. Only forwarded while
    /// `micHookEnabled` is true (set by SessionViewModel at recording start/stop).
    var onMicBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    var micHookEnabled = false

    func append(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        lock.lock()
        let current = request
        lock.unlock()
        current?.append(buffer)
        if micHookEnabled { onMicBuffer?(buffer, time) }
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        append(buffer, at: AVAudioTime())
    }
}

enum SpeechError: LocalizedError {
    case recognizerUnavailable(String)
    case inputNotReady

    var errorDescription: String? {
        switch self {
        case .recognizerUnavailable(let code):
            return "Speech recognition for \(code) is not available – check the language in Settings"
        case .inputNotReady:
            return "Microphone not ready yet – please tap again"
        }
    }
}
