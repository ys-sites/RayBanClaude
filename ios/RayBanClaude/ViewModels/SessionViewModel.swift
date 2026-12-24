import Foundation
import Combine
import SwiftUI
import UIKit
import MWDATCore

enum SessionState: String {
    case disconnected = "Not connected to Claude"
    case idle = "Ready"
    case standby = "Say “Hey Jarvis”"
    case listening = "Listening"
    case thinking = "Thinking"
    case speaking = "Speaking"
}

/// Which route a question is currently taking to Claude
enum Route: Equatable {
    /// PC: Claude Code (channel) or gateway
    case pc
    /// No PC: directly to the Claude API
    case direct
    /// Neither PC reachable nor API key available
    case none
}

@MainActor
final class SessionViewModel: ObservableObject {
    /// Canonical capture result shared by `capturePreparedPhoto` and `prepareAndRecordImage`.
    /// A single named type (instead of a 4-tuple repeated at every declaration site) keeps
    /// capture source, image, JPEG data and capture id together so the compiler catches
    /// drift between producers and consumers.
    private struct PreparedCapture {
        let data: Data
        let image: UIImage
        let captureId: UUID
        let source: FrameSourceType
    }

    @Published private(set) var state: SessionState = .disconnected
    @Published private(set) var transcript: [TranscriptMessage] = []
    @Published private(set) var currentTranscription: String = ""
    @Published private(set) var isConnected: Bool = false
    @Published private(set) var isProcessing: Bool = false
    @Published var errorMessage: String?
    @Published var notice: String?

    @Published var config: ClaudeConfig {
        didSet {
            guard config != oldValue else { return }
            applyConfig()
            if !DemoMode.isActive { config.save() }
            if config.wakeWordEnabled != oldValue.wakeWordEnabled, state == .idle || state == .standby { goIdle() }
            if config.memoryEnabled != oldValue.memoryEnabled { syncMemory() }
        }
    }

    /// Connected via Tailscale (away) instead of the home Wi-Fi
    @Published private(set) var viaTailscale = false

    @Published var activeFrameSource: FrameSourceType = .iPhone {
        didSet { if activeFrameSource != oldValue { switchFrameSource() } }
    }
    @Published private(set) var frameSourceStatus: FrameSourceStatus = .disconnected

    /// Pairing from QR code – waiting for confirmation
    @Published var pendingPairing: PairingRequest?
    /// Tool approval from Claude Code – waiting for Allow/Deny
    @Published private(set) var pendingPermission: PermissionRequest?

    @Published var codeToast: DetectedCode?
    /// No PC: questions and tokens since the app started or the last "New" (for the cost line in Settings)
    @Published private(set) var sessionQuestions = 0
    @Published private(set) var sessionUsage = DirectClaudeClient.Usage()
    /// Model the session cost is estimated for (the last one used)
    @Published private(set) var sessionModel = DirectClaudeClient.defaultModel

    let modeManager = ModeManager()
    let bridge: ClaudeBridge
    let speechManager = SpeechManager()
    let cameraManager = CameraManager()
    let rayBanManager = RayBanManager()
    /// POV recording: glasses/iPhone video + mic + JARVIS voice into one MP4.
    let povRecorder = POVRecordingManager()
    let phoneActions = PhoneActionHandler()
    let directClient = DirectClaudeClient()
    /// Thrift mode: settings, cheat sheet and finds log
    let thriftStore = ThriftStore()
    /// Thrift live scan
    let thriftScanner = ThriftScanner()
    /// Personal stylist: style profile, shortlist, stylist scan
    let styleStore = StyleProfileStore()
    let stylistStore = StylistStore()
    let stylistScanner = StylistScanner()
    /// Price data sources (eBay Browse, SoldFetch, optional Google Vision)
    let priceStore = PriceDataStore()
    /// On-device visual reference library ("items like the ones I liked")
    let likedStore = LikedItemsStore()
    /// Opt-in EventKit calendar awareness (off by default, today & tomorrow only)
    let calendarProvider = CalendarContextProvider()
    /// My Closet: owned pieces with on-device compatibility + duplicate checks
    let closetStore = ClosetStore()
    /// Editable risky-brand list for guided "Is it real?" red-flag check
    let authenticityStore = AuthenticityStore()
    /// Per-session and daily API / cache / scan usage telemetry in CAD (Settings → Usage)
    let usageTracker = UsageTracker()
    /// On-device "Guide me, Jarvis" visual + head-direction guidance (zero API calls)
    let guideController = GuideMeController()
    /// Unified single source of truth for all items (seen → flagged → shortlisted → basket → bought → closet)
    let unifiedStore = UnifiedItemStore()
    /// Store trips, basket, fitting room try-ons, Montreal My Stores notes & closet gaps
    let tripStore = TripStore()
    /// Offline / weak-signal basement scan queue (NWPathMonitor)
    let offlineQueue = OfflineScanQueue()
    /// Eye-level camera calibration store (Prompt 12)
    let calibrationStore = CameraCalibrationStore()
    /// On-device face-blurred chat image cache (last 50 captures + recent 3 live scan views)
    let chatCaptureStore = ChatCaptureStore()
    /// Triggered by voice ("Hey Jarvis, calibrate") or viewer ("Wrong spot? Recalibrate")
    @Published var showCalibrationSheet = false
    /// The guided glasses page is open
    @Published var showSetup = false
    /// Microphone and speech recognition allowed
    @Published private(set) var micAllowed = SpeechManager.isAuthorized
    /// The camera is waking up for a thrift scan
    @Published private(set) var isStartingScan = false
    /// Finds of the running (or last) thrift scan, newest first
    @Published private(set) var spottedFinds: [SpottedFind] = []
    private let maxSpottedFinds = 20
    private var pendingFinds = PendingFinds()
    /// The hint how it works is only spoken once per app start
    private var explainedThriftMode = false
    /// If the glasses need longer than this to wake up, say so
    private let slowStartNotice: UInt64 = 5_000_000_000        // 5 s
    /// Priority remark queue: 1 grab-it > 2 walked-past > 3 vibe > 4 info
    private var remarkQueue = RemarkPriorityQueue()
    /// Resolves "the other one", "further left", "the green one" against the last scan list
    private var viewResolver = CurrentViewResolver()
    /// Last spoken assistant line (for "repeat that" and UI display)
    @Published private(set) var lastSpokenText = ""
    /// Last item discussed/flagged in unifiedStore (for "add to basket", "put it back", "tell me more", "should I buy it?")
    @Published private(set) var currentFocusItemId: UUID?
    /// Waiting for user yes/no to move bought items from an ended trip into My Closet
    private var pendingClosetMoveTripId: UUID?
    private let feedbackClient = StyleFeedbackClient()
    private let quickScanClient = ThriftScanClient()
    private let closetTagger = ClosetTaggerClient()
    private let goesWithClient = ClosetGoesWithClient()
    private let authClient = AuthenticityClient()
    private let conditionClient = ConditionInspectionClient()
    private let tagLookupClient = TagLookupClient()
    private var lastCalendarCheckAt: Date = .distantPast
    /// Latest ad-hoc "price check" hit so "good call" / "save it" / "I bought it" right after stores its evidence
    private var lastPriceCheckHit: ThriftScanner.Hit?
    /// Guided fake-check session state (nil = not running)
    @Published private(set) var authStep: AuthenticityClient.Step?
    private var authBrand = ""
    private var authFindings: [AuthenticityFinding] = []
    private var authValueEstimate: Double?
    /// Guided condition inspection session state (Upgrade 11; nil = not running)
    @Published private(set) var conditionStepIndex: Int?
    private var conditionSteps: [ConditionViewStep] = []
    private var conditionResults: [ConditionStepResult] = []
    private var conditionItemId: UUID?
    private var conditionItemDescription = ""
    private var conditionBaseValue: Double?
    private var conditionIsWorkwear = false
    /// Pending "Shall I check it over, sir?" offer from a high-value scan remark
    private var pendingConditionOfferItemId: UUID?
    /// Voice setup of the style profile: current question (nil = not running)
    @Published private(set) var interviewStep: Int?
    /// Setup paused (silence or "stop") – "set up my style profile" continues here
    private var pausedInterviewStep: Int?
    /// Time to answer a setup question
    private let interviewAnswerTimeout: TimeInterval = 12
    /// What Claude remembers about you – in demo mode only in memory
    let memory = MemoryStore(persistent: !DemoMode.isActive)

    private var cancellables = Set<AnyCancellable>()
    private var watchdog: Task<Void, Never>?
    private var lastGatewayMode: String?
    /// Gateway conversation already knows the memory
    private var gatewayMemorySent = false
    /// The photo Claude received last (for "Take a photo" → save to the photo library)
    private var lastPhoto: (data: Data, date: Date)?
    /// For this long the last photo still counts as "the photo from just now"
    private let lastPhotoValidity: TimeInterval = 120
    /// Route of the question currently being processed
    private var processingRoute: Route = .none
    /// Phone-only mode: no glasses connected, Jarvis runs on the iPhone alone
    /// (iPhone mic/speaker, iPhone camera). True when the iPhone camera is the
    /// active source and no glasses are linked.
    var isPhoneOnly: Bool { activeFrameSource == .iPhone && !rayBanManager.hasActiveDevice }
    /// A glasses connect/disconnect that arrived mid-request or mid-scan: the
    /// switch is applied for the NEXT request, never interrupting work in flight.
    private var pendingFrameSource: FrameSourceType?
    /// Which camera a live scan is running on (nil = no live scan running)
    private var liveScanSource: FrameSourceType?
    /// Chat-image source label for the camera a live scan is running on.
    /// "Unknown source" when no scan is running – never silently claim glasses.
    private var liveScanSourceLabel: String {
        switch liveScanSource {
        case .iPhone: return "📱 iPhone"
        case .rayBan: return "👓 Glasses"
        case nil: return "Unknown source"
        }
    }
    /// Feeds iPhone viewfinder frames to a live-scan pause detector (phone-only scans)
    private var phoneScanPumpTask: Task<Void, Never>?
    /// One-shot: the next close-up comes from the iPhone camera even though the
    /// glasses are connected ("use your phone camera for this one, then say phone")
    private var preferPhoneCloseUp = false
    /// A photo capture is in flight – the frame source must not switch mid-capture
    private var isCapturing = false
    /// After this announcement go straight back to rest (no follow-up listening) – e.g. "Thrift mode on."
    private var restAfterSpeech = false
    /// A scan find was just announced – listen briefly for "good call" / "bad call" afterwards
    private var announcedScanHit = false
    /// "Save that" uses the last scan result only if it is this fresh
    private let saveThatValidity: TimeInterval = 20
    /// Pause between the find chime and the spoken find
    private let findChimeLead: UInt64 = 350_000_000             // 0.35 s

    /// Without a delivery confirmation, a message counts as lost after this time
    private let ackTimeout: UInt64 = 10_000_000_000
    /// Without a reply from Claude, "Thinking" ends after this time
    private let replyTimeout: UInt64 = 180_000_000_000
    /// After a reply, wait this long for a follow-up (8 s normally, 15 s during an active store trip)
    private let followUpTimeout: TimeInterval = 8
    private let tripFollowUpTimeout: TimeInterval = 15
    /// Auto-disable glasses mic & HFP audio after 30 s with no conversation (never stays always-on)
    private let conversationIdleTimeout: TimeInterval = 30
    private var audioSleepTask: Task<Void, Never>?
    private var isInBackground = false
    /// True after Jarvis asks "Anything else, sir?" so saying "no" / "that's all" immediately disables audio
    private var awaitingDismissFollowUp = false
    /// After the double tap, wait this long for the question (as after "Hey Claude")
    private let gestureListenTimeout: TimeInterval = 7
    /// Glasses errors this soon after an audio switch count as caused by the experimental voice quality
    private let audioSwitchBlameWindow: TimeInterval = 20
    /// Question for the capture button – `VisionIntent` recognizes from it that a photo is needed
    static let gesturePhotoQuestion = "What do you see?"

    init(config: ClaudeConfig = ClaudeConfig.load()) {
        self.config = config
        self.bridge = ClaudeBridge(config: config)
        applyConfig()
        setupBindings()
        setupBridgeCallbacks()
        setupSpeechCallbacks()
        setupPhoneActions()
        setupThrift()
        setupStylist()
        setupGuideController()
        setupButlerSystems()
        priceStore.onLookupRecorded = { [weak self] fromCache in
            self?.usageTracker.recordPriceLookup(fromCache: fromCache)
        }
        memory.onChange = { [weak self] in self?.syncMemory() }
        if DemoMode.isActive {
            loadDemo()
        } else {
            rayBanManager.startMonitoringRegistration()
            // The glasses take priority: if paired, they are the camera (iPhone only as a fallback)
            refreshCameraSource()
        }
    }

    /// Sample data for screenshots (`-demo`): nothing is started or sent
    private func loadDemo() {
        activeFrameSource = .rayBan
        isConnected = true
        micAllowed = true
        config.anthropicAPIKey = "sk-ant-demo-demo-demo-demo"
        rayBanManager.loadDemo(linked: !DemoMode.showSetup)
        UserDefaults.standard.set(!DemoMode.showSetup, forKey: GlassesSetupView.pictureSeenKey)
        showSetup = DemoMode.showSetup
        let line = "Hey sir, I spotted this heavyweight brown work jacket. The faded canvas would suit you."
        let jacket = UnifiedItem(brand: "Carhartt", itemType: "work jacket", colors: ["brown"], tagPrice: 25,
                                 resaleText: "about $70–110", status: .flagged)
        let knit = UnifiedItem(brand: "", itemType: "cable knit sweater", colors: ["cream"], status: .shortlisted)
        unifiedStore.loadDemo([
            jacket, knit,
            UnifiedItem(brand: "Levi's", itemType: "501 jeans", colors: ["indigo"], resaleText: "about $45–60", status: .inBasket),
            UnifiedItem(brand: "Burberry", itemType: "trench coat", colors: ["beige"], resaleText: "about $180–260", status: .bought),
        ])
        transcript = [
            TranscriptMessage(role: .user, text: "Start thrifting"),
            TranscriptMessage(role: .assistant, text: "Thrift mode on, sir. Just look around, I'll speak up when I see something good."),
            TranscriptMessage(role: .assistant, text: line),
            TranscriptMessage(role: .user, text: "Does it go with my grey trousers?"),
            TranscriptMessage(role: .assistant, text: "Very well, sir. Keep the shirt plain and let the jacket do the talking."),
        ]
        if DemoMode.showScan {
            thriftScanner.loadDemo(scans: 12)
            spottedFinds = [
                SpottedFind(id: UUID(), itemId: jacket.id, title: "Carhartt work jacket", line: line, price: "about $70–110", image: nil, date: Date()),
                SpottedFind(id: UUID(), itemId: knit.id, title: "Cable knit sweater",
                            line: "Hey sir, have a look at this cream cable knit. Lovely texture.", price: "", image: nil, date: Date()),
            ]
        }
        if DemoMode.showConfirmation {
            transcript.append(TranscriptMessage(role: .user, text: "Call Mom"))
            phoneActions.showDemo(timerLabel: "Parking", seconds: 9 * 60 + 41,
                                  confirmation: ActionConfirmation(kind: .call, title: "Call Mom?",
                                                                   options: [.init(label: "Mom (mobile)", value: "+490000000000")]))
        }
        state = .standby
    }

    // MARK: - Setup

    private func applyConfig() {
        bridge.updateConfig(config)
        speechManager.setLanguage(config.speechLanguage)
        speechManager.setPauseThreshold(config.speechPauseThreshold)
        speechManager.configureElevenLabs(apiKey: config.elevenLabsAPIKey, voiceId: config.elevenLabsVoiceId)
        speechManager.configureVoice(engine: config.voiceEngine, kokoroVoice: config.kokoroVoice, kokoroSpeed: config.kokoroSpeed)
        applyVoiceQuality()
        speechManager.wakeWordEnabled = config.wakeWordEnabled
        phoneActions.memory = config.memoryEnabled ? memory : nil
        cameraManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
        rayBanManager.configure(frameInterval: config.videoFrameInterval, jpegQuality: config.videoJPEGQuality)
        rayBanManager.gesturesEnabled = config.glassesGestures
    }

    /// Voice quality changed in Settings: apply it now if the microphone is already running
    /// (otherwise it applies the next time the app listens or speaks).
    private func applyVoiceQuality() {
        let audio = AudioSessionManager.shared
        guard audio.quality != config.voiceQuality else { return }
        audio.quality = config.voiceQuality
        if speechManager.isListening && !speechManager.isSpeaking {
            try? audio.configureForVoiceChat() // the recording restarts itself with the new route
        }
    }

    /// Experimental voice quality: if the glasses report a problem shortly after an audio switch,
    /// go back to Standard for this app session and say so in the transcript.
    private func watchForAudioSwitchProblems(_ status: FrameSourceStatus) {
        guard case .error(let message) = status, !message.hasPrefix("Paused") else { return }
        let audio = AudioSessionManager.shared
        guard audio.quality == .highQualityWhileSpeaking, !audio.whileSpeakingDisabled,
              Date().timeIntervalSince(audio.lastReconfiguration) < audioSwitchBlameWindow else { return }
        audio.disableWhileSpeaking()
        transcript.append(TranscriptMessage(role: .system,
            text: "🔈 Glasses problem after switching to high-quality voice – using Standard voice quality until the app restarts"))
    }

    private func setupBindings() {
        // Pass mode and action changes on to the UI. The glasses are deliberately
        // NOT passed on – otherwise every video frame would recompute the whole UI.
        [modeManager.objectWillChange, phoneActions.objectWillChange, memory.objectWillChange].forEach { publisher in
            publisher.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        }

        bridge.$state
            .sink { [weak self] state in self?.bridgeStateChanged(state) }
            .store(in: &cancellables)

        rayBanManager.$connectionStatus
            .removeDuplicates()
            .sink { [weak self] status in self?.watchForAudioSwitchProblems(status) }
            .store(in: &cancellables)

        bridge.$isRemote
            .sink { [weak self] remote in self?.viaTailscale = remote }
            .store(in: &cancellables)

        rayBanManager.$hasActiveDevice.removeDuplicates().sink { [weak self] _ in
            // Glasses connected/disconnected: re-pick the camera, but a reconnect
            // mid-request or mid-scan switches for the NEXT request only (see refreshCameraSource)
            DispatchQueue.main.async { self?.refreshCameraSource() }
        }.store(in: &cancellables)

        // Glasses paired later → use the glasses from now on
        rayBanManager.$isRegistered
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            // @Published reports the new value before it is stored – look only afterwards,
            // otherwise the app picks the iPhone camera right after linking the glasses
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshCameraSource() }
            .store(in: &cancellables)

        rayBanManager.$connectionStatus
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .rayBan else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        // Touchpad and capture button of the glasses (like Meta AI)
        rayBanManager.onGesture = { [weak self] gesture in self?.handleGlassesGesture(gesture) }

        cameraManager.$connectionStatus
            .sink { [weak self] status in
                guard let self, self.activeFrameSource == .iPhone else { return }
                self.frameSourceStatus = status
            }
            .store(in: &cancellables)

        speechManager.$transcribedText
            .sink { [weak self] text in
                guard let self else { return }
                self.currentTranscription = text
                // Wake the camera while the question is still being spoken ("What does it say on the …") – saves waiting time
                if self.speechManager.listenMode == .command, VisionIntent.needsImage(text) {
                    self.activeSource.prepareCapture()
                }
            }
            .store(in: &cancellables)

        cameraManager.$lastDetectedCode
            .compactMap { $0 }
            .sink { [weak self] code in self?.handleDetectedCode(code) }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .audioInterruptionBegan)
            .sink { [weak self] _ in
                self?.speechManager.stopListening()
                self?.speechManager.stopSpeaking()
                if self?.isConnected == true { self?.state = .idle }
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(for: .hardwareMediaReset)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rayBanManager.stop()
                self.speechManager.resetAudioEngine()
                if self.activeFrameSource == .rayBan { self.startActiveFrameSource() }
            }
            .store(in: &cancellables)

        // After a call or similar, listen for the wake word again
        NotificationCenter.default.publisher(for: .audioInterruptionEnded)
            .sink { [weak self] _ in self?.goIdle() }
            .store(in: &cancellables)

        // POV recording hooks — set once; each source only forwards while a
        // recording is active (flags cleared again when it stops), so there is
        // no per-frame work while idle. One camera stream feeds both the AI
        // and the recorder; one mic tap feeds both recognition and the recorder.
        rayBanManager.onVideoSampleBuffer = { [weak self] sampleBuffer in
            self?.povRecorder.appendGlassesSampleBuffer(sampleBuffer)
        }
        cameraManager.onSampleBuffer = { [weak self] sampleBuffer in
            Task { @MainActor [weak self] in self?.povRecorder.appendIPhoneSampleBuffer(sampleBuffer) }
        }
        speechManager.onMicBuffer = { [weak self] buffer, time in
            Task { @MainActor [weak self] in self?.povRecorder.appendMicBuffer(buffer, at: time) }
        }
        speechManager.onJarvisVoiceAudio = { [weak self] data, date in
            self?.povRecorder.appendJarvisAudio(data, at: date)
        }
        povRecorder.onAborted = { [weak self] in
            guard let self else { return }
            self.rayBanManager.recordingActive = false
            self.cameraManager.recordingActive = false
            self.speechManager.povRecordingActive = false
            self.restorePOVMicSource()
        }
        // Glasses disconnected mid-recording: pause cleanly instead of losing
        // the file; the user resumes with voice or tap once they are back.
        rayBanManager.$hasActiveDevice.removeDuplicates().sink { [weak self] hasDevice in
            guard !hasDevice else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.povRecorder.state == .recording,
                      self.povRecorder.recordingFromGlasses else { return }
                self.povRecorder.pauseForInterruption(reason: "Glasses disconnected")
                self.announce("Recording paused — the glasses disconnected. Say resume recording when they are back.")
            }
        }.store(in: &cancellables)
    }

    private func bridgeStateChanged(_ bridgeState: ClaudeBridge.ConnectionState) {
        isConnected = bridgeState == .connected
        switch bridgeState {
        case .connected:
            errorMessage = nil
        case .failed(let message):
            if route == .direct {
                notice = "PC unreachable – asking directly"
            } else {
                errorMessage = message
            }
            fallthrough
        case .disconnected, .connecting:
            if processingRoute == .pc { finishProcessing() }
            pendingPermission = nil
            if route == .direct {
                activateDirect()
            } else if state != .disconnected {
                speechManager.releaseMicrophone()
                state = .disconnected
            }
        }
    }

    private func setupBridgeCallbacks() {
        bridge.onConnected = { [weak self] in
            guard let self else { return }
            try? AudioSessionManager.shared.configureForVoiceChat()
            self.syncMemory() // Claude on the PC gets the memory list with the first message
            if !self.activeSource.isRunning { self.startActiveFrameSource() }
            self.goIdle()
        }
        bridge.onMemory = { [weak self] op, items in self?.applyMemoryFromPC(op: op, items: items) }
        bridge.onReply = { [weak self] reply in self?.handleReply(reply) }
        bridge.onEdit = { [weak self] id, text in
            guard let self, let index = self.transcript.firstIndex(where: { $0.id == id }) else { return }
            self.transcript[index].text = text
        }
        bridge.onAck = { [weak self] id in
            guard let self, let index = self.transcript.firstIndex(where: { $0.id == id }) else { return }
            self.transcript[index].delivered = true
            self.armWatchdog(replyTimeout: true)
        }
        bridge.onCaptureRequest = { [weak self] id, reason in
            Task { await self?.handleCaptureRequest(id: id, reason: reason) }
        }
        bridge.onPermissionRequest = { [weak self] request in self?.handlePermissionRequest(request) }
        bridge.onPermissionResolved = { [weak self] id in
            if self?.pendingPermission?.id == id { self?.pendingPermission = nil }
        }
        bridge.onPhoneAction = { [weak self] action in
            Task { await self?.handlePhoneAction(action) }
        }
        bridge.onServerError = { [weak self] message in
            self?.errorMessage = message
            self?.finishProcessing()
        }
    }

    private func setupSpeechCallbacks() {
        speechManager.onSpeechPause = { [weak self] text in
            Task { await self?.handleUserSpeech(text) }
        }
        speechManager.onVoiceNote = { [weak self] note in
            self?.transcript.append(TranscriptMessage(role: .system, text: "🔈 [build \(Self.buildNumber)] \(note)"))
        }
        speechManager.onWakeWord = { [weak self] in
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            self?.state = .listening
        }
        // Real-time barge-in: user cut Jarvis off mid-sentence – pause immediately & listen seamlessly
        speechManager.onBargeIn = { [weak self] _ in
            guard let self else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            self.restAfterSpeech = false
            self.announcedScanHit = false
            self.state = .listening
        }
        speechManager.onSpeechFinished = { [weak self] in
            guard let self, self.state == .speaking else { return }
            if self.typedConversation { self.goIdle(); return }
            let afterFind = self.announcedScanHit
            self.announcedScanHit = false
            // Style profile setup, fake-check, or condition inspection: wait for the next spoken cue without wake word
            if (self.interviewStep != nil || self.authStep != nil || self.conditionStepIndex != nil) && self.canTalk && !self.restAfterSpeech {
                self.startListening(noSpeechTimeout: self.interviewAnswerTimeout)
                return
            }
            if self.restAfterSpeech {
                self.restAfterSpeech = false
                self.goIdle()
                return
            }
            // canTalk instead of isConnected – otherwise there was never a follow-up without a PC (direct)
            if self.config.autoListen && self.canTalk {
                // Follow-up window: 15 s during a store trip, 8 s normally (no wake word needed)
                let window = self.tripStore.activeTrip != nil ? self.tripFollowUpTimeout : self.followUpTimeout
                let timeout = self.config.wakeWordEnabled || afterFind || self.awaitingDismissFollowUp ? window : nil
                if AudioSessionManager.shared.needsSettleDelay {
                    // Experimental voice quality just switched back to the glasses mic – give the route a moment
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                        guard let self, self.state == .speaking, !self.speechManager.isSpeaking else { return }
                        self.startListening(noSpeechTimeout: timeout)
                    }
                } else {
                    self.startListening(noSpeechTimeout: timeout)
                }
            } else {
                self.goIdle()
            }
        }
        // Listening ended without a command (silence, error) → back to standby (and sleep audio after 30 s)
        speechManager.onListeningStopped = { [weak self] _ in
            guard let self, self.state == .listening else { return }
            self.awaitingDismissFollowUp = false
            if self.interviewStep != nil { self.pauseInterview() }
            if self.authStep != nil {
                self.authStep = nil
                self.transcript.append(TranscriptMessage(role: .system, text: "🔍 Fake check cancelled (no response)"))
            }
            if self.conditionStepIndex != nil {
                self.finishConditionInspection()
                return
            }
            self.goIdle()
        }
    }

    private func setupPhoneActions() {
        phoneActions.latestPhoto = { [weak self] in
            guard let self else { return nil }
            if let recent = self.lastPhoto, Date().timeIntervalSince(recent.date) < self.lastPhotoValidity {
                return recent.data
            }
            return await self.takePhoto()
        }
        phoneActions.onTimerFired = { [weak self] timer in
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            let text = timer.isAlarm ? "Alarm: \(timer.label)." : "Your timer \(timer.label) has finished."
            self?.transcript.append(TranscriptMessage(role: .system, text: "⏱ \(text)"))
            self?.speak(text, audioPath: nil)
        }
    }

    /// PC connected → PC; otherwise (if allowed and API key present) direct; otherwise nothing
    var route: Route {
        if config.connectionMode == .direct { return config.hasDirectKey ? .direct : .none }
        if isConnected { return .pc }
        return config.directFallback && config.hasDirectKey ? .direct : .none
    }

    /// Can a question be asked right now (PC or direct)?
    var canTalk: Bool { route != .none }

    /// Resting state without active recording: with wake word "Say Hey Claude", otherwise "Ready"
    private var restingState: SessionState {
        guard canTalk else { return .disconnected }
        return config.wakeWordEnabled && micAllowed ? .standby : .idle
    }

    /// Back to the resting state – with the wake word on, listening stays armed
    /// (foreground and, when background listening is on, in the background too).
    /// Without the wake word, the microphone is released.
    func goIdle() {
        guard !speechManager.isSpeaking else { return }
        if typedConversation {
            speechManager.stopListening()
            state = restingState
            return
        }
        guard !speechManager.isSpeaking else { return }
        let scanningNow = stylistScanner.isScanning || thriftScanner.isScanning
        if isInBackground && !config.listenWhenLocked && !scanningNow {
            sleepGlassesAudio()
            return
        }
        if canTalk && config.wakeWordEnabled && micAllowed {
            speechManager.enterStandby()
            scheduleAudioAutoDisable()
        } else {
            audioSleepTask?.cancel()
            audioSleepTask = nil
            speechManager.releaseMicrophone() // releases mic & deactivates Bluetooth HFP audio
        }
        state = isProcessing ? .thinking : restingState
    }

    /// Disables the glasses microphone, Bluetooth HFP audio session, and resting camera so audio is never stuck on.
    func sleepGlassesAudio() {
        audioSleepTask?.cancel()
        audioSleepTask = nil
        awaitingDismissFollowUp = false
        // A recording keeps the mic and camera alive — never sleep them mid-recording.
        guard !povRecorder.isActive else { return }
        guard !speechManager.isSpeaking, !isProcessing else { return }
        speechManager.releaseMicrophone()
        if !stylistScanner.isScanning && !thriftScanner.isScanning {
            rayBanManager.releaseCamera()
        }
        if canTalk { state = .idle }
    }

    /// Arms a 30-second inactivity timer: if no conversation happens within 30 s (and no live scan is running),
    /// glasses audio and mic turn off automatically until needed again.
    private func scheduleAudioAutoDisable() {
        audioSleepTask?.cancel()
        audioSleepTask = nil
        guard !config.wakeWordEnabled || (isInBackground && !config.listenWhenLocked) else { return }
        guard !stylistScanner.isScanning, !thriftScanner.isScanning, !povRecorder.isActive else { return }
        let delay = UInt64(conversationIdleTimeout * 1_000_000_000)
        audioSleepTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            guard !self.speechManager.isSpeaking,
                  self.speechManager.listenMode != .command,
                  !self.isProcessing,
                  !self.stylistScanner.isScanning,
                  !self.thriftScanner.isScanning else { return }
            self.sleepGlassesAudio()
        }
    }

    /// True when the user declines further help ("no", "no thanks", "that's all", "dismiss", "sleep").
    private static func isConversationDismiss(_ text: String) -> Bool {
        let low = text.lowercased()
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        let dismisses: Set<String> = [
            "no", "nope", "no thanks", "no thank you", "nothing", "nothing else",
            "that's all", "thats all", "that is all", "that's it", "thats it",
            "i'm good", "im good", "all good", "dismiss", "stand down", "go to sleep",
            "sleep", "never mind", "nevermind", "you can stop", "disable audio",
        ]
        return dismisses.contains(low)
    }

    // MARK: - Foreground / Background

    /// Re-arm wake-word listening for the background. The audio engine and
    /// recognition keep running while the app is backgrounded (audio
    /// background mode), but only if listening is actually armed when the app
    /// backgrounds — a foreground "no"/dismiss can leave it asleep.
    /// Honest limit: this only works while the app is alive in the
    /// background. If the user force-closes the app (swipes it away), iOS
    /// terminates it and listening stops until the app is reopened — no code
    /// in the app can change that.
    private func armBackgroundListening() {
        guard config.listenWhenLocked, config.wakeWordEnabled, canTalk,
              !speechManager.isSpeaking, !isProcessing,
              !speechManager.isListening else { return }
        typedConversation = false
        speechManager.enterStandby()
        state = restingState
    }

    /// When leaving the app: immediately release glasses audio/mic if idle (or after 30 s of no conversation),
    /// so iOS does not keep Bluetooth audio stuck on in the background.
    func scenePhaseChanged(_ phase: ScenePhase) {
        rayBanManager.isForeground = (phase == .active)
        isInBackground = (phase == .background)
        switch phase {
        case .background:
            // The DAT SDK ends the camera session when the app backgrounds, so
            // a recording cannot continue — finalize it and keep the partial video.
            if povRecorder.isActive {
                Task { [weak self] in
                    guard let self else { return }
                    _ = await self.povRecorder.finalizeForBackground()
                    self.rayBanManager.recordingActive = false
                    self.cameraManager.recordingActive = false
                    self.speechManager.povRecordingActive = false
                    self.restorePOVMicSource()
                }
            }
            let busyWithLiveWork = stylistScanner.isScanning || thriftScanner.isScanning
                || speechManager.isSpeaking || isProcessing
            if !config.listenWhenLocked && !busyWithLiveWork {
                sleepGlassesAudio()
            } else if !busyWithLiveWork {
                // Background listening on: make sure the wake word is actually
                // armed — audio may have gone to sleep in the foreground
                // (explicit "no"/dismiss) before the app backgrounded, and
                // nothing else re-arms it until the app is foregrounded again.
                armBackgroundListening()
                scheduleAudioAutoDisable()
            }
        case .active:
            refreshPermissions()
            Task { await phoneActions.refreshTimers() }
            if activeFrameSource == .rayBan, canTalk { rayBanManager.restoreGestureSession() }
            if !speechManager.isSpeaking, !speechManager.isListening, state != .disconnected { goIdle() }
        default:
            break
        }
    }

    // MARK: - Connection

    func connect() async {
        errorMessage = nil
        if config.connectionMode.usesPC, config.isConfigured { await bridge.connect() }
        if route == .direct { activateDirect() }
    }

    /// App opened: connect, or show the guided setup if nothing is set up yet
    func start() async {
        refreshPermissions()
        if !config.hasDirectKey && !config.isConfigured { showSetup = true }
        await connect()
    }

    /// Checked key from the setup page. Without a paired PC the app talks to Claude directly from now on.
    func saveClaudeKey(_ key: String) {
        var updated = config
        updated.anthropicAPIKey = key
        if !updated.isConfigured { updated.connectionMode = .direct }
        config = updated
        Task { await connect() }
    }

    func refreshPermissions() {
        guard !DemoMode.isActive, micAllowed != SpeechManager.isAuthorized else { return }
        micAllowed = SpeechManager.isAuthorized
    }

    /// Asks once; after a "no" iOS doesn't ask again, so open its settings instead
    func allowMicrophone() async {
        micAllowed = await speechManager.requestAuthorization()
        if micAllowed {
            await connect()
        } else if let url = URL(string: UIApplication.openSettingsURLString) {
            _ = await UIApplication.shared.open(url)
        }
    }

    func playVoiceTest() {
        announce(stylistStore.settings.polite("If you can hear me, the glasses are ready"), note: false)
    }

    /// Get going without a PC: start the camera and listen for the wake word
    private func activateDirect() {
        if !activeSource.isRunning { startActiveFrameSource() }
        if state == .disconnected || state == .idle || state == .standby { goIdle() }
    }

    func disconnect() {
        // Stop any recording first, while the camera and mic are still up.
        if povRecorder.isActive {
            Task { [weak self] in
                guard let self else { return }
                await self.povRecorder.stop()
                self.rayBanManager.recordingActive = false
                self.cameraManager.recordingActive = false
                self.speechManager.povRecordingActive = false
                self.restorePOVMicSource()
            }
        }
        speechManager.releaseMicrophone()
        speechManager.stopSpeaking()
        cameraManager.stop()
        rayBanManager.stop()
        bridge.disconnect()
        frameSourceStatus = .disconnected
        state = .disconnected
    }

    /// Links into the app: pairing (`raybanclaude://pair?…`) or callback from the Meta AI app.
    func handleIncomingURL(_ url: URL) {
        if let pairing = PairingRequest(url: url) {
            pendingPairing = pairing
            return
        }
        guard URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .contains(where: { $0.name == "metaWearablesAction" }) == true else {
            if url.host == PairingRequest.urlHost {
                errorMessage = "Invalid pairing code – generate a new one in the dashboard"
            }
            return
        }
        // Without a configured SDK there is nothing to hand the callback to —
        // `Wearables.shared` would fatal-error (e.g. simulator/CI without Meta credentials).
        guard WearablesSupport.isConfigured else {
            errorMessage = "Meta SDK not available – restart the app"
            return
        }
        Task {
            do {
                _ = try await Wearables.shared.handleUrl(url)
            } catch {
                errorMessage = "Meta AI callback failed: \(UserFacingError.message(for: error, fallback: "please try again"))"
            }
        }
    }

    func confirmPairing() {
        guard let pairing = pendingPairing else { return }
        pendingPairing = nil
        var updated = config
        updated.gatewayHost = pairing.host
        updated.remoteHost = pairing.remote ?? ""
        updated.gatewayPort = pairing.port
        updated.channelToken = pairing.token
        updated.connectionMode = .channel
        config = updated
        notice = pairing.remote == nil
            ? "Paired with \(pairing.host)"
            : "Paired – via Wi-Fi at home, via Tailscale when away"
        Task {
            if !micAllowed { micAllowed = await speechManager.requestAuthorization() }
            await connect()
        }
    }

    func connectGlasses() async {
        await rayBanManager.register()
    }

    // MARK: - Frame source

    func refreshCameraSource() {
        let preference = UserDefaults.standard.string(forKey: "JarvisCameraSource") ?? "Automatic"
        let selected: FrameSourceType = preference == "iPhone" ? .iPhone
            : preference == "Glasses" ? .rayBan
            : FrameSourceType.preferred(glassesConnected: rayBanManager.glassesConnected || rayBanManager.isRegistered || rayBanManager.isRunning)
        if selected != activeFrameSource,
           isCapturing || thriftScanner.isScanning || stylistScanner.isScanning {
            // Glasses connected/disconnected mid-capture or mid-scan: switch back
            // for the NEXT request, never interrupt the work in flight.
            pendingFrameSource = selected
            return
        }
        pendingFrameSource = nil
        if activeFrameSource != selected { activeFrameSource = selected }
    }

    /// Applies a frame-source switch that was deferred while a request or scan was in flight.
    private func applyPendingFrameSource() {
        guard let pending = pendingFrameSource else { return }
        pendingFrameSource = nil
        if activeFrameSource != pending { activeFrameSource = pending }
    }

    /// Current frame from whichever camera is active — the glasses scan image,
    /// or the iPhone viewfinder frame.
    private func activeScanImage() -> UIImage? {
        if activeFrameSource == .rayBan { return rayBanManager.latestScanImage }
        guard let data = cameraManager.latestFrame else { return nil }
        return UIImage(data: data)
    }

    /// Starts the iPhone camera for a live scan (it already runs as the viewfinder
    /// while the app is open) and waits until frames arrive.
    private func startPhoneCameraForScan() async -> Bool {
        if cameraManager.isRunning { return true }
        guard (try? cameraManager.start()) != nil else { return false }
        for _ in 0..<20 where !cameraManager.isRunning {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        try? await Task.sleep(nanoseconds: 500_000_000)
        return cameraManager.isRunning
    }

    /// Feeds iPhone viewfinder frames to a live-scan pause detector at 2 fps.
    /// Picture-stillness works without glasses IMU; `currentYaw` / `currentHeadRollDegrees`
    /// stay nil on the phone and are handled as missing by the callers.
    private func startPhoneScanPump(detector: PauseDetector) {
        stopPhoneScanPump()
        phoneScanPumpTask = Task { [weak self] in
            while !Task.isCancelled {
                if let self, let image = self.activeScanImage() {
                    detector.receiveFrame(image)
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
    }

    private func stopPhoneScanPump() {
        phoneScanPumpTask?.cancel()
        phoneScanPumpTask = nil
    }

    private func switchFrameSource() {
        cameraManager.stop()
        rayBanManager.stop()
        frameSourceStatus = .disconnected
        if canTalk { startActiveFrameSource() }
    }

    private func startActiveFrameSource() {
        do {
            switch activeFrameSource {
            case .iPhone: try cameraManager.start()
            case .rayBan: try rayBanManager.start()
            }
        } catch {
            let message = UserFacingError.message(for: error, fallback: "Could not start the camera")
            frameSourceStatus = .error(message)
            errorMessage = message
        }
    }

    private var activeSource: any FrameSource {
        switch activeFrameSource {
        case .iPhone: return cameraManager
        case .rayBan: return rayBanManager
        }
    }

    // MARK: - QR codes / barcodes

    private func handleDetectedCode(_ code: DetectedCode) {
        if modeManager.activeMode.id == VisionMode.qrScanner.id {
            Task { await sendText("I scanned a \(code.typeLabel) code: \(code.value). What is this?") }
            return
        }
        codeToast = code
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            if self?.codeToast?.timestamp == code.timestamp { self?.codeToast = nil }
        }
    }

    func sendCodeToChat(_ code: DetectedCode) {
        codeToast = nil
        Task { await sendText("I scanned a \(code.typeLabel) code: \(code.value). What is this?") }
    }

    func copyCodeToClipboard(_ code: DetectedCode) {
        UIPasteboard.general.string = code.value
        codeToast = nil
        notice = "Copied"
    }

    // MARK: - Speech

    /// Microphone button: listen immediately in standby or idle, cancel while listening
    /// Microphone button: talk, stop, or fix whatever keeps Jarvis from listening
    func micTapped() {
        if state == .speaking {
            interruptSpeaking()
        } else if !canTalk {
            if config.isConfigured { Task { await connect() } } else { showSetup = true }
        } else if !micAllowed {
            Task { await allowMicrophone() }
        } else {
            toggleListening()
        }
    }

    func toggleListening() {
        if speechManager.listenMode == .command {
            speechManager.stopListening()
            goIdle()
        } else {
            startListening()
        }
    }

    func startListening(noSpeechTimeout: TimeInterval? = nil) {
        typedConversation = false
        do {
            try speechManager.startListening(mode: .command, noSpeechTimeout: noSpeechTimeout)
            state = .listening
            errorMessage = nil
        } catch {
            errorMessage = UserFacingError.message(for: error, fallback: "Listening could not be started")
            goIdle()
        }
    }

    func interruptSpeaking() {
        speechManager.stopSpeaking()
        state = restingState
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.startListening()
        }
    }

    // MARK: - Glasses gestures

    /// Like Meta AI: double tap → listen immediately (no wake word, even in the middle of an answer),
    /// capture button → photo and "What do you see?", back → cancel.
    private func handleGlassesGesture(_ gesture: GlassesGesture) {
        guard activeFrameSource == .rayBan else { return }
        guard canTalk else {
            showSetup = true
            return
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch gesture {
        case .listen:
            startListening(noSpeechTimeout: gestureListenTimeout)
        case .photo:
            speechManager.stopSpeaking()
            rayBanManager.prepareCapture() // Wake the camera before the question goes out
            Task { await sendText(Self.gesturePhotoQuestion) }
        case .cancel:
            speechManager.stopSpeaking()
            speechManager.stopListening()
            goIdle()
        }
    }

    // MARK: - Sending

    private var typedConversation = false

    func sendText(_ text: String, typed: Bool = false) async {
        typedConversation = typed
        if typed { speechManager.stopSpeaking(); speechManager.stopListening() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await handleUserSpeech(trimmed)
    }

    private func handleUserSpeech(_ text: String) async {
        // Active conversation cancels any pending 30 s audio auto-sleep timer
        audioSleepTask?.cancel()
        audioSleepTask = nil
        // Any spoken question/command resets the 60 s idle camera release timer
        thriftScanner.recordActivity()
        stylistScanner.recordActivity()
        // If user declines further help after "Can I help you with anything else, sir?" → disable glasses audio immediately
        if awaitingDismissFollowUp {
            awaitingDismissFollowUp = false
            if Self.isConversationDismiss(text) {
                transcript.append(TranscriptMessage(role: .user, text: text))
                transcript.append(TranscriptMessage(role: .system, text: "🔇 Glasses audio resting until needed"))
                sleepGlassesAudio()
                return
            }
        } else if !isProcessing, interviewStep == nil, authStep == nil, conditionStepIndex == nil,
                  pendingPermission == nil, pendingClosetMoveTripId == nil, pendingConditionOfferItemId == nil,
                  Self.isConversationDismiss(text) {
            transcript.append(TranscriptMessage(role: .user, text: text))
            transcript.append(TranscriptMessage(role: .system, text: "🔇 Glasses audio resting until needed"))
            sleepGlassesAudio()
            return
        }
        // Open approval or follow-up question? Then "yes"/"no" is the answer to it.
        if let request = pendingPermission, let allow = Self.interpretYesNo(text) {
            await answerPermission(request, allow: allow)
            goIdle()
            return
        }
        if let confirmation = phoneActions.confirmation, confirmation.options.count == 1, let yes = Self.interpretYesNo(text) {
            if yes { confirmAction(confirmation.options[0]) } else { dismissAction() }
            goIdle()
            return
        }
        // Pending "Shall I add these bought items to your closet, sir?" confirmation
        if let tripId = pendingClosetMoveTripId, let yes = Self.interpretYesNo(text) {
            pendingClosetMoveTripId = nil
            transcript.append(TranscriptMessage(role: .user, text: text))
            if yes {
                let moved = unifiedStore.moveBoughtToCloset(tripId: tripId)
                for item in unifiedStore.closet.prefix(moved) {
                    closetStore.merge([ClosetItem(name: item.title, category: ClosetItem.Category(rawValue: item.category) ?? .top,
                                                  colors: item.colors, pattern: "", material: item.material, styleTags: [],
                                                  formality: item.formality, season: "")])
                }
                announce(stylistStore.settings.polite("Done — added \(moved) to your closet"))
            } else {
                announce(stylistStore.settings.polite("Very well, I'll leave them in your finds"))
            }
            return
        }
        // Pending "Shall I check it over, sir?" condition inspection offer
        if let offerId = pendingConditionOfferItemId {
            pendingConditionOfferItemId = nil
            if let yes = Self.interpretYesNo(text) {
                transcript.append(TranscriptMessage(role: .user, text: text))
                if yes {
                    await startConditionInspection(targetItemId: offerId)
                } else {
                    announce(stylistStore.settings.polite("Very well"))
                }
                return
            }
        }
        if interviewStep != nil {
            await handleInterviewAnswer(text)
            return
        }
        if authStep != nil {
            await handleAuthenticityResponse(text)
            return
        }
        if conditionStepIndex != nil {
            await handleConditionStepResponse(text)
            return
        }
        // Stop guidance immediately on "stop", "found it", "got it"
        if guideController.isGuiding {
            let low = text.lowercased()
            if low.contains("stop") || low.contains("found it") || low.contains("got it") || low.contains("cancel") {
                transcript.append(TranscriptMessage(role: .user, text: text))
                guideController.stop(silent: true)
                announce(stylistStore.settings.polite("Splendid"))
                return
            }
        }
        // Upgrade 9: Butler voice commands (trips, basket, recall, compare, fitting room, home outfit, cost, condition)
        if let butlerCmd = ButlerCommand.parse(text), await handleButlerCommand(butlerCmd, text: text) {
            return
        }
        if let command = StylistCommand.parse(text, inStylistMode: isStylistMode),
           await handleStylistCommand(command, text: text) {
            return
        }
        if let command = ThriftCommand.parse(text), await handleThriftCommand(command, text: text) {
            return
        }
        // POV recording voice commands — local only, never a Claude request.
        // Checked before the `guard !isProcessing` below so stop/pause work
        // while Claude is still answering.
        if let command = RecordingCommand.parse(text: text) {
            await handleRecordingCommand(command, text: text)
            return
        }
        // Upgrade 8 Part B: "Which one?", "the other one", "the green one", "further left"
        if (isStylistMode || isThriftMode), CurrentViewResolver.looksLikePointing(text),
           await handlePointingQuery(text) {
            return
        }
        // Upgrade 11: instant zero-API learning of personal flaw tolerances ("I don't mind pilling", "stain comes out easy")
        if (isStylistMode || isThriftMode), handleFlawToleranceComment(text) {
            return
        }
        // Stylist mode: a comment about taste or fit teaches the style profile
        if isStylistMode, config.hasDirectKey, StylistCommand.looksLikeFeedback(text), await handleStyleFeedback(text) {
            return
        }
        guard !isProcessing else {
            notice = "Claude is still answering – wait a moment"
            goIdle()
            return
        }
        // This used to be "guard isConnected" – that completely blocked the no-PC (direct) route
        let currentRoute = route
        guard currentRoute != .none else {
            errorMessage = config.isConfigured ? "The PC isn't reachable right now" : "Add your Claude key first"
            showSetup = !config.isConfigured
            return
        }

        let id = "ios-\(UUID().uuidString.prefix(8))"
        let viaChannel = currentRoute == .pc && config.connectionMode == .channel
        let userMsgIndex = transcript.count
        transcript.append(TranscriptMessage(id: id, role: .user, text: text, delivered: !viaChannel))
        currentTranscription = ""
        isProcessing = true
        processingRoute = currentRoute
        errorMessage = nil
        goIdle() // while Claude is thinking, the app keeps responding to "Hey Claude"
        let wantsPhoto = (VisionIntent.needsImage(text)
            || isThriftMode
            || isStylistMode
            || Self.isStyleItemQuestion(text))
            && !Self.isWardrobePlanningQuestion(text)
        let captured = wantsPhoto ? await capturePreparedPhoto(mode: .rack, modeLabel: modeManager.activeMode.name, silent: true) : nil
        if let capId = captured?.captureId, transcript.indices.contains(userMsgIndex) {
            transcript[userMsgIndex].captureId = capId
        }
        let image = captured?.data
        if wantsPhoto && captured == nil {
            finishProcessing()
            return
        }

        if currentRoute == .direct {
            await sendDirect(text: text, image: image)
        } else if viaChannel {
            do {
                armWatchdog(replyTimeout: false)
                try await bridge.send(.init(id: id, text: text, source: activeFrameSource, mode: promptMode, image: image))
            } catch {
                errorMessage = UserFacingError.message(for: error, fallback: "Could not send the message")
                finishProcessing()
            }
        } else {
            await sendViaGateway(text: text, image: image)
        }
    }

    /// Captures a photo, applies eye-level calibration + face-blurring when from the glasses,
    /// stores the side-by-side pair in `chatCaptureStore`, and returns the exact JPEG sent to Claude.
    private func capturePreparedPhoto(mode: GazeTargetMode, modeLabel: String,
                                      preferHighRes: Bool = false, forceIPhone: Bool = false, requestedSource: FrameSourceType? = nil, silent: Bool = false) async -> PreparedCapture? {
        let raw = await captureRawPhoto(highResolution: preferHighRes, forceIPhone: forceIPhone, requestedSource: requestedSource, silent: silent)
        guard let raw, let rawUI = UIImage(data: raw.data) else { return nil }
        guard let prepared = prepareAndRecordImage(rawUI, mode: mode, modeLabel: modeLabel, fromGlasses: raw.source == .rayBan) else { return nil }
        return PreparedCapture(data: prepared.data, image: prepared.image, captureId: prepared.captureId, source: raw.source)
    }

    /// Prepares an existing UIImage at eye level (if from glasses), blurs faces, records into `chatCaptureStore`,
    /// and updates the Settings "Last scan crop" preview.
    private func prepareAndRecordImage(_ rawUI: UIImage, mode: GazeTargetMode, modeLabel: String,
                                       fromGlasses: Bool) -> PreparedCapture? {
        // Privacy: fail safely – a photo that cannot be privacy-checked is never sent or stored
        guard let rawUI = PrivacyImageProcessor.sanitizeForStorageOrNil(ImageTools.normalizedUp(rawUI)) else { return nil }
        let result: GazeCropResult
        if fromGlasses {
            result = ImageTools.prepareEyeLevel(
                rawUI,
                mode: mode,
                calibration: calibrationStore.calibration,
                headRollDegrees: rayBanManager.activeHeadRollDegrees()
            )
        } else {
            let up = ImageTools.normalizedUp(rawUI)
            result = GazeCropResult(
                originalOriented: up,
                cropped: up,
                normalizedBox: CGRect(x: 0, y: 0, width: 1, height: 1),
                wasClampedHard: false,
                rollAppliedDegrees: 0
            )
        }
        guard let safeCrop = PrivacyImageProcessor.sanitizeForStorageOrNil(result.cropped),
              let safeFull = PrivacyImageProcessor.sanitizeForStorageOrNil(result.originalOriented) else { return nil }
        guard let jpeg = ImageTools.jpeg(safeCrop, maxEdge: 1024, quality: 0.78) else { return nil }
        calibrationStore.recordLastScan(
            full: safeFull,
            crop: safeCrop,
            gazeBox: result.normalizedBox,
            clampedHard: result.wasClampedHard
        )
        let record = chatCaptureStore.record(
            fullImage: result.originalOriented,
            cropImage: safeCrop,
            gazeBox: result.normalizedBox,
            rollAppliedDegrees: result.rollAppliedDegrees,
            modeLabel: modeLabel,
            sourceLabel: fromGlasses ? "👓 Glasses" : "📱 iPhone",
            wasClampedHard: result.wasClampedHard,
            // Only verified when a real calibration run completed; the stored
            // "Sent" crop is the exact JPEG payload sent to Claude.
            calibrationVerified: calibrationStore.calibration.isVerified,
            sentJPEG: jpeg
        )
        guard let record else { return nil }
        return PreparedCapture(data: jpeg, image: safeCrop, captureId: record.id, source: fromGlasses ? .rayBan : .iPhone)
    }

    /// Speaks one short calibration guidance line without appending scan clutter.
    func speakCalibrationPrompt(_ text: String) {
        restAfterSpeech = true
        announcedScanHit = false
        speak(text, audioPath: nil)
    }

    func recordCalibrationSample(_ image: UIImage, mode: GazeTargetMode) {
        guard let prepared = prepareAndRecordImage(image, mode: mode, modeLabel: "Calibration", fromGlasses: true) else { return }
        transcript.append(TranscriptMessage(role: .system, text: mode == .rack ? "Rack calibration sample" : "Close-up calibration sample", captureId: prepared.captureId))
    }

    /// Saves completed calibration and logs the reference shot into chat (Prompt 12 Section 4 & 6).
    func completeCameraCalibration(_ updated: CameraCalibration, referenceFrame: UIImage?) {
        calibrationStore.calibration = updated
        var captureId: UUID?
        if let frame = referenceFrame {
            let result = ImageTools.prepareEyeLevel(frame, mode: .rack, calibration: updated, headRollDegrees: nil)
            // Privacy: fail safely – skip the chat record when the reference frame
            // cannot be privacy-checked (the calibration itself is still saved)
            if let safeFull = PrivacyImageProcessor.sanitizeForStorageOrNil(result.originalOriented),
               let safeCrop = PrivacyImageProcessor.sanitizeForStorageOrNil(result.cropped) {
                calibrationStore.recordLastScan(
                    full: safeFull,
                    crop: safeCrop,
                    gazeBox: result.normalizedBox,
                    clampedHard: result.wasClampedHard
                )
                captureId = chatCaptureStore.record(
                    fullImage: result.originalOriented,
                    cropImage: result.cropped,
                    gazeBox: result.normalizedBox,
                    rollAppliedDegrees: result.rollAppliedDegrees,
                    modeLabel: "Calibration",
                    sourceLabel: "👓 Glasses",
                    wasClampedHard: result.wasClampedHard,
                    calibrationVerified: updated.isVerified
                )?.id
            }
        }
        transcript.append(TranscriptMessage(
            role: .assistant,
            text: String(format: "Calibrated eye level, sir (Y %.2f, roll %.1f°).", updated.rackGaze.y, updated.rollOffsetDegrees),
            captureId: captureId
        ))
    }

    /// Photo for a question: iPhone viewfinder → current frame; glasses → silent frame from the live stream (no shutter sound)
    private func photoForQuestion() async -> Data? {
        await takePhoto()
    }

    private func takePhoto(requestedSource: FrameSourceType? = nil) async -> Data? {
        // In-conversation photo: silent frame from the live stream — no
        // shutter sound over JARVIS's voice (see captureSilentFrame).
        guard let prepared = await capturePreparedPhoto(mode: .rack, modeLabel: modeManager.activeMode.name, requestedSource: requestedSource, silent: true) else { return nil }
        lastPhoto = (prepared.data, Date())
        transcript.append(TranscriptMessage(role: .system, text: "Captured view", captureId: prepared.captureId))
        return prepared.data
    }

    /// Returns the raw photo AND the camera it actually came from — never infer the
    /// source from separate mutable connection state afterwards (it can change mid-capture).
    /// `forceIPhone` takes a one-shot close-up from the iPhone camera even when the
    /// glasses are connected (authenticity/condition "say phone").
    private func captureRawPhoto(highResolution: Bool = false, forceIPhone: Bool = false, requestedSource: FrameSourceType? = nil, silent: Bool = false) async -> (data: Data, source: FrameSourceType)? {
        refreshCameraSource()
        isCapturing = true
        defer { isCapturing = false }
        // The glasses failure that the iPhone fallback must report if it
        // cannot help either. Nil when the glasses were never tried.
        var glassesFailureMessage: String?
        if !forceIPhone, (requestedSource ?? activeFrameSource) == .rayBan {
            if silent {
                // In-conversation capture: a frame from the live stream only —
                // never the hardware photo request, so there is no shutter
                // sound over JARVIS's voice. No fallback to a loud capture.
                if let data = await rayBanManager.captureSilentFrame() {
                    return (data, .rayBan)
                }
                // No fresh glasses frame — fall through to the iPhone camera
                // below (a silent frame grab, never a hardware photo). The
                // "couldn't see clearly" message is only spoken if the phone
                // cannot help either.
                // Report this attempt's real failure when the manager
                // recorded one (e.g. the glasses are busy with another
                // app); otherwise keep the gentle fallback message.
                glassesFailureMessage = rayBanManager.lastCaptureFailure?.message
                    ?? "I couldn't see clearly just now, sir."
                transcript.append(TranscriptMessage(role: .system, text: "Silent capture: no fresh glasses frame"))
            } else {
                // Explicit photo request: the hardware capture (shutter
                // sound). Only here — never after a failed silent capture.
                if !rayBanManager.isRunning { try? rayBanManager.start() }
                switch await rayBanManager.capturePhotoResult(highResolution: highResolution) {
                case .success(let data): return (data, .rayBan)
                case .failure(let failure):
                    // Glasses failed — fall through to the iPhone camera below
                    // instead of failing outright, so JARVIS can still see
                    // something.
                    glassesFailureMessage = failure.message
                    print("[Jarvis] Glasses capture failed (\(failure.message)) – falling back to the iPhone camera")
                }
            }
        }
        guard UIApplication.shared.applicationState == .active else {
            // No iPhone fallback while backgrounded: report the glasses
            // failure that started this.
            if let message = glassesFailureMessage {
                notice = message
                transcript.append(TranscriptMessage(role: .system, text: message))
                if !typedConversation { speak(message, audioPath: nil) }
            } else {
                notice = "Open the app to use the iPhone camera, sir."
            }
            return nil
        }
        let wasRunning = cameraManager.isRunning
        if !wasRunning {
            guard (try? cameraManager.start()) != nil else { return nil }
            for _ in 0..<20 where !cameraManager.isRunning {
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        let photo = await cameraManager.capturePhoto()
        if !wasRunning { cameraManager.stop() }
        if let photo, let image = UIImage(data: photo) {
            CameraDiagnostics.shared.log("source=iPhone pixels=\(image.cgImage?.width ?? 0)x\(image.cgImage?.height ?? 0) orientation=\(image.imageOrientation.rawValue)")
            if let message = glassesFailureMessage {
                // The picture came from the phone, not the glasses — say so
                // once, so the user knows the viewpoint changed.
                notice = "Glasses camera unavailable — using the iPhone camera."
                transcript.append(TranscriptMessage(role: .system, text: "Glasses capture failed – fell back to iPhone camera"))
                if !typedConversation { speak("The glasses camera didn't answer, sir — I'm looking through the iPhone instead.", audioPath: nil) }
            }
            return (photo, .iPhone)
        }
        // Both cameras failed: report the original glasses failure (the
        // reason the user asked about), not the fallback's.
        if let message = glassesFailureMessage {
            notice = message
            transcript.append(TranscriptMessage(role: .system, text: message))
            if !typedConversation { speak(message, audioPath: nil) }
            return nil
        }
        notice = "The iPhone camera returned no image"
        return nil
    }

    /// No PC: directly to the Claude API; phone actions and photos run locally
    private func sendDirect(text: String, image: Data?) async {
        do {
            // Optional local calendar outfit/timing context (today & tomorrow only; never sent to price APIs)
            let calendarBlock = calendarProvider.chatContextBlock(for: text) ?? ""
            // If the user asks a wardrobe/style question from any mode, automatically supply the Jarvis Stylist + Closet prompt
            let usesStylist = isStylistMode || (!isThriftMode && (Self.isWardrobePlanningQuestion(text) || Self.isStyleItemQuestion(text)))
            let effectiveMode: VisionMode
            if usesStylist && !isStylistMode {
                effectiveMode = VisionMode.makeStylist(prompt: StylistPrompts.chat(
                    settings: stylistStore.settings,
                    thrift: thriftStore.settings,
                    profile: styleStore.profile,
                    marketplace: priceStore.settings.marketplace,
                    closetSummary: closetStore.compactSummary
                ))
            } else {
                effectiveMode = promptMode
            }

            // Escalate from Haiku 5.5 to Sonnet 5.5 ONLY on "think harder" or a price decision above the user's budget
            let activeTagPrice = stylistScanner.currentItem()?.item.tagPrice ?? thriftScanner.lastScan?.result.tagPrice
            let escalateSonnet = Self.shouldEscalateToSonnet(text: text, budget: styleStore.profile.budgetPerItem,
                                                             activeTagPrice: activeTagPrice)
            var options = DirectClaudeClient.RequestOptions()
            if escalateSonnet {
                options.modelOverride = "claude-sonnet-5-5"
                options.shortAnswer = false
                transcript.append(TranscriptMessage(role: .system, text: "⚡ Escalated to Claude Sonnet 5.5"))
            } else {
                options.shortAnswer = usesStylist || isThriftMode
            }
            // Prompt caching order: stable rules + cheat sheet first, frozen profile snapshot second, dynamic context last
            var dynamicPrefix = calendarBlock
            if usesStylist {
                options.stableModeRules = StylistPrompts.chatStable(settings: stylistStore.settings, thrift: thriftStore.settings)
                options.profileSummary = styleStore.profile.summary
                let closet = closetStore.compactSummary
                if !closet.isEmpty { dynamicPrefix += "[Owned closet:\n\(closet)]\n" }
            } else if isThriftMode {
                options.stableModeRules = thriftStore.settings.chatPrompt(marketplace: priceStore.settings.marketplace)
            }
            let effectiveQuestion = dynamicPrefix + text

            let answer = try await directClient.ask(effectiveQuestion, image: image, mode: effectiveMode, config: config,
                                                    memory: config.memoryEnabled ? memory.texts : nil,
                                                    options: options) { [weak self] name, input in
                await self?.executeDirectTool(name: name, input: input)
                    ?? DirectClaudeClient.ToolOutput(text: "App not available", isError: true)
            }
            transcript.append(TranscriptMessage(role: .assistant, text: answer.text, toolCalls: answer.toolsUsed))
            sessionQuestions += 1
            sessionUsage.add(answer.usage)
            sessionModel = answer.model
            usageTracker.recordClaude(answer.usage, model: answer.model, isScan: false)
            if thriftScanner.isScanning { thriftScanner.addUsage(answer.usage) }
            if stylistScanner.isScanning { stylistScanner.addUsage(answer.usage) }
            finishProcessing()
            let trimmedReply = answer.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let endsWithQuestion = trimmedReply.hasSuffix("?")
            let spokenReply: String
            if config.autoListen && !endsWithQuestion && !stylistScanner.isScanning && !thriftScanner.isScanning {
                awaitingDismissFollowUp = true
                spokenReply = trimmedReply + " Can I help you with anything else, sir?"
            } else {
                awaitingDismissFollowUp = false
                spokenReply = answer.text
            }
            speak(spokenReply, audioPath: nil)
        } catch {
            errorMessage = UserFacingError.message(for: error, fallback: "Could not reach Claude")
            finishProcessing()
        }
    }

    /// Escalate to Sonnet only when the user says "think harder" or asks about a price above their budget
    private static func shouldEscalateToSonnet(text: String, budget: Int, activeTagPrice: Double?) -> Bool {
        let lower = text.lowercased()
        if lower.contains("think harder") || lower.contains("deep think") || lower.contains("use sonnet") {
            return true
        }
        guard budget > 0 else { return false }
        let isDecision = lower.contains("buy") || lower.contains("worth") || lower.contains("price") || lower.contains("should i")
        if isDecision, let tag = activeTagPrice, tag > Double(budget) { return true }
        // Check for an explicit dollar figure in a buying question (e.g. "is this worth $180?")
        if isDecision, let regex = try? NSRegularExpression(pattern: "\\$\\s*(\\d+(?:\\.\\d+)?)") {
            let range = NSRange(lower.startIndex..., in: lower)
            for match in regex.matches(in: lower, range: range) {
                if let r = Range(match.range(at: 1), in: lower), let amount = Double(lower[r]), amount > Double(budget) {
                    return true
                }
            }
        }
        return false
    }

    private func executeDirectTool(name: String, input: [String: Any]) async -> DirectClaudeClient.ToolOutput {
        switch name {
        case "take_photo":
            refreshCameraSource()
            let requested: FrameSourceType = input["source"] as? String == "glasses" ? .rayBan
                : input["source"] as? String == "iphone" ? .iPhone : activeFrameSource
            guard let photo = await takePhoto(requestedSource: requested) else {
                return DirectClaudeClient.ToolOutput(text: "Camera capture failed. Requested source=\(requested). \(rayBanManager.diagnosticReport) Report only these measured states. Unknown conditions remain unknown. Offer iPhone capture explicitly if glasses capture failed.", isError: true)
            }
            return DirectClaudeClient.ToolOutput(text: "Current image. Source=\(requested). Capture kind=\(requested == .rayBan ? rayBanManager.lastCaptureKind : "iPhone photo")", imageJPEG: photo)
        case "phone_action":
            guard let kind = (input["action"] as? String).flatMap(PhoneAction.Kind.init(rawValue:)) else {
                return DirectClaudeClient.ToolOutput(text: "Unknown action", isError: true)
            }
            let action = PhoneAction(
                id: UUID().uuidString, kind: kind,
                durationSeconds: input["duration_seconds"] as? Int,
                time: input["time"] as? String,
                date: input["date"] as? String,
                label: input["label"] as? String,
                contact: input["contact"] as? String,
                number: input["number"] as? String,
                text: input["text"] as? String,
                destination: input["destination"] as? String
            )
            let result = await phoneActions.handle(action)
            transcript.append(TranscriptMessage(role: .system, text: (result.ok ? "📱 " : "⚠️ ") + result.message))
            return DirectClaudeClient.ToolOutput(text: result.message, isError: !result.ok)
        case "remember":
            guard config.memoryEnabled, let saved = memory.add(input["fact"] as? String ?? "") else {
                return DirectClaudeClient.ToolOutput(text: "Nothing saved (empty or memory off)", isError: true)
            }
            directClient.acknowledgeMemory(memory.texts)
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Remembered: \(saved)"))
            return DirectClaudeClient.ToolOutput(text: "Remembered – \(memory.items.count) entries in memory.")
        case "forget":
            let removed = memory.forget(matching: input["fact"] as? String ?? "")
            guard !removed.isEmpty else { return DirectClaudeClient.ToolOutput(text: "Nothing is saved about that.") }
            directClient.acknowledgeMemory(memory.texts)
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Forgotten: \(removed.joined(separator: ", "))"))
            return DirectClaudeClient.ToolOutput(text: "Deleted: \(removed.joined(separator: " | "))")
        default:
            return DirectClaudeClient.ToolOutput(text: "Unknown tool \(name)", isError: true)
        }
    }

    private func sendViaGateway(text: String, image: Data?) async {
        let mode = promptMode
        // Only send the mode context when it changes (the conversation remembers it)
        var prefix = lastGatewayMode == mode.id ? "" : "[Mode \"\(mode.name)\": \(mode.systemPrompt)]\n\n"
        lastGatewayMode = mode.id
        // Memory once per conversation (the gateway remembers the history); remembering only works in the app there
        if config.memoryEnabled, !gatewayMemorySent, !memory.items.isEmpty {
            prefix = MemoryStore.promptBlock(memory.texts) + "\n" + prefix
        }
        gatewayMemorySent = true
        do {
            let response = try await bridge.chatREST(text: prefix + text, images: image.map { [$0] } ?? [])
            transcript.append(TranscriptMessage(role: .assistant, text: response.text, toolCalls: response.tool_calls.map(\.name)))
            finishProcessing()
            speak(response.text, audioPath: nil)
        } catch {
            errorMessage = UserFacingError.message(for: error, fallback: "Could not reach Claude")
            finishProcessing()
        }
    }

    private func handleReply(_ reply: ClaudeBridge.Reply) {
        transcript.append(TranscriptMessage(id: reply.id, role: .assistant, text: reply.text, attachments: reply.attachments))
        finishProcessing()
        if reply.audioPath == nil && reply.audioData == nil {
            transcript.append(TranscriptMessage(role: .system, text: "🔈 [build \(Self.buildNumber)] The PC sent no voice audio – using the iPhone voice"))
        }
        speak(reply.text, audioPath: reply.audioPath, audioData: reply.audioData)
    }

    private static var buildNumber: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    private func speak(_ text: String, audioPath: String?, audioData: Data? = nil) {
        if typedConversation && !config.speakTypedReplies {
            state = restingState
            return
        }
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lastSpokenText = text
        }
        speechManager.stopListening()
        audioSleepTask?.cancel()
        audioSleepTask = nil
        speechManager.allowsMicrophoneDuringSpeech = !typedConversation
        state = .speaking
        if let audioData {
            speechManager.playAudioData(audioData)
        } else if let audioPath, let request = bridge.fileRequest(audioPath) {
            speechManager.playRemoteAudio(request: request, fallbackText: text)
        } else {
            if let audioPath {
                transcript.append(TranscriptMessage(role: .system, text: "🔈 Could not build the voice audio address (\(audioPath)) – using the iPhone voice"))
            }
            speechManager.speak(text)
        }
    }

    private func finishProcessing() {
        watchdog?.cancel()
        watchdog = nil
        isProcessing = false
        if state == .thinking { state = restingState }
        applyPendingFrameSource()
    }

    /// The app used to get stuck on "Thinking" forever without a reply.
    private func armWatchdog(replyTimeout: Bool) {
        watchdog?.cancel()
        let delay = replyTimeout ? self.replyTimeout : ackTimeout
        watchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self, self.isProcessing else { return }
            self.errorMessage = replyTimeout
                ? "No reply from Claude – is Claude Code still running? Check the terminal for approvals."
                : "Message did not arrive – is Claude Code running with the channel?"
            self.finishProcessing()
        }
    }

    // MARK: - Photo on request (tool request_photo)

    private func handleCaptureRequest(id: String, reason: String?) async {
        notice = "📸 Claude is taking a photo" + (reason.map { ": \($0)" } ?? "")
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        let photo = await takePhoto()
        if photo == nil { notice = "Photo not possible – glasses ready?" }
        do {
            // Reply even without a photo – otherwise Claude waits in vain
            try await bridge.send(.init(id: "photo-\(UUID().uuidString.prefix(8))",
                                        text: photo == nil ? "(Photo not possible – camera not ready)" : "",
                                        source: activeFrameSource, mode: promptMode, image: photo, inReplyTo: id))
        } catch {
            errorMessage = UserFacingError.message(for: error, fallback: "Could not send the photo")
        }
    }

    // MARK: - Phone actions (tool phone_action)

    private func handlePhoneAction(_ action: PhoneAction) async {
        let result = await phoneActions.handle(action)
        transcript.append(TranscriptMessage(role: .system, text: (result.ok ? "📱 " : "⚠️ ") + result.message))
        if phoneActions.confirmation != nil {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
        do {
            try await bridge.sendActionResult(id: action.id, result: result)
        } catch {
            errorMessage = UserFacingError.message(for: error, fallback: "Could not send the result to the PC")
        }
    }

    func confirmAction(_ option: ActionConfirmation.Option) {
        transcript.append(TranscriptMessage(role: .system, text: "✅ \(option.label)"))
        phoneActions.confirm(option)
    }

    func dismissAction() {
        phoneActions.dismissConfirmation()
        transcript.append(TranscriptMessage(role: .system, text: "⛔ Cancelled"))
    }

    // MARK: - Memory

    /// Send the memory list to Claude on the PC (channel only; direct and gateway get it with the question)
    private func syncMemory() {
        gatewayMemorySent = false
        Task {
            do {
                try await bridge.sendMemory(memory.texts, enabled: config.memoryEnabled)
            } catch {
                print("[Memory] Sync with the PC failed: \(error.localizedDescription)")
            }
        }
    }

    /// Claude on the PC remembered or forgot something
    private func applyMemoryFromPC(op: String, items: [String]) {
        guard config.memoryEnabled else { return }
        switch op {
        case "add":
            items.forEach { memory.add($0, notify: false) }
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Remembered: \(items.joined(separator: ", "))"))
        case "remove":
            memory.remove(texts: items, notify: false)
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Forgotten: \(items.joined(separator: ", "))"))
        default:
            break
        }
    }

    // MARK: - Approvals (permission relay)

    private func handlePermissionRequest(_ request: PermissionRequest) {
        pendingPermission = request
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        // Hands-free: read the question aloud, then answer with "yes"/"no"
        let question = "Claude wants to run \(request.toolName). \(request.description). Allow?"
        speak(question, audioPath: nil)
    }

    func answerPermission(_ request: PermissionRequest, allow: Bool) async {
        pendingPermission = nil
        do {
            try await bridge.sendPermission(requestId: request.id, allow: allow)
            transcript.append(TranscriptMessage(role: .system, text: allow ? "✅ \(request.toolName) allowed" : "⛔ \(request.toolName) denied"))
        } catch {
            errorMessage = UserFacingError.message(for: error, fallback: "Could not send your answer to the PC")
        }
    }

    private static let yesWords = ["ja", "jawohl", "jo", "erlauben", "erlaube", "okay", "ok", "klar", "mach", "yes", "gerne", "anrufen", "senden", "los", "yeah", "yep", "sure", "allow", "approve", "go", "call", "send", "please", "sí", "si", "dale", "claro", "listo", "permitir", "permito", "aprobar", "llamar", "enviar", "manda", "mandá", "vale", "adelante", "bueno"]
    private static let noWords = ["nein", "nö", "ne", "nicht", "ablehnen", "lehne", "stopp", "stop", "no", "abbrechen", "nope", "deny", "reject", "cancel", "never", "nop", "nunca", "cancelar", "cancela", "cancelá", "rechazar", "rechaza", "detente", "basta"]

    /// Read "yes"/"no" from a spoken answer (nil = unclear)
    static func interpretYesNo(_ text: String) -> Bool? {
        let words = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        let saysNo = words.contains { noWords.contains($0) }
        let saysYes = words.contains { yesWords.contains($0) }
        if saysNo { return false } // when in doubt, deny
        return saysYes ? true : nil
    }

    // MARK: - Thrift mode

    var isThriftMode: Bool { modeManager.activeMode.id == VisionMode.thrift.id }

    /// The active mode as sent to Claude – Thrift mode carries the user's sizes, platform, marketplace and cheat sheet
    private var promptMode: VisionMode {
        let market = priceStore.settings.marketplace
        if isThriftMode { return VisionMode.makeThrift(prompt: thriftStore.settings.chatPrompt(marketplace: market)) }
        if isStylistMode {
            return VisionMode.makeStylist(prompt: StylistPrompts.chat(settings: stylistStore.settings,
                                                                      thrift: thriftStore.settings,
                                                                      profile: styleStore.profile,
                                                                      marketplace: market,
                                                                      closetSummary: closetStore.compactSummary))
        }
        return modeManager.activeMode
    }

    /// Visual style questions ("Look at this jacket. Does it fit the style I'm trying to build?")
    private static func isStyleItemQuestion(_ text: String) -> Bool {
        let lower = text.lowercased()
        let cues = ["fit the style", "fit my style", "style i'm trying to build", "style i am trying to build",
                    "suit my colors", "my color palette", "wear this with", "look on me", "does it fit me"]
        return cues.contains(where: { lower.contains($0) })
    }

    /// Outfit-planning questions that use the saved profile & closet without needing a live camera snap.
    private static func isWardrobePlanningQuestion(_ text: String) -> Bool {
        let lower = text.lowercased()
        let visualCues = ["look at", "this jacket", "this shirt", "this sweater", "this coat", "this pant",
                          "these pants", "this one", "see", "on me", "fit me", "tag", "holding", "in front"]
        if visualCues.contains(where: { lower.contains($0) }) { return false }
        let planCues = ["what should i wear", "wear to university", "wear to class", "wear to school",
                        "going out with friends", "after class", "what should i change", "outfit for",
                        "my wardrobe", "my closet", "my style"]
        return planCues.contains(where: { lower.contains($0) })
    }

    private func setupThrift() {
        let scanner = thriftScanner
        scanner.currentImage = { [weak self] in self?.activeScanImage() }
        scanner.cameraRunning = { [weak self] in
            guard let self else { return false }
            if self.activeFrameSource == .rayBan {
                self.rayBanManager.keepScanCameraAlive()
                return self.rayBanManager.isRunning
            }
            return self.cameraManager.isRunning
        }
        scanner.mayScanNow = { [weak self] in
            guard let self else { return false }
            // People talking nearby only delay the announcement, never the looking –
            // otherwise a busy shop would stop the scan completely
            return !self.isProcessing && !self.speechManager.isSpeaking
                && !self.tripStore.fittingRoomActive
                && (self.state == .standby || self.state == .idle)
        }
        scanner.addressPrefix = { [weak self] in self?.stylistStore.settings.addressPrefix ?? "Sir, " }
        scanner.taste = { [weak self] in self?.styleStore.profile.summary ?? "" }
        scanner.onTick = { [weak self] in self?.speakPendingFind() }
        scanner.onProblem = { [weak self] problem in
            guard let self, !self.isProcessing, !self.speechManager.isSpeaking else { return }
            self.announce(problem.spoken)
        }
        scanner.settings = { [weak self] in self?.thriftStore.settings ?? ThriftSettings() }
        scanner.marketplace = { [weak self] in self?.priceStore.settings.marketplace ?? .ebayCA }
        scanner.budgetPerItem = { [weak self] in self?.styleStore.profile.budgetPerItem ?? 0 }
        scanner.apiKey = { [weak self] in self?.config.anthropicAPIKey ?? "" }
        scanner.lookupPrice = { [weak self] brand, item, size, photo in
            guard let self else { return PriceLookupBundle() }
            // Scanner hit photos are already eye-level crops – do not crop them again
            return await self.priceStore.lookupPrice(brand: brand, item: item, size: size, image: photo, alreadyCroppedImage: true)
        }
        scanner.identifyWithVision = { [weak self] photo in
            guard let self else { return nil }
            return await self.priceStore.identifyWithVision(image: photo)
        }
        scanner.matchLiked = { [weak self] photo in
            guard let snapshot = self?.likedStore.snapshotForMatching(), !snapshot.isEmpty else { return nil }
            return await Task.detached(priority: .utility) {
                LikedItemsStore.match(image: photo, against: snapshot)
            }.value
        }
        scanner.onFrameSent = { [weak self] in
            if self?.thriftStore.settings.tickSound == true { Chime.shared.playTick() }
        }
        scanner.onCalendarCheck = { [weak self] in self?.checkCalendarDuringScan(stylist: false) }
        scanner.onClaudeUsage = { [weak self] usage in
            self?.usageTracker.recordClaude(usage, model: ThriftScanClient.model, isScan: true)
        }
        scanner.onDeviceSkip = { [weak self] in self?.usageTracker.recordOnDeviceSkip() }
        scanner.onScanPrepared = { [weak self] eyeLevel, usedFallback in
            guard let self else { return }
            // Privacy: fail safely – skip the last-scan preview when the frame
            // cannot be privacy-checked (the chat record below fails safely on its own)
            if let safeFull = PrivacyImageProcessor.sanitizeForStorageOrNil(eyeLevel.originalOriented),
               let safeCrop = PrivacyImageProcessor.sanitizeForStorageOrNil(eyeLevel.cropped) {
                self.calibrationStore.recordLastScan(
                    full: safeFull,
                    crop: safeCrop,
                    gazeBox: eyeLevel.normalizedBox,
                    clampedHard: eyeLevel.wasClampedHard
                )
            }
            self.chatCaptureStore.record(
                fullImage: eyeLevel.originalOriented,
                cropImage: eyeLevel.cropped,
                gazeBox: eyeLevel.normalizedBox,
                rollAppliedDegrees: eyeLevel.rollAppliedDegrees,
                modeLabel: "Thrift",
                sourceLabel: self.liveScanSourceLabel,
                wasClampedHard: eyeLevel.wasClampedHard,
                usedFullFrameFallback: usedFallback,
                addToRecentStrip: true,
                calibrationVerified: self.calibrationStore.calibration.isVerified
            )
        }
        scanner.onHit = { [weak self] result, evidence in self?.announceScanHit(result, evidence: evidence) }
        scanner.onStop = { [weak self] reason in self?.thriftScanStopped(reason) }

        rayBanManager.$hingesOpen
            .removeDuplicates()
            .sink { [weak self] open in
                // A phone-only scan does not depend on the glasses – leave it running
                if open == false, self?.liveScanSource == .rayBan { self?.thriftScanner.stop(.glassesFolded) }
            }
            .store(in: &cancellables)
        rayBanManager.$donned
            .removeDuplicates()
            .sink { [weak self] worn in
                if worn == false, self?.liveScanSource == .rayBan { self?.thriftScanner.stop(.glassesOff) }
            }
            .store(in: &cancellables)
        modeManager.$activeMode
            .map(\.id)
            .removeDuplicates()
            .sink { [weak self] id in if id != VisionMode.thrift.id { self?.thriftScanner.stop(.modeChanged) } }
            .store(in: &cancellables)
    }

    /// Start button in Thrift mode and "start thrift mode" / "start scanning"
    func startThriftScan() {
        guard !thriftScanner.isScanning else {
            announce("Thrift mode is already on.")
            return
        }
        guard config.hasDirectKey else {
            showSetup = true
            announce("I need your Claude API key before I can look for you. Please add it here.")
            return
        }
        // From here on it is hands-free, also when it was started by tapping or typing
        typedConversation = false
        pendingFinds.clear()
        // Glasses path still needs the glasses registered; the iPhone camera
        // scans on its own when no glasses are connected (phone-only mode).
        if activeFrameSource == .rayBan {
            guard rayBanManager.isRegistered else {
                showSetup = true
                announce(GlassesCaptureFailure.notRegistered.message)
                return
            }
        }
        liveScanSource = activeFrameSource
        spottedFinds = []
        if !isThriftMode { modeManager.setActiveMode(VisionMode.thrift) }
        isStartingScan = true
        goIdle()
        Task { [weak self] in
            guard let self else { return }
            defer { self.isStartingScan = false }
            if self.activeFrameSource == .iPhone {
                // Phone-only scan: iPhone camera + frame pump to the pause detector.
                let started = await self.startPhoneCameraForScan()
                guard started else {
                    self.liveScanSource = nil
                    self.announce("The iPhone camera did not start, so thrift mode is off.")
                    return
                }
                guard self.isThriftMode else {
                    self.liveScanSource = nil
                    return
                }
                self.priceStore.resetSessionCounts()
                self.calendarProvider.resetSessionWarnings()
                self.usageTracker.scanStarted()
                self.startPhoneScanPump(detector: self.thriftScanner.detector)
                self.thriftScanner.start()
                self.transcript.append(TranscriptMessage(role: .system, text: "🏷 Thrift mode on – scanning with the iPhone camera (2 fps, On pause)"))
                self.announce("Thrift mode on — with the iPhone camera.", note: false)
                return
            }
            // Sleeping glasses can take half a minute – don't leave the user in silence
            let slowStart = Task { [weak self, slowStartNotice = self.slowStartNotice] in
                try? await Task.sleep(nanoseconds: slowStartNotice)
                guard !Task.isCancelled, let self, !self.speechManager.isSpeaking else { return }
                self.announce("Waking the glasses, one moment.", note: false)
            }
            let started = await self.rayBanManager.beginScanning(detector: self.thriftScanner.detector, lowFrameRate: true)
            slowStart.cancel()
            guard started else {
                self.liveScanSource = nil
                self.announce(self.glassesFailureText)
                return
            }
            // Stopped or switched mode while the camera was starting
            guard self.isThriftMode, self.rayBanManager.scanning else {
                self.rayBanManager.endScanning()
                self.liveScanSource = nil
                return
            }
            self.priceStore.resetSessionCounts()
            self.calendarProvider.resetSessionWarnings()
            self.usageTracker.scanStarted()
            self.thriftScanner.start()
            self.transcript.append(TranscriptMessage(role: .system, text: "🏷 Thrift mode on – scanning (2 fps, On pause)"))
            let hint = self.explainedThriftMode ? "" : " Just look around, I'll speak up when I see something good."
            self.explainedThriftMode = true
            self.announce(self.stylistStore.settings.polite("Thrift mode on") + hint, note: false)
        }
    }

    /// Why the glasses camera is not running, in words the user can act on
    private var glassesFailureText: String {
        rayBanManager.lastCaptureFailure?.message
            ?? "Sir, the glasses camera did not start. Put the glasses on and check that they are connected in the Meta AI app."
    }

    /// Stop button and "stop thrift mode" / "stop scanning"
    func stopThriftScan() {
        stopPhoneScanPump()
        if thriftScanner.isScanning {
            // onStop → thriftScanStopped clears liveScanSource + ends the glasses session
            thriftScanner.stop(.user)
        } else {
            if liveScanSource == .rayBan { rayBanManager.endScanning() } // still starting up
            liveScanSource = nil
        }
    }

    private func thriftScanStopped(_ reason: ThriftScanner.StopReason) {
        stopPhoneScanPump()
        usageTracker.scanStopped()
        // Only end the glasses session when the scan actually ran on the glasses
        if liveScanSource == .rayBan { rayBanManager.endScanning() }
        liveScanSource = nil
        transcript.append(TranscriptMessage(role: .system, text: "🏷 \(reason.note)"))
        // Don't talk over an answer that is on its way – the transcript line is enough then
        guard !isProcessing else { return }
        if reason == .cameraUnavailable, let failure = rayBanManager.lastCaptureFailure {
            announce(failure.message, note: false)
        } else {
            announce(reason.spoken, note: false)
        }
        applyPendingFrameSource()
    }

    /// Speak a short status line, then go back to rest (no follow-up listening)
    private func announce(_ text: String, note: Bool = true) {
        if note { transcript.append(TranscriptMessage(role: .system, text: "🏷 \(text)")) }
        restAfterSpeech = true
        announcedScanHit = false
        speak(text, audioPath: nil)
    }

    // MARK: - POV recording

    /// Start a POV recording from the active camera (glasses when connected,
    /// iPhone camera otherwise). The same stream the AI sees is reused.
    func startPOVRecording() {
        Task { await startPOVRecordingAsync() }
    }

    func stopPOVRecording() {
        Task {
            if let saved = await stopPOVRecordingAsync() {
                announce("Video saved — \(saved.durationLabel). You'll find it in Settings, Advanced, Glasses and camera.")
            }
        }
    }

    func pausePOVRecording() {
        povRecorder.pause()
    }

    func resumePOVRecording() {
        Task { await resumePOVRecordingAsync() }
    }

    private func startPOVRecordingAsync() async {
        guard povRecorder.state == .idle else { return }
        // Wake the camera for the active source so frames are flowing before arming.
        activeSource.prepareCapture()
        if activeFrameSource == .iPhone, !cameraManager.isRunning {
            _ = await startPhoneCameraForScan()
        }
        applyPOVMicSource()
        povRecorder.start(videoSource: activeFrameSource,
                          micLabel: AudioSessionManager.shared.microphoneLabel)
        let started = povRecorder.state == .recording
        rayBanManager.recordingActive = started
        cameraManager.recordingActive = started
        speechManager.povRecordingActive = started
        if started {
            announce("Recording started — \(povRecorder.videoSourceLabel) video, \(povRecorder.micLabel).")
        } else if let error = povRecorder.lastError {
            announce("I couldn't start the recording: \(error)")
        }
    }

    /// Stops the recording, saves the file, and restores the pre-recording mic setup.
    private func stopPOVRecordingAsync() async -> POVRecording? {
        let saved = await povRecorder.stop()
        rayBanManager.recordingActive = false
        cameraManager.recordingActive = false
        speechManager.povRecordingActive = false
        restorePOVMicSource()
        return saved
    }

    private func resumePOVRecordingAsync() async {
        guard povRecorder.state == .paused else {
            announce(povRecorder.state == .recording ? "Already recording." : "Nothing is recording right now.")
            return
        }
        if povRecorder.recordingFromGlasses, !rayBanManager.glassesConnected {
            announce("The glasses are still disconnected, so I can't resume the recording yet.")
            return
        }
        povRecorder.resume()
        announce("Recording resumed.")
    }

    /// Applies the recording's chosen microphone (Settings → Recording) by
    /// switching the voice quality — the same mechanism as the voice-quality
    /// setting, so the existing engine-restart path handles the route change.
    /// Automatic leaves the current setup alone.
    private func applyPOVMicSource() {
        guard let quality = povRecorder.micSource.voiceQuality else { return }
        let audio = AudioSessionManager.shared
        guard audio.quality != quality else { return }
        povRecorder.previousVoiceQuality = audio.quality
        audio.quality = quality
        if speechManager.isListening && !speechManager.isSpeaking {
            try? audio.configureForVoiceChat()
        }
    }

    /// Restores the voice quality from before the recording — but only if the
    /// user hasn't changed it themselves since (their choice wins).
    private func restorePOVMicSource() {
        guard let previous = povRecorder.previousVoiceQuality else { return }
        povRecorder.previousVoiceQuality = nil
        guard let applied = povRecorder.micSource.voiceQuality else { return }
        let audio = AudioSessionManager.shared
        guard audio.quality == applied, audio.quality != previous else { return }
        audio.quality = previous
        if speechManager.isListening && !speechManager.isSpeaking {
            try? audio.configureForVoiceChat()
        }
    }

    /// POV recording voice commands — local only, never a Claude request.
    private func handleRecordingCommand(_ command: POVRecordingCommand, text: String) async {
        transcript.append(TranscriptMessage(role: .user, text: text))
        switch command {
        case .start:
            if povRecorder.state == .recording {
                announce("Already recording.")
            } else if povRecorder.state == .paused {
                await resumePOVRecordingAsync()
            } else {
                await startPOVRecordingAsync()
            }
        case .stop, .save:
            guard povRecorder.isActive else {
                announce("Nothing is recording right now.")
                return
            }
            if let saved = await stopPOVRecordingAsync() {
                announce("Video saved — \(saved.durationLabel). You'll find it in Settings, Advanced, Glasses and camera.")
            } else {
                announce("Recording stopped, but there was no video to save.")
            }
        case .pause:
            guard povRecorder.state == .recording else {
                announce("Nothing is recording right now.")
                return
            }
            povRecorder.pause()
            announce("Recording paused.")
        case .resume:
            await resumePOVRecordingAsync()
        case .duration:
            guard povRecorder.isActive else {
                announce("Nothing is recording right now.")
                return
            }
            announce("We've been recording for \(povRecorder.elapsedSpoken).")
        }
    }

    /// Worth announcing (the scanner already checked confidence, minimum resale and repeats)
    private func announceScanHit(_ result: ThriftScanResult, evidence: PriceEvidence?) {
        guard thriftScanner.isScanning else { return }
        let tag = evidence?.displayRange ?? result.resale
        var captureId: UUID?
        if let hit = thriftScanner.lastHit, let eye = hit.eyeLevelCapture {
            captureId = chatCaptureStore.record(
                fullImage: eye.originalOriented,
                cropImage: eye.cropped,
                gazeBox: eye.normalizedBox,
                rollAppliedDegrees: eye.rollAppliedDegrees,
                modeLabel: "Thrift",
                sourceLabel: liveScanSourceLabel,
                wasClampedHard: eye.wasClampedHard,
                usedFullFrameFallback: hit.usedFullFrameFallback,
                calibrationVerified: calibrationStore.calibration.isVerified
            )?.id
        }
        transcript.append(TranscriptMessage(role: .assistant,
            text: "🏷 \(result.say)" + (tag.isEmpty ? "" : " (\(tag))"),
            captureId: captureId))
        let photo = thriftScanner.lastHit?.photo
        let title = [result.brand, result.item].filter { !$0.isEmpty }.joined(separator: " ")
        let saved = unifiedStore.upsert(UnifiedItem(
            tripId: tripStore.activeTrip?.id,
            storeName: tripStore.activeTrip?.storeName ?? "",
            brand: result.brand, itemType: result.item,
            colors: result.color.isEmpty ? [] : [result.color],
            conditionNotes: result.conditionWarning,
            tagPrice: result.tagPrice, priceEvidence: evidence, resaleText: tag,
            verdictReason: thriftScanner.lastHit?.verdictReason ?? "",
            status: .flagged
        ), photo: photo)
        currentFocusItemId = saved.id
        let find = SpottedFind(id: UUID(), itemId: saved.id, title: title.prefix(1).uppercased() + title.dropFirst(), line: result.say,
                               price: tag, image: photo, date: Date())
        spottedFinds.insert(find, at: 0)
        if spottedFinds.count > maxSpottedFinds { spottedFinds.removeLast() }
        if isInBackground { FindNotifier.post(find) }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        // Speaking may have to wait for a quiet moment; the scanner asks again on every tick
        pendingFinds.add(result.say)
        speakPendingFind()
    }

    private func speakPendingFind() {
        guard thriftScanner.isScanning, !isProcessing, !speechManager.isSpeaking,
              !tripStore.fittingRoomActive, state == .standby || state == .idle,
              let line = pendingFinds.next(othersTalking: speechManager.isHumanConversationActive) else { return }
        speechManager.stopListening()
        state = .speaking
        Chime.shared.playFind()
        Task { [weak self, findChimeLead] in
            try? await Task.sleep(nanoseconds: findChimeLead)
            guard let self, self.state == .speaking, !self.speechManager.isSpeaking else { return }
            self.restAfterSpeech = false
            self.announcedScanHit = true
            self.speak(line, audioPath: nil)
        }
    }

    /// - Returns: true if the command was handled (otherwise it goes to Claude as a normal question)
    private func handleThriftCommand(_ command: ThriftCommand, text: String) async -> Bool {
        switch command {
        case .start:
            transcript.append(TranscriptMessage(role: .user, text: text))
            startThriftScan()
        case .stop:
            transcript.append(TranscriptMessage(role: .user, text: text))
            if thriftScanner.isScanning { stopThriftScan() } else { announce("Thrift mode is already off.") }
        case .goodCall, .badCall, .saveThat, .boughtIt:
            guard isThriftMode else { return false }
            transcript.append(TranscriptMessage(role: .user, text: text))
            await saveThriftFind(command)
        case .priceCheck:
            guard isThriftMode, priceStore.settings.hasAnyPriceSource, config.hasDirectKey else { return false }
            transcript.append(TranscriptMessage(role: .user, text: text))
            await runLivePriceCheck(stylist: false)
        }
        return true
    }

    private func saveThriftFind(_ command: ThriftCommand) async {
        if command == .goodCall || command == .badCall {
            guard let hit = thriftScanner.lastHit ?? lastPriceCheckHit else {
                announce("There's no find to rate yet.")
                return
            }
            let verdict: ThriftFind.Verdict = command == .goodCall ? .good : .bad
            thriftStore.addFind(brand: hit.result.brand, item: hit.result.item, resale: hit.result.resale,
                                verdict: verdict, photo: hit.photo,
                                evidence: hit.evidence, verdictReason: hit.verdictReason)
            if verdict == .good {
                likedStore.add(brand: hit.result.brand, item: hit.result.item, color: "",
                               action: .goodCall, photo: hit.photo)
            }
            let rated = unifiedStore.upsert(UnifiedItem(
                tripId: tripStore.activeTrip?.id,
                storeName: tripStore.activeTrip?.storeName ?? "",
                brand: hit.result.brand, itemType: hit.result.item,
                tagPrice: hit.result.tagPrice, priceEvidence: hit.evidence, resaleText: hit.result.resale,
                verdict: verdict.label, verdictReason: hit.verdictReason ?? "",
                status: verdict == .good ? .flagged : .putBack,
                liked: verdict == .good, rejected: verdict == .bad
            ), photo: hit.photo)
            currentFocusItemId = rated.id
            Chime.shared.playSaved()
            announce(verdict == .good ? "Saved as a good call." : "Saved as a bad call.")
            return
        }
        // "Save that" / "I bought it": the item in view now (or the recent hit/price check)
        let recent = [thriftScanner.lastHit, thriftScanner.lastScan, lastPriceCheckHit]
            .compactMap { $0 }
            .filter { Date().timeIntervalSince($0.date) < saveThatValidity * 2 }
            .max { $0.date < $1.date }
        var photo = recent?.photo ?? (rayBanManager.isRunning ? (rayBanManager.latestScanImage ?? rayBanManager.latestImage) : nil)
        if photo == nil, let data = await takePhoto() { photo = UIImage(data: data) }
        guard let photo else {
            announce("I couldn't get a picture to save.")
            return
        }
        let isBought = command == .boughtIt
        let draft = isBought ? ListingDraft.make(
            brand: recent?.result.brand ?? "",
            item: recent?.result.item ?? "",
            conditionNotes: recent?.result.conditionWarning.isEmpty == false ? recent!.result.conditionWarning : "Pre-owned, good condition",
            evidence: recent?.evidence,
            resale: recent?.result.resale ?? ""
        ) : nil
        thriftStore.addFind(brand: recent?.result.brand ?? "", item: recent?.result.item ?? "",
                            resale: recent?.result.resale ?? "", verdict: isBought ? .bought : .none,
                            photo: photo, evidence: recent?.evidence, verdictReason: recent?.verdictReason,
                            listingDraft: draft)
        likedStore.add(brand: recent?.result.brand ?? "", item: recent?.result.item ?? "", color: "",
                       action: isBought ? .bought : .saved, photo: photo)
        let savedItem = unifiedStore.upsert(UnifiedItem(
            tripId: tripStore.activeTrip?.id,
            storeName: tripStore.activeTrip?.storeName ?? "",
            brand: recent?.result.brand ?? "", itemType: recent?.result.item ?? "",
            tagPrice: recent?.result.tagPrice, priceEvidence: recent?.evidence, resaleText: recent?.result.resale ?? "",
            verdictReason: recent?.verdictReason ?? "",
            status: isBought ? .bought : .shortlisted, liked: true, listingDraft: draft
        ), photo: photo)
        currentFocusItemId = savedItem.id
        Chime.shared.playSaved()
        announce(isBought ? "Saved to your bought items with a listing draft, sir." : "Saved, sir.")
    }

    /// Calendar time warnings while scanning (opt-in, today & tomorrow only, checked every 30 s)
    private func checkCalendarDuringScan(stylist: Bool) {
        guard calendarProvider.isEnabled else { return }
        let now = Date()
        guard now.timeIntervalSince(lastCalendarCheckAt) >= 30 else { return }
        guard !isProcessing, !speechManager.isSpeaking, (state == .standby || state == .idle) else { return }
        lastCalendarCheckAt = now
        let prefix = stylist ? stylistStore.settings.addressPrefix : ""
        guard let warning = calendarProvider.nextTimeWarning(addressPrefix: prefix, now: now) else { return }
        transcript.append(TranscriptMessage(role: .system, text: "📅 \(warning)"))
        announce(warning, note: false)
    }

    /// Direct "price check" command backed by eBay Browse + SoldFetch (with optional Google Vision brand fallback)
    private func runLivePriceCheck(stylist: Bool) async {
        guard !isProcessing else { return }
        isProcessing = true
        goIdle()
        defer { finishProcessing() }

        let market = priceStore.settings.marketplace
        let thrift = thriftStore.settings
        var brand = ""
        var item = ""
        var color = ""
        var warning = ""
        var tagPrice: Double?
        var claudeLow: Double?
        var claudeHigh: Double?
        var photo: UIImage?

        if stylist, let seen = stylistScanner.currentItem(),
           !seen.item.brand.isEmpty, Date().timeIntervalSince(seen.lastSeen) < 15 {
            brand = seen.item.brand
            item = seen.item.item
            color = seen.item.color
            warning = seen.item.warning
            tagPrice = seen.item.tagPrice
            let range = PriceVerdict.parseRange(seen.item.resale)
            claudeLow = range?.low
            claudeHigh = range?.high
            photo = seen.photo
        } else if !stylist, let recent = thriftScanner.lastScan,
                  !recent.result.brand.isEmpty, Date().timeIntervalSince(recent.date) < 15 {
            brand = recent.result.brand
            item = recent.result.item
            warning = recent.result.conditionWarning
            tagPrice = recent.result.tagPrice
            let range = PriceVerdict.parseRange(recent.result.resale)
            claudeLow = range?.low
            claudeHigh = range?.high
            photo = recent.photo
        } else {
            guard let data = await photoForQuestion(), let snapped = UIImage(data: data) else {
                announce("I couldn't get a photo for a price check.")
                return
            }
            photo = snapped
            let prompt = thrift.scanPrompt(marketplace: market)
            if let (firstRes, firstUsage) = try? await quickScanClient.scan(image: snapped, systemPrompt: prompt, apiKey: config.anthropicAPIKey, useGazeCrop: false) {
                var res = firstRes
                sessionUsage.add(firstUsage)
                usageTracker.recordClaude(firstUsage, model: ThriftScanClient.model, isScan: false)
                if thriftScanner.isScanning { thriftScanner.addUsage(firstUsage) }
                if stylistScanner.isScanning { stylistScanner.addUsage(firstUsage) }
                if let r = res, (r.brand.isEmpty || r.confidence < 0.65),
                   let hints = await priceStore.identifyWithVision(image: snapped, alreadyCropped: true), !hints.isEmpty,
                   let (refined, extra) = try? await quickScanClient.scan(image: snapped, systemPrompt: prompt,
                                                                          apiKey: config.anthropicAPIKey,
                                                                          visualHints: hints.promptHint, useGazeCrop: false) {
                    sessionUsage.add(extra)
                    usageTracker.recordClaude(extra, model: ThriftScanClient.model, isScan: false)
                    if let refined { res = refined }
                }
                if let r = res {
                    brand = r.brand
                    item = r.item
                    warning = r.conditionWarning
                    tagPrice = r.tagPrice
                    let range = PriceVerdict.parseRange(r.resale)
                    claudeLow = range?.low
                    claudeHigh = range?.high
                }
            }
        }

        guard !brand.isEmpty || !item.isEmpty else {
            announce("I couldn't clearly identify the item to price-check.")
            return
        }

        // `photo` is already an eye-level crop (scan hit photo or fresh capture) – do not crop it again
        let bundle = await priceStore.lookupPrice(brand: brand, item: item, size: "", image: photo, alreadyCroppedImage: true)
        let liked: LikedMatch?
        if let photo {
            let snapshot = likedStore.snapshotForMatching()
            liked = snapshot.isEmpty ? nil : await Task.detached(priority: .utility) {
                LikedItemsStore.match(image: photo, against: snapshot)
            }.value
        } else {
            liked = nil
        }

        let verdict = PriceVerdict.evaluate(PriceVerdict.Input(
            brand: brand,
            item: item,
            color: color,
            conditionWarning: warning,
            soldEvidence: bundle.sold,
            askingEvidence: bundle.asking,
            claudeLow: claudeLow,
            claudeHigh: claudeHigh,
            thriftTagPrice: tagPrice,
            minResale: thrift.minResale,
            budgetPerItem: styleStore.profile.budgetPerItem,
            likedHint: liked?.spokenHint,
            currency: market.currencyCode
        ))

        let prefix = stylist ? stylistStore.settings.addressPrefix : ""
        let spoken = verdict.spokenLine(prefix: prefix, brand: brand, item: item, color: color, likedHint: liked?.spokenHint)
        if let photo {
            let scanResult = ThriftScanResult(hit: verdict.call != .skip, confidence: 0.9, brand: brand, item: item,
                                              resale: verdict.evidence.displayRange, tagPrice: tagPrice,
                                              conditionWarning: warning, say: spoken)
            lastPriceCheckHit = ThriftScanner.Hit(result: scanResult, photo: photo, date: Date(),
                                                  evidence: verdict.evidence, verdictReason: verdict.reason)
        }
        transcript.append(TranscriptMessage(role: .assistant,
            text: "\(spoken)\n(\(verdict.evidence.detailLine) · \(verdict.call.rawValue): \(verdict.reason))"))
        speak(spoken, audioPath: nil)
    }

    // MARK: - Stylist

    var isStylistMode: Bool { modeManager.activeMode.id == VisionMode.stylist.id }

    private func setupStylist() {
        let scanner = stylistScanner
        scanner.currentImage = { [weak self] in self?.activeScanImage() }
        scanner.cameraRunning = { [weak self] in
            guard let self else { return false }
            if self.activeFrameSource == .rayBan {
                self.rayBanManager.keepScanCameraAlive()
                return self.rayBanManager.isRunning
            }
            return self.cameraManager.isRunning
        }
        scanner.maySpeakNow = { [weak self] in
            guard let self else { return false }
            return self.interviewStep == nil && self.authStep == nil && self.conditionStepIndex == nil
                && !self.isProcessing && !self.speechManager.isSpeaking
                && !self.speechManager.isHumanConversationActive
                && !self.tripStore.fittingRoomActive
                && (self.state == .standby || self.state == .idle)
        }
        scanner.settings = { [weak self] in self?.stylistStore.settings ?? StylistSettings() }
        scanner.onProblem = { [weak self] problem in
            guard let self, !self.isProcessing, !self.speechManager.isSpeaking else { return }
            self.announce(problem.spoken)
        }
        scanner.thrift = { [weak self] in self?.thriftStore.settings ?? ThriftSettings() }
        scanner.profile = { [weak self] in self?.styleStore.profile ?? StyleProfile() }
        scanner.marketplace = { [weak self] in self?.priceStore.settings.marketplace ?? .ebayCA }
        scanner.calendarHint = { [weak self] in self?.calendarProvider.scanHint() }
        scanner.closetItems = { [weak self] in self?.closetStore.items ?? [] }
        scanner.isClosetGap = { [weak self] item, cat in self?.tripStore.matchesClosetGap(item: item, category: cat) ?? false }
        scanner.isOnline = { [weak self] in self?.offlineQueue.isOnline ?? true }
        scanner.onOfflineFrame = { [weak self] image, summary in
            guard let self else { return }
            if let noticeLine = self.offlineQueue.enqueue(image: image, ocrSummary: summary) {
                self.transcript.append(TranscriptMessage(role: .system, text: "📡 \(noticeLine)"))
                self.announce(noticeLine, note: false)
            }
        }
        scanner.isRiskyBrand = { [weak self] brand in self?.authenticityStore.isRiskyBrand(brand) ?? false }
        scanner.hasRealPriceSources = { [weak self] in self?.priceStore.settings.hasAnyPriceSource ?? false }
        scanner.apiKey = { [weak self] in self?.config.anthropicAPIKey ?? "" }
        scanner.lookupPrice = { [weak self] brand, item, size, photo in
            guard let self else { return PriceLookupBundle() }
            // Scanner hit photos are already eye-level crops – do not crop them again
            return await self.priceStore.lookupPrice(brand: brand, item: item, size: size, image: photo, alreadyCroppedImage: true)
        }
        scanner.identifyWithVision = { [weak self] photo in
            guard let self else { return nil }
            return await self.priceStore.identifyWithVision(image: photo)
        }
        scanner.matchLiked = { [weak self] photo in
            guard let snapshot = self?.likedStore.snapshotForMatching(), !snapshot.isEmpty else { return nil }
            return await Task.detached(priority: .utility) {
                LikedItemsStore.match(image: photo, against: snapshot)
            }.value
        }
        scanner.onFrameSent = { [weak self] in
            if self?.thriftStore.settings.tickSound == true { Chime.shared.playTick() }
        }
        scanner.onCalendarCheck = { [weak self] in self?.checkCalendarDuringScan(stylist: true) }
        scanner.onClaudeUsage = { [weak self] usage in
            self?.usageTracker.recordClaude(usage, model: ClaudeOneShot.model, isScan: true)
        }
        scanner.onDeviceSkip = { [weak self] in self?.usageTracker.recordOnDeviceSkip() }
        scanner.onScanPrepared = { [weak self] eyeLevel, usedFallback in
            guard let self else { return }
            // Privacy: fail safely – skip the last-scan preview when the frame
            // cannot be privacy-checked (the chat record below fails safely on its own)
            if let safeFull = PrivacyImageProcessor.sanitizeForStorageOrNil(eyeLevel.originalOriented),
               let safeCrop = PrivacyImageProcessor.sanitizeForStorageOrNil(eyeLevel.cropped) {
                self.calibrationStore.recordLastScan(
                    full: safeFull,
                    crop: safeCrop,
                    gazeBox: eyeLevel.normalizedBox,
                    clampedHard: eyeLevel.wasClampedHard
                )
            }
            self.chatCaptureStore.record(
                fullImage: eyeLevel.originalOriented,
                cropImage: eyeLevel.cropped,
                gazeBox: eyeLevel.normalizedBox,
                rollAppliedDegrees: eyeLevel.rollAppliedDegrees,
                modeLabel: "Stylist",
                sourceLabel: self.liveScanSourceLabel,
                wasClampedHard: eyeLevel.wasClampedHard,
                usedFullFrameFallback: usedFallback,
                addToRecentStrip: true,
                calibrationVerified: self.calibrationStore.calibration.isVerified
            )
        }
        scanner.onViewUpdated = { [weak self] items in self?.viewResolver.update(from: items) }
        scanner.onRemark = { [weak self] remark in self?.speakStylistRemark(remark) }
        scanner.onNote = { [weak self] note in
            self?.transcript.append(TranscriptMessage(role: .system, text: "🛍 \(note)"))
        }
        scanner.onStop = { [weak self] reason in self?.stylistScanStopped(reason) }

        rayBanManager.$hingesOpen
            .removeDuplicates()
            .sink { [weak self] open in
                // A phone-only scan does not depend on the glasses – leave it running
                if open == false, self?.liveScanSource == .rayBan { self?.stylistScanner.stop(.glassesFolded) }
            }
            .store(in: &cancellables)
        rayBanManager.$donned
            .removeDuplicates()
            .sink { [weak self] worn in
                if worn == false, self?.liveScanSource == .rayBan { self?.stylistScanner.stop(.glassesOff) }
            }
            .store(in: &cancellables)
        // @Published delivers the new value before it is stored – pass it on instead of reading it back
        modeManager.$activeMode
            .map(\.id)
            .removeDuplicates()
            .sink { [weak self] id in
                guard let self else { return }
                if id != VisionMode.stylist.id { self.stylistScanner.stop(.modeChanged) }
                self.applyPersonaVoice(modeId: id, settings: self.stylistStore.settings)
            }
            .store(in: &cancellables)
        stylistStore.$settings
            .sink { [weak self] settings in
                guard let self else { return }
                self.applyPersonaVoice(modeId: self.modeManager.activeMode.id, settings: settings)
                self.stylistScanner.refreshPrompt()
            }
            .store(in: &cancellables)
        styleStore.$profile
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] profile in
                self?.syncThriftSizes(from: profile)
                // Queue profile update so mid-session prompt cache stays warm for at least 10 minutes
                self?.stylistScanner.markProfileDirty()
            }
            .store(in: &cancellables)
        priceStore.$settings
            .dropFirst()
            .sink { [weak self] _ in self?.stylistScanner.refreshPrompt() }
            .store(in: &cancellables)
        calendarProvider.$isEnabled
            .dropFirst()
            .sink { [weak self] _ in self?.stylistScanner.refreshPrompt() }
            .store(in: &cancellables)
        migrateThriftSizes()
    }

    /// The Stylist speaks with its own Kokoro voice (default: Butler)
    private func applyPersonaVoice(modeId: String, settings: StylistSettings) {
        let voice = settings.voice
        speechManager.personaVoice = modeId == VisionMode.stylist.id && !voice.isEmpty ? voice : nil
    }

    /// Sizes live in the style profile; Thrift mode uses the same ones
    private func syncThriftSizes(from profile: StyleProfile) {
        var thrift = thriftStore.settings
        thrift.sizeTops = profile.sizeTops
        thrift.sizePants = profile.pantsSize
        thrift.sizeShoes = profile.sizeShoes
        if thrift != thriftStore.settings { thriftStore.settings = thrift }
    }

    /// Once: sizes entered under Thrift before the profile existed move into the profile
    private func migrateThriftSizes() {
        let thrift = thriftStore.settings
        let profile = styleStore.profile
        guard profile.sizeTops.isEmpty, profile.pantsWaist.isEmpty, profile.sizeShoes.isEmpty,
              thrift.sizesText != nil else { return }
        styleStore.update("Sizes from Thrift settings") {
            $0.sizeTops = thrift.sizeTops
            $0.pantsWaist = thrift.sizePants
            $0.sizeShoes = thrift.sizeShoes
        }
    }

    /// Start button in Stylist mode, "start stylist", or "start scanning" in Stylist mode
    func startStylistScan() {
        let polite = stylistStore.settings
        guard !stylistScanner.isScanning else {
            announce(polite.polite("I'm already watching"))
            return
        }
        guard config.hasDirectKey else {
            announce("The stylist needs your Claude API key. Add it in Settings.")
            return
        }
        // Glasses path still needs the glasses registered; the iPhone camera
        // scans on its own when no glasses are connected (phone-only mode).
        if activeFrameSource == .rayBan {
            guard rayBanManager.isRegistered else {
                announce("The stylist needs the Ray-Ban glasses connected.")
                return
            }
        }
        liveScanSource = activeFrameSource
        if !isStylistMode { modeManager.setActiveMode(VisionMode.stylist) }
        notice = activeFrameSource == .rayBan ? "Starting the glasses camera …" : "Starting the iPhone camera …"
        goIdle()
        Task { [weak self] in
            guard let self else { return }
            if self.activeFrameSource == .iPhone {
                // Phone-only scan: iPhone camera + frame pump to the pause detector.
                let started = await self.startPhoneCameraForScan()
                self.notice = nil
                guard started else {
                    self.liveScanSource = nil
                    self.announce("The iPhone camera did not start, so the stylist is off.")
                    return
                }
                guard self.isStylistMode else {
                    self.liveScanSource = nil
                    return
                }
                self.stylistStore.startTrip()
                self.priceStore.resetSessionCounts()
                self.calendarProvider.resetSessionWarnings()
                self.usageTracker.scanStarted()
                self.startPhoneScanPump(detector: self.stylistScanner.detector)
                self.stylistScanner.start()
                self.transcript.append(TranscriptMessage(role: .system,
                    text: "🛍 Stylist scan on – iPhone camera (\(self.stylistScanner.effectiveSpeed.shortLabel))"))
                self.announce(self.stylistStore.settings.polite("At your service"), note: false)
                return
            }
            let lowPower = self.stylistStore.settings.scanSpeed == .onPause
            let started = await self.rayBanManager.beginScanning(detector: self.stylistScanner.detector, lowFrameRate: lowPower)
            self.notice = nil
            guard started else {
                self.liveScanSource = nil
                self.announce(self.glassesFailureText)
                return
            }
            guard self.isStylistMode, self.rayBanManager.scanning else {
                self.rayBanManager.endScanning()
                self.liveScanSource = nil
                return
            }
            self.stylistStore.startTrip()
            self.priceStore.resetSessionCounts()
            self.calendarProvider.resetSessionWarnings()
            self.usageTracker.scanStarted()
            self.stylistScanner.start()
            self.transcript.append(TranscriptMessage(role: .system,
                text: "🛍 Stylist scan on – \(self.stylistScanner.effectiveSpeed.shortLabel) (\(lowPower ? "2" : "7") fps)"))
            self.announce(self.stylistStore.settings.polite("At your service"), note: false)
        }
    }

    func stopStylistScan() {
        stopPhoneScanPump()
        if stylistScanner.isScanning {
            // onStop → stylistScanStopped clears liveScanSource + ends the glasses session
            stylistScanner.stop(.user)
        } else {
            if liveScanSource == .rayBan { rayBanManager.endScanning() } // still starting up
            liveScanSource = nil
        }
    }

    private func stylistScanStopped(_ reason: StylistScanner.StopReason) {
        stopPhoneScanPump()
        usageTracker.scanStopped()
        // Only end the glasses session when the scan actually ran on the glasses
        if liveScanSource == .rayBan { rayBanManager.endScanning() }
        liveScanSource = nil
        transcript.append(TranscriptMessage(role: .system, text: "🛍 \(reason.note)"))
        guard !isProcessing else { return }
        announce(reason.spoken, note: false)
        applyPendingFrameSource()
    }

    /// Unprompted remark from the scan: logs into UnifiedItemStore, respects priority queue & human chats.
    private func speakStylistRemark(_ remark: StylistScanner.Remark) {
        if let seen = stylistScanner.lastAnnounced {
            let record = unifiedStore.upsert(UnifiedItem(
                tripId: tripStore.activeTrip?.id,
                storeName: tripStore.activeTrip?.storeName ?? "",
                brand: seen.item.brand,
                itemType: seen.item.item,
                colors: seen.item.color.isEmpty ? [] : [seen.item.color],
                material: seen.item.quality,
                size: seen.item.size.isEmpty ? (seen.tagInsights?.detectedSize ?? "") : seen.item.size,
                category: seen.item.closetCategory.rawValue,
                formality: seen.item.formality,
                conditionNotes: seen.item.warning,
                conditionGrade: seen.item.quickGrade == "unknown" ? "" : seen.item.quickGrade,
                tagPrice: seen.item.tagPrice,
                priceEvidence: seen.evidence,
                resaleText: seen.item.resale,
                verdict: seen.verdictCall?.rawValue ?? "",
                verdictReason: seen.verdictReason ?? "",
                location: seen.item.location,
                seenYaw: seen.seenYaw,
                status: .flagged
            ), photo: seen.photo)
            currentFocusItemId = record.id
            pendingConditionOfferItemId = remark.offersConditionCheck ? record.id : nil
            if let eye = seen.eyeLevelCapture {
                let cap = chatCaptureStore.record(
                    fullImage: eye.originalOriented,
                    cropImage: eye.cropped,
                    gazeBox: eye.normalizedBox,
                    rollAppliedDegrees: eye.rollAppliedDegrees,
                    modeLabel: "Stylist",
                    sourceLabel: liveScanSourceLabel,
                    wasClampedHard: eye.wasClampedHard,
                    usedFullFrameFallback: seen.usedFullFrameFallback,
                    calibrationVerified: calibrationStore.calibration.isVerified
                )
                pendingStylistRemarkCaptureId = cap?.id
            }
        }

        let priority: RemarkPriorityQueue.Priority
        if remark.transcript.contains("Passed:") { priority = .walkedPast }
        else if remark.transcript.contains("Vibe pick:") { priority = .vibe }
        else { priority = .grabIt }
        remarkQueue.enqueue(priority: priority, spoken: remark.text, transcript: remark.transcript)

        guard stylistScanner.isScanning, !isProcessing, !speechManager.isSpeaking,
              !speechManager.isHumanConversationActive,
              state == .standby || state == .idle else { return }
        drainRemarkQueue()
    }

    private var pendingStylistRemarkCaptureId: UUID?

    private func drainRemarkQueue() {
        guard let next = remarkQueue.popReady(addressPrefix: stylistStore.settings.addressPrefix) else { return }
        let capId = pendingStylistRemarkCaptureId
        pendingStylistRemarkCaptureId = nil
        transcript.append(TranscriptMessage(role: .assistant, text: next.spoken, captureId: capId))
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        speechManager.stopListening()
        state = .speaking
        Chime.shared.playFind()
        Task { [weak self, findChimeLead] in
            try? await Task.sleep(nanoseconds: findChimeLead)
            guard let self, self.state == .speaking, !self.speechManager.isSpeaking else { return }
            self.restAfterSpeech = false
            self.announcedScanHit = true
            self.speak(next.spoken, audioPath: nil)
        }
    }

    /// - Returns: true if handled (otherwise the text goes to Claude as a normal question)
    private func handleStylistCommand(_ command: StylistCommand, text: String) async -> Bool {
        if command == .priceCheck, !(priceStore.settings.hasAnyPriceSource && config.hasDirectKey) {
            return false
        }
        let settings = stylistStore.settings
        transcript.append(TranscriptMessage(role: .user, text: text))
        switch command {
        case .setupProfile:
            startStyleInterview()
        case .readStyle:
            announce(styleStore.profile.spokenReadBack, note: false)
        case .start:
            startStylistScan()
        case .stop:
            if stylistScanner.isScanning { stopStylistScan() } else { announce("The stylist isn't scanning right now, sir.") }
        case .saveIt:
            await saveToShortlist(bought: false)
        case .boughtIt:
            await saveToShortlist(bought: true)
        case .priceCheck:
            await runLivePriceCheck(stylist: true)
        case .addToCloset:
            await addCurrentViewToCloset()
        case .goesWith:
            await handleGoesWith()
        case .isItReal:
            await startAuthenticityCheck()
        case .whoMadeThis:
            await handleWhoMadeThis()
        case .whereWasIt:
            announce(whereWasIt(), note: false)
        case .readShortlist:
            announce(shortlistSummary(), note: false)
        case .clearShortlist:
            stylistStore.clearTrip()
            announce(settings.polite("Shortlist cleared"))
        case .quieter:
            stylistStore.settings.talkativeness = settings.talkativeness.quieter
            announce(settings.polite("Of course") + " I'll speak up less.")
        case .talkMore:
            stylistStore.settings.talkativeness = settings.talkativeness.louder
            announce(settings.polite("With pleasure") + " I'll mention more.")
        case .continuousMode:
            stylistStore.settings.scanSpeed = .continuous
            if stylistScanner.isScanning { stylistScanner.setEffectiveSpeed(.continuous) }
            announce(settings.polite("Switched to continuous scanning") + " I'll drop back to on pause after ten quiet minutes.")
        case .onPauseMode:
            stylistStore.settings.scanSpeed = .onPause
            if stylistScanner.isScanning { stylistScanner.setEffectiveSpeed(.onPause) }
            announce(settings.polite("Switched to on pause scanning"))
        case .guideMe:
            await startGuideMe(query: nil)
        case .gotIt:
            if guideController.isGuiding {
                guideController.stop(silent: true)
                announce(settings.polite("Splendid"))
            } else {
                announce(settings.polite("Right away"))
            }
        case .rescan:
            await runHighResRescan()
        }
        return true
    }

    private func saveToShortlist(bought: Bool) async {
        let seen = stylistScanner.currentItem()
        let recentPrice = lastPriceCheckHit.flatMap { Date().timeIntervalSince($0.date) < saveThatValidity * 2 ? $0 : nil }
        var photo = seen?.photo ?? recentPrice?.photo
        if photo == nil, rayBanManager.isRunning { photo = rayBanManager.latestScanImage ?? rayBanManager.latestImage }
        if photo == nil, let data = await takePhoto() { photo = UIImage(data: data) }
        let item = seen?.item
        let brand = item?.brand ?? recentPrice?.result.brand ?? ""
        let itemName = item?.item ?? recentPrice?.result.item ?? ""
        let color = item?.color ?? ""
        let location = item?.location ?? ""
        let resale = item?.resale ?? recentPrice?.result.resale ?? ""
        let evidence = seen?.evidence ?? recentPrice?.evidence
        let reason = seen?.verdictReason ?? recentPrice?.verdictReason

        let entry = stylistStore.add(brand: brand, item: itemName, color: color,
                                     location: location, resale: resale, photo: photo,
                                     evidence: evidence, verdictReason: reason)
        if bought {
            let draft = ListingDraft.make(
                brand: brand,
                item: itemName,
                color: color,
                conditionNotes: item?.warning.isEmpty == false ? item!.warning : "Pre-owned, good condition",
                evidence: evidence,
                resale: resale
            )
            thriftStore.addFind(brand: brand, item: itemName, resale: resale, verdict: .bought,
                                photo: photo, evidence: evidence, verdictReason: reason, listingDraft: draft)
        }
        likedStore.add(brand: brand, item: itemName, color: color,
                       action: bought ? .bought : .saved, photo: photo)
        let focusItem = unifiedStore.upsert(UnifiedItem(
            tripId: tripStore.activeTrip?.id,
            storeName: tripStore.activeTrip?.storeName ?? "",
            brand: brand, itemType: itemName, colors: color.isEmpty ? [] : [color],
            tagPrice: item?.tagPrice, priceEvidence: evidence, resaleText: resale,
            verdictReason: reason ?? "", location: location,
            status: bought ? .bought : .shortlisted, liked: true
        ), photo: photo)
        currentFocusItemId = focusItem.id
        Chime.shared.playSaved()
        transcript.append(TranscriptMessage(role: .system,
            text: bought ? "🛍 Bought: \(entry.title)" : "🛍 Shortlist: \(entry.title)"))
        let label = bought ? "Noted, added to your bought items" : (item == nil ? "Saved" : "Put aside")
        announce(stylistStore.settings.polite(label), note: false)
    }

    private func whereWasIt() -> String {
        let settings = stylistStore.settings
        let entry = stylistStore.tripEntries.first
        let title: String
        let location: String
        let date: Date
        if let entry {
            title = entry.title
            location = entry.location
            date = entry.date
        } else if let seen = stylistScanner.lastAnnounced, let at = stylistScanner.lastAnnouncedAt {
            title = StylistScanner.describe(seen.item)
            location = seen.item.location
            date = at
        } else {
            return settings.polite("Nothing saved on this trip yet")
        }
        let minutes = Int(Date().timeIntervalSince(date) / 60)
        let when = minutes < 1 ? "a moment ago" : (minutes == 1 ? "about a minute ago" : "about \(minutes) minutes ago")
        let place = location.isEmpty ? "– I didn't catch where –" : (location.lowercased().hasPrefix("on ") ? location : "on the \(location)")
        return "\(settings.addressPrefix)the \(title) was \(place), \(when)."
            .replacingOccurrences(of: "^t", with: "T", options: .regularExpression)
    }

    private func shortlistSummary() -> String {
        let settings = stylistStore.settings
        let entries = stylistStore.tripEntries
        guard !entries.isEmpty else { return settings.polite("Your shortlist is empty so far") }
        let names = entries.prefix(5).map(\.title)
        let list = names.count == 1 ? names[0] : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        let more = entries.count > names.count ? ", and \(entries.count - names.count) more" : ""
        let count = entries.count == 1 ? "One item" : "\(entries.count) items"
        return "\(settings.addressPrefix)\(settings.addressPrefix.isEmpty ? count : count.lowercased()): \(list)\(more)."
    }

    // MARK: Learning from comments

    /// - Returns: false if the comment held nothing for the profile (it then goes to Claude as a question)
    private func handleStyleFeedback(_ text: String) async -> Bool {
        let item = stylistScanner.currentItem()?.item
        let context = item.map { StyleFeedbackClient.Context(brand: $0.brand, item: $0.item, color: $0.color) }
        do {
            let (updates, usage) = try await feedbackClient.extract(said: text, context: context, question: nil,
                                                                    apiKey: config.anthropicAPIKey)
            addStylistUsage(usage)
            let changes = applyProfileUpdates(updates, said: text, context: context, setupAnswer: false)
            guard !changes.isEmpty else { return false }
            transcript.append(TranscriptMessage(role: .user, text: text))
            transcript.append(TranscriptMessage(role: .system, text: "🧠 Style profile: \(changes.joined(separator: "; "))"))
            announce(stylistStore.settings.polite("Noted"), note: false)
            return true
        } catch {
            print("[Stylist] Feedback extraction failed: \(error)")
            return false
        }
    }

    @discardableResult
    private func applyProfileUpdates(_ updates: [ProfileUpdate], said: String, context: StyleFeedbackClient.Context?,
                                     setupAnswer: Bool) -> [String] {
        var changes: [String] = []
        let lowerSaid = said.lowercased()
        let isPantsContext = (context?.item.lowercased().contains("pant") == true
            || context?.item.lowercased().contains("trouser") == true
            || context?.item.lowercased().contains("jean") == true
            || lowerSaid.contains("pant") || lowerSaid.contains("waist"))
        styleStore.update(setupAnswer ? "Setup answer" : "Learned from \"\(said.prefix(40))\"") { profile in
            for update in updates {
                if let change = update.apply(to: &profile, said: said, context: context, setupAnswer: setupAnswer) {
                    changes.append(change)
                    if update.op == .pantsWaist { profile.pantsSizeConfirmedCount += 1 }
                }
            }
            // Upgrade 8 Part E: pants fit comments ("fits perfect", "too tight", "too loose") confirm/nudge pants size
            if isPantsContext {
                if lowerSaid.contains("fits perfect") || lowerSaid.contains("fits great") || lowerSaid.contains("perfect fit") {
                    profile.pantsSizeConfirmedCount += 1
                    changes.append("confirmed pants size \(profile.pantsWaist)")
                } else if lowerSaid.contains("too tight") || lowerSaid.contains("too snug") {
                    if let current = Int(profile.pantsWaist.filter(\.isNumber)), current < 42 {
                        profile.pantsWaist = "\(current + 1)"
                        changes.append("nudged pants waist to \(profile.pantsWaist)")
                    }
                } else if lowerSaid.contains("too loose") || lowerSaid.contains("too big") {
                    if let current = Int(profile.pantsWaist.filter(\.isNumber)), current > 28 {
                        profile.pantsWaist = "\(current - 1)"
                        changes.append("nudged pants waist to \(profile.pantsWaist)")
                    }
                }
            }
        }
        return changes
    }

    // MARK: Upgrade 8 — Guide Me, Pointing & High-Res Rescan

    private func setupGuideController() {
        guideController.currentImage = { [weak self] in self?.rayBanManager.latestScanImage ?? self?.rayBanManager.latestImage }
        guideController.currentYaw = { [weak self] in
            self?.stylistScanner.detector.currentYaw() ?? self?.thriftScanner.detector.currentYaw()
        }
        guideController.onSpeak = { [weak self] hint in
            guard let self, !self.speechManager.isSpeaking else { return }
            self.transcript.append(TranscriptMessage(role: .system, text: "🧭 \(hint)"))
            self.announce(hint, note: false)
        }
        guideController.onFound = { [weak self] line in
            guard let self else { return }
            Chime.shared.playFind()
            self.transcript.append(TranscriptMessage(role: .system, text: "🧭 \(line)"))
            self.announce(line, note: false)
        }
        guideController.onStopped = { [weak self] line in
            guard let self else { return }
            self.transcript.append(TranscriptMessage(role: .system, text: "🧭 \(line)"))
            self.announce(line, note: false)
        }
    }

    private func startGuideMe(query: String?) async {
        guard let target = stylistScanner.guideTarget(matching: query) else {
            announce("I haven't spotted a flagged item to guide you back to yet, sir.")
            return
        }
        if activeFrameSource == .rayBan, rayBanManager.isRegistered, !rayBanManager.isRunning {
            _ = await rayBanManager.beginScanning(detector: stylistScanner.detector, lowFrameRate: true)
        }
        let opening = guideController.start(target: target)
        transcript.append(TranscriptMessage(role: .system, text: "🧭 Guiding to \(target.title): \(opening)"))
        announce(opening, note: false)
    }

    private func handlePointingQuery(_ text: String) async -> Bool {
        let resolution = viewResolver.resolve(text)
        switch resolution {
        case .matched(let handle, let confirmation):
            transcript.append(TranscriptMessage(role: .user, text: text))
            if let entry = stylistScanner.seenItem(forKey: handle.key) {
                let spoken = "\(confirmation) " + StylistScanner.standoutRemark(
                    for: entry, present: true, settings: stylistStore.settings,
                    profile: styleStore.profile,
                    verdict: entry.evidence.map { ev in
                        PriceVerdict.Result(call: entry.verdictCall ?? .maybe, reason: entry.verdictReason ?? "", evidence: ev)
                    }
                )
                transcript.append(TranscriptMessage(role: .assistant, text: spoken))
                announce(spoken, note: false)
                return true
            }
            return false
        case .notFound(let reply):
            transcript.append(TranscriptMessage(role: .user, text: text))
            transcript.append(TranscriptMessage(role: .assistant, text: reply))
            announce(reply, note: false)
            return true
        case .needsFreshCenterFrame:
            // Fall through to sendDirect with a fresh center-focused photo
            return false
        }
    }

    /// Part D: "Rescan" / "look again" — captures 2 fresh frames at 1024 px and gives a fuller read of every item in view
    private func runHighResRescan() async {
        guard config.hasDirectKey else {
            announce("Rescanning needs your Claude API key in Settings, sir.")
            return
        }
        guard !isProcessing else { return }
        let cap1 = await capturePreparedPhoto(mode: .rack, modeLabel: "Rescan", preferHighRes: true)
        try? await Task.sleep(nanoseconds: 350_000_000)
        let cap2 = await capturePreparedPhoto(mode: .rack, modeLabel: "Rescan", preferHighRes: true)
        let chosen: PreparedCapture?
        if let c1 = cap1, let c2 = cap2,
           let s1 = GrayThumbnail(c1.image, side: GrayThumbnail.sharpnessSide)?.sharpness,
           let s2 = GrayThumbnail(c2.image, side: GrayThumbnail.sharpnessSide)?.sharpness {
            chosen = s2 > s1 ? c2 : c1
        } else {
            chosen = cap1 ?? cap2
        }
        guard let chosen else {
            announce("I couldn't get a clear fresh frame, sir.")
            return
        }
        transcript.append(TranscriptMessage(role: .user, text: "Rescan", captureId: chosen.captureId))
        isProcessing = true
        goIdle()
        await sendDirect(
            text: "Rescan this view closely. Give a concise fuller read of the main items in view: fabric, condition, visible size (compared to my sizes), and honest labeled price.",
            image: chosen.data
        )
    }

    // MARK: Upgrade 9 — Unified Data Migration, Trips, Basket, Fitting Room, Home Butler & Offline Drain

    private func setupButlerSystems() {
        unifiedStore.migrateLegacyIfNeeded(thrift: thriftStore, stylist: stylistStore, liked: likedStore, closet: closetStore)
        unifiedStore.runWeeklyAutoBackupIfDue(trips: tripStore.trips, stores: tripStore.stores, profile: styleStore.profile)
        offlineQueue.onBackOnline = { [weak self] pending in
            guard let self, !pending.isEmpty else { return }
            self.transcript.append(TranscriptMessage(role: .system, text: "📡 Back online — processing \(pending.count) queued item(s)"))
            Task { await self.processOfflineQueue(pending) }
        }
    }

    private func processOfflineQueue(_ pending: [OfflineScanQueue.PendingItem]) async {
        guard config.hasDirectKey else { return }
        let prompt = thriftStore.settings.scanPrompt(marketplace: priceStore.settings.marketplace)
        var foundCount = 0
        for item in pending.prefix(4) {
            if let (res, usage) = try? await quickScanClient.scan(image: item.image, systemPrompt: prompt,
                                                                  apiKey: config.anthropicAPIKey,
                                                                  visualHints: item.ocrSummary.isEmpty ? nil : item.ocrSummary) {
                usageTracker.recordClaude(usage, model: ThriftScanClient.model, isScan: true)
                if let res, res.hit {
                    foundCount += 1
                    _ = unifiedStore.upsert(UnifiedItem(
                        tripId: tripStore.activeTrip?.id, storeName: tripStore.activeTrip?.storeName ?? "",
                        brand: res.brand, itemType: res.item, conditionNotes: res.conditionWarning,
                        tagPrice: res.tagPrice, resaleText: res.resale, status: .flagged
                    ), photo: item.image)
                }
            }
        }
        if foundCount > 0 {
            announce("Back online, sir. I checked your queued pieces and flagged \(foundCount) worth a look.")
        }
    }

    private func handleButlerCommand(_ cmd: ButlerCommand, text: String) async -> Bool {
        let settings = stylistStore.settings
        switch cmd {
        case .startTrip(let store):
            transcript.append(TranscriptMessage(role: .user, text: text))
            let (_, note) = tripStore.startTrip(storeName: store)
            if let note, !note.isEmpty {
                announce("Right away, sir. Trip started at \(store). Your note here: \(note).")
            } else {
                announce("Right away, sir. Trip started at \(store).")
            }
            return true

        case .endTrip:
            transcript.append(TranscriptMessage(role: .user, text: text))
            guard let ended = tripStore.endActiveTrip() else {
                announce("There's no active trip right now, sir.")
                return true
            }
            let tripItems = unifiedStore.items(inTrip: ended.id)
            let bought = tripItems.filter { $0.status == .bought || $0.status == .inBasket }
            let putBack = tripItems.filter { $0.status == .putBack }
            let spent = bought.compactMap(\.tagPrice).reduce(0, +)
            let worth = bought.map(\.estimatedValue).reduce(0, +)
            var summary = "Trip at \(ended.storeName) complete, sir. You logged \(tripItems.count) items, kept \(bought.count), and put \(putBack.count) back."
            if spent > 0 || worth > 0 {
                summary += " Tagged total CA$\(Int(spent.rounded())) against an estimated value of CA$\(Int(worth.rounded()))."
            }
            if !bought.isEmpty {
                pendingClosetMoveTripId = ended.id
                summary += " Shall I add these \(bought.count) to your closet, sir?"
                restAfterSpeech = false
                transcript.append(TranscriptMessage(role: .assistant, text: summary))
                speak(summary, audioPath: nil)
            } else {
                announce(summary)
            }
            return true

        case .addToBasket:
            transcript.append(TranscriptMessage(role: .user, text: text))
            if tripStore.activeTrip == nil { _ = tripStore.startTrip(storeName: "Current trip") }
            guard let item = resolveCurrentUnifiedItem() else {
                announce("I don't have a recent item to add to your basket yet, sir.")
                return true
            }
            unifiedStore.setStatus(id: item.id, status: .inBasket)
            Chime.shared.playSaved()
            let basket = unifiedStore.basket(inTrip: tripStore.activeTrip?.id)
            let tagSum = basket.compactMap(\.tagPrice).reduce(0, +)
            var reply = "Added the \(item.title) to your basket, sir."
            if let trip = tripStore.activeTrip, trip.budget > 0, tagSum > 0 {
                reply += " That brings you to \(Int(tagSum.rounded())) of your \(Int(trip.budget.rounded()))."
                if tagSum > trip.budget && !trip.warnedOverBudget {
                    tripStore.markBudgetWarned()
                    reply += " Just a note, you're over budget now."
                }
            }
            announce(reply)
            return true

        case .putBack(let reason):
            transcript.append(TranscriptMessage(role: .user, text: text))
            guard let item = resolveCurrentUnifiedItem() else {
                announce("Understood, sir.")
                return true
            }
            unifiedStore.setStatus(id: item.id, status: .putBack, comment: reason)
            announce("Understood, sir. Marked the \(item.title) as put back.")
            return true

        case .readBasket:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let basket = unifiedStore.basket(inTrip: tripStore.activeTrip?.id)
            guard !basket.isEmpty else {
                announce("Your basket is empty so far, sir.")
                return true
            }
            let names = basket.prefix(4).map(\.title).joined(separator: ", ")
            let extra = basket.count > 4 ? " and \(basket.count - 4) more" : ""
            announce("You have \(basket.count) in your basket, sir: \(names)\(extra).")
            return true

        case .howMuchSoFar:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let basket = unifiedStore.basket(inTrip: tripStore.activeTrip?.id)
            let total = basket.compactMap(\.tagPrice).reduce(0, +)
            if total <= 0 {
                announce("I haven't read price tags on your basket items yet, sir.")
            } else if let b = tripStore.activeTrip?.budget, b > 0 {
                announce("About $\(Int(total.rounded())) so far out of your $\(Int(b.rounded())) budget, sir.")
            } else {
                announce("About $\(Int(total.rounded())) in readable tags across \(basket.count) items, sir.")
            }
            return true

        case .whatsItWorth:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let basket = unifiedStore.basket(inTrip: tripStore.activeTrip?.id)
            let worth = basket.map(\.estimatedValue).reduce(0, +)
            if worth <= 0 {
                announce("I don't have value estimates for your basket items yet, sir.")
            } else {
                announce("Your basket is worth roughly $\(Int(worth.rounded())), sir.")
            }
            return true

        case .setBudget(let amount):
            transcript.append(TranscriptMessage(role: .user, text: text))
            tripStore.setBudget(amount)
            announce("Right away, sir. Trip budget set to $\(Int(amount.rounded())).")
            return true

        case .storeNote(let note):
            transcript.append(TranscriptMessage(role: .user, text: text))
            let store = tripStore.activeTrip?.storeName ?? "Current store"
            tripStore.upsertStoreNote(storeName: store, note: note)
            announce("Noted for \(store), sir.")
            return true

        case .repeatThat:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let line = lastSpokenText.isEmpty ? "I haven't said anything yet, sir." : lastSpokenText
            announce(line, note: false)
            return true

        case .whatSeenToday:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let todayStart = Calendar.current.startOfDay(for: Date())
            let todayItems = unifiedStore.items.filter { $0.updatedAt >= todayStart && $0.status != .inCloset }
            guard !todayItems.isEmpty else {
                announce("We haven't logged any standout pieces today yet, sir.")
                return true
            }
            let names = todayItems.prefix(4).map(\.title).joined(separator: ", ")
            announce("Today we've logged \(todayItems.count) items, sir, including \(names).")
            return true

        case .recallItem(let query):
            transcript.append(TranscriptMessage(role: .user, text: text))
            let words = query.split(whereSeparator: { !$0.isLetter }).map { $0.lowercased() }.filter { $0.count >= 4 }
            let match = unifiedStore.items.first { item in
                let hay = "\(item.title) \(item.material) \(item.location)".lowercased()
                return words.contains { hay.contains($0) }
            } ?? resolveCurrentUnifiedItem()
            guard let item = match else {
                announce("I don't recall an item matching that yet, sir.")
                return true
            }
            var parts = ["The \(item.title)"]
            if !item.material.isEmpty { parts.append(item.material) }
            if !item.conditionGrade.isEmpty { parts.append("grade \(item.conditionGrade)") }
            if let ev = item.priceEvidence, ev.median > 0 { parts.append(ev.spokenPrice) }
            else if !item.resaleText.isEmpty { parts.append(item.resaleText) }
            if !item.verdict.isEmpty { parts.append(item.verdict) }
            announce(parts.joined(separator: ", ") + ", sir.")
            return true

        case .compareLastTwo, .compare:
            transcript.append(TranscriptMessage(role: .user, text: text))
            if tripStore.fittingRoomActive, let tryOns = tripStore.activeTrip?.tryOns, tryOns.count >= 2 {
                let a = tryOns[0], b = tryOns[1]
                await sendDirect(text: "Compare these two try-ons in 1-2 crisp Jarvis sentences for fit, silhouette, and my Deep Autumn palette: First: \(a.label) (\(a.verdict)). Second: \(b.label) (\(b.verdict)).", image: nil)
                return true
            }
            let recent = Array(unifiedStore.items.filter { $0.status != .inCloset }.prefix(2))
            guard recent.count >= 2 else {
                announce("Show me two items first so I can compare them cleanly, sir.")
                return true
            }
            let descA = "\(recent[0].title) (size \(recent[0].size), grade \(recent[0].conditionGrade), value \(recent[0].estimatedValue))"
            let descB = "\(recent[1].title) (size \(recent[1].size), grade \(recent[1].conditionGrade), value \(recent[1].estimatedValue))"
            await sendDirect(text: "Compare these two pieces for me in 1-2 Jarvis sentences (fit, fabric, price, closet overlap): A: \(descA). B: \(descB). User asked: \(text)", image: nil)
            return true

        case .shouldIBuy:
            transcript.append(TranscriptMessage(role: .user, text: text))
            guard let item = resolveCurrentUnifiedItem() else {
                let photo = await photoForQuestion()
                await sendDirect(text: "Should I buy this? Give a clear yes or no and one crisp reason combining value, my size, condition, and my closet.", image: photo)
                return true
            }
            let dup = ClosetCompatibility.evaluate(
                category: ClosetItem.Category(rawValue: item.category) ?? .top,
                name: item.itemType, colors: item.colors, styleTags: [], formality: item.formality, closet: closetStore.items
            )
            let budgetLeft: String = {
                guard let b = tripStore.activeTrip?.budget, b > 0 else { return "" }
                let spent = unifiedStore.basket(inTrip: tripStore.activeTrip?.id).compactMap(\.tagPrice).reduce(0, +)
                return " Remaining budget: $\(Int(max(0, b - spent).rounded()))."
            }()
            if item.conditionGrade == "D" || item.conditionGrade == "F" {
                announce("Pass on it, sir — grade \(item.conditionGrade) condition lowers the value too much.")
                return true
            }
            if let dupName = dup.duplicates.first?.name {
                announce("I'd lean no, sir — you already own a very similar \(dupName), unless the price is a steal.\(budgetLeft)")
                return true
            }
            if item.estimatedValue >= Double(thriftStore.settings.minResale) {
                announce("Yes, sir — solid value around $\(Int(item.estimatedValue.rounded())) and fits what you're building.\(budgetLeft)")
            } else {
                announce("Only if you genuinely love wearing it, sir — value is modest around $\(Int(item.estimatedValue.rounded())).\(budgetLeft)")
            }
            return true

        case .tellMeMore:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let item = resolveCurrentUnifiedItem()
            let photo = await photoForQuestion()
            let context = item.map { "Item context: \($0.title), material \($0.material), size \($0.size), grade \($0.conditionGrade), value \($0.resaleText). " } ?? ""
            await sendDirect(text: "\(context)Give me the full read in 3-4 crisp spoken sentences: fabric, era, construction, condition, price evidence, and how to style it with my closet.", image: photo)
            return true

        case .fittingRoomOn:
            transcript.append(TranscriptMessage(role: .user, text: text))
            if stylistScanner.isScanning { stopStylistScan() }
            if thriftScanner.isScanning { stopThriftScan() }
            tripStore.fittingRoomActive = true
            announce(settings.polite("Fitting room mode on") + " Camera is on request only; ask how does this look whenever you're ready.")
            return true

        case .fittingRoomOff:
            transcript.append(TranscriptMessage(role: .user, text: text))
            tripStore.fittingRoomActive = false
            announce(settings.polite("Fitting room mode off"))
            return true

        case .whatToWearToday(let occasion):
            transcript.append(TranscriptMessage(role: .user, text: text))
            let weather = await WeatherService.fetchToday()
            let weatherLine = weather?.promptSummary ?? "Weather unavailable — assume typical Montreal layers."
            let occasionLine = occasion.map { "Occasion: \($0)." } ?? "Occasion: Montreal university day / everyday."
            let prompt = "\(weatherLine) \(occasionLine) Suggest ONE complete outfit from my owned closet in two concise Jarvis sentences."
            await sendDirect(text: prompt, image: nil)
            return true

        case .whatsMissingCloset:
            transcript.append(TranscriptMessage(role: .user, text: text))
            let prompt = "Looking at my owned closet and style profile, name the 1 or 2 wardrobe gaps that would unlock the most outfits, in two crisp Jarvis sentences."
            await sendDirect(text: prompt, image: nil)
            // Extract keywords from the spoken answer to feed scanner gap boost
            let gapCues = ["pleated trousers", "wide trousers", "chelsea boots", "loafers", "knit polo", "half-zip", "wool overcoat", "boxy jacket", "overshirt", "cardigan"]
            let foundGaps = gapCues.filter { lastSpokenText.lowercased().contains($0) }
            if !foundGaps.isEmpty { tripStore.updateClosetGaps(foundGaps) }
            return true

        case .costToday:
            transcript.append(TranscriptMessage(role: .user, text: text))
            usageTracker.refreshActiveScanTime()
            let cad = usageTracker.today.costCAD
            let calls = usageTracker.today.claudeCalls
            if cad < 0.01 {
                announce("Less than one cent Canadian across \(calls) calls today, sir.")
            } else {
                announce(String(format: "About CA$%.2f across %d calls today, sir.", cad, calls))
            }
            return true

        case .inspectCondition:
            transcript.append(TranscriptMessage(role: .user, text: text))
            await startConditionInspection(targetItemId: nil)
            return true

        case .calibrateCamera:
            transcript.append(TranscriptMessage(role: .user, text: text))
            if stylistScanner.isScanning { stopStylistScan() }
            if thriftScanner.isScanning { stopThriftScan() }
            showCalibrationSheet = true
            return true
        }
    }

    private func resolveCurrentUnifiedItem() -> UnifiedItem? {
        if let id = currentFocusItemId, let found = unifiedStore.items.first(where: { $0.id == id }) {
            return found
        }
        if let seen = stylistScanner.currentItem() {
            let record = unifiedStore.upsert(UnifiedItem(
                tripId: tripStore.activeTrip?.id, storeName: tripStore.activeTrip?.storeName ?? "",
                brand: seen.item.brand, itemType: seen.item.item,
                colors: seen.item.color.isEmpty ? [] : [seen.item.color],
                material: seen.item.quality, size: seen.item.size,
                category: seen.item.closetCategory.rawValue, formality: seen.item.formality,
                tagPrice: seen.item.tagPrice, priceEvidence: seen.evidence,
                resaleText: seen.item.resale, verdict: seen.verdictCall?.rawValue ?? "",
                location: seen.item.location, seenYaw: seen.seenYaw, status: .flagged
            ), photo: seen.photo)
            currentFocusItemId = record.id
            return record
        }
        return unifiedStore.latestItem(inTrip: tripStore.activeTrip?.id)
    }

    private func addStylistUsage(_ usage: DirectClaudeClient.Usage) {
        sessionUsage.add(usage)
        usageTracker.recordClaude(usage, model: ClaudeOneShot.model, isScan: false)
        if stylistScanner.isScanning { stylistScanner.addUsage(usage) }
    }

    // MARK: Style profile setup by voice

    func startStyleInterview() {
        guard config.hasDirectKey else {
            announce("Setting up the profile by voice needs your Claude API key. You can also fill it in under Settings, Style profile.")
            return
        }
        let step = pausedInterviewStep ?? 0
        pausedInterviewStep = nil
        interviewStep = step
        let intro = step == 0
            ? "Let's set up your style profile: eight quick questions. Say skip to pass, or stop to finish later. "
            : "Let's carry on. "
        askInterview(intro + StylistPrompts.interviewQuestions[step])
    }

    private func askInterview(_ text: String) {
        transcript.append(TranscriptMessage(role: .assistant, text: text))
        restAfterSpeech = false
        announcedScanHit = false
        speak(text, audioPath: nil)
    }

    private func handleInterviewAnswer(_ text: String) async {
        guard let step = interviewStep else { return }
        transcript.append(TranscriptMessage(role: .user, text: text))
        if StylistCommand.isStop(text) {
            finishInterview(pausedAt: step)
            return
        }
        if !StylistCommand.isSkip(text) {
            do {
                let (updates, usage) = try await feedbackClient.extract(
                    said: text, context: nil, question: StylistPrompts.interviewQuestions[step], apiKey: config.anthropicAPIKey)
                addStylistUsage(usage)
                let changes = applyProfileUpdates(updates, said: text, context: nil, setupAnswer: true)
                if !changes.isEmpty {
                    transcript.append(TranscriptMessage(role: .system, text: "🧠 Style profile: \(changes.joined(separator: "; "))"))
                }
            } catch {
                transcript.append(TranscriptMessage(role: .system, text: "🧠 Couldn't reach Claude – that answer was not saved"))
            }
        }
        guard interviewStep == step else { return }
        let next = step + 1
        if next < StylistPrompts.interviewQuestions.count {
            interviewStep = next
            askInterview("Noted. " + StylistPrompts.interviewQuestions[next])
        } else {
            finishInterview(pausedAt: nil)
        }
    }

    /// - Parameter pausedAt: the question to continue with later (nil = finished)
    private func finishInterview(pausedAt step: Int?) {
        interviewStep = nil
        pausedInterviewStep = step
        if step == nil {
            announce(stylistStore.settings.polite("Thank you") + " Your style profile is set, and I'll keep learning as we go.", note: false)
        } else {
            announce("No problem. Say \"set up my style profile\" to carry on.", note: false)
        }
    }

    /// No answer in time: pause and continue later at the same question
    private func pauseInterview() {
        guard let step = interviewStep else { return }
        interviewStep = nil
        pausedInterviewStep = step
        transcript.append(TranscriptMessage(role: .system, text: "🧠 Profile setup paused – say \"set up my style profile\" to carry on"))
    }

    // MARK: My Closet, Tag Reading & Guided Authenticity Check (Upgrades 6 & 7)

    /// Catalogs an image into My Closet using one small Haiku call (thinking off).
    func addClosetItemFromCamera() async -> String {
        guard let prepared = await capturePreparedPhoto(mode: .closeUp, modeLabel: "Closet", preferHighRes: true) else { return notice ?? "Camera unavailable" }
        let result = await addClosetItem(from: prepared.image, alreadyPrepared: true)
        transcript.append(TranscriptMessage(role: .system, text: result, captureId: prepared.captureId))
        return result
    }

    func addClosetItem(from image: UIImage, alreadyPrepared: Bool = false) async -> String {
        guard config.hasDirectKey else {
            return "Add your Claude API key in Settings first."
        }
        // Privacy: fail safely – never catalog a photo that cannot be privacy-checked
        guard let image = PrivacyImageProcessor.sanitizeForStorageOrNil(ImageTools.normalizedUp(image)) else {
            return "That photo couldn't be privacy-checked — try again."
        }
        if !alreadyPrepared, let prepared = prepareAndRecordImage(image, mode: .closeUp, modeLabel: "Closet", fromGlasses: false) {
            transcript.append(TranscriptMessage(role: .system, text: "Closet photo", captureId: prepared.captureId))
        }
        do {
            let (tagged, usage) = try await closetTagger.tag(image: image, apiKey: config.anthropicAPIKey)
            sessionUsage.add(usage)
            usageTracker.recordClaude(usage, model: ClaudeOneShot.model, isScan: false)
            guard let tagged else { return "Couldn't identify that garment clearly — try better lighting." }
            let saved = closetStore.add(tagged, photo: image)
            transcript.append(TranscriptMessage(role: .system, text: "🧥 Added to My Closet: \(saved.summaryLine)"))
            return "Added \(saved.summaryLine) to My Closet."
        } catch {
            return "Couldn't reach Claude to catalog that piece."
        }
    }

    private func addCurrentViewToCloset() async {
        guard config.hasDirectKey else {
            announce("Adding to your closet needs your Claude API key in Settings, sir.")
            return
        }
        let prepared: PreparedCapture?
        if rayBanManager.isRunning, let live = rayBanManager.latestScanImage ?? rayBanManager.latestImage {
            prepared = prepareAndRecordImage(live, mode: .closeUp, modeLabel: "Closet", fromGlasses: true)
        } else {
            prepared = await capturePreparedPhoto(mode: .closeUp, modeLabel: "Closet")
        }
        guard let prepared else {
            announce("I couldn't capture a clear photo to add to your closet, sir.")
            return
        }
        let message = await addClosetItem(from: prepared.image, alreadyPrepared: true)
        if let lastIdx = transcript.indices.last {
            transcript[lastIdx].captureId = prepared.captureId
        }
        if message.hasPrefix("Added") { Chime.shared.playSaved() }
        announce(stylistStore.settings.polite(message.trimmingCharacters(in: CharacterSet(charactersIn: "."))), note: false)
    }

    private func handleGoesWith() async {
        guard !closetStore.items.isEmpty else {
            announce("Your closet is empty so far, sir. Add a few staples in Settings or import your style profile.")
            return
        }
        let seen = stylistScanner.currentItem()
        if let seen {
            // Fast, free on-device check first
            let compat = ClosetCompatibility.evaluate(
                category: seen.item.closetCategory,
                name: seen.item.item,
                colors: seen.item.color.isEmpty ? [] : [seen.item.color],
                styleTags: [],
                formality: seen.item.formality,
                closet: closetStore.items
            )
            // Follow with one compact text-only Haiku call (<300 tokens, no photos) when API key is available
            if config.hasDirectKey {
                let desc = [seen.item.color, seen.item.brand, seen.item.item, seen.item.feature].filter { !$0.isEmpty }.joined(separator: " ")
                if let (reply, usage) = try? await goesWithClient.check(
                    itemDescription: desc,
                    closetSummary: closetStore.compactSummary,
                    profileSummary: styleStore.profile.summary,
                    addressPrompt: stylistStore.settings.promptAddress,
                    apiKey: config.anthropicAPIKey
                ), !reply.isEmpty {
                    addStylistUsage(usage)
                    transcript.append(TranscriptMessage(role: .assistant, text: reply))
                    announce(reply, note: false)
                    return
                }
            }
            if let hint = compat.spokenHint {
                announce("\(stylistStore.settings.addressPrefix)\(hint)", note: false)
                return
            }
        }
        // No active scan item: snap a photo and let Jarvis evaluate with closet context
        guard config.hasDirectKey else {
            announce("I need your Claude API key to inspect a new item, sir.")
            return
        }
        let image = await photoForQuestion()
        await sendDirect(text: "What does this go with in my closet, and do I already own something too similar?", image: image)
    }

    private func handleWhoMadeThis() async {
        guard config.hasDirectKey else {
            announce("Looking up a manufacturer tag needs your Claude API key, sir.")
            return
        }
        let prepared: PreparedCapture?
        if rayBanManager.isRunning, let live = rayBanManager.latestScanImage ?? rayBanManager.latestImage {
            prepared = prepareAndRecordImage(live, mode: .closeUp, modeLabel: "Tag", fromGlasses: true)
        } else {
            prepared = await capturePreparedPhoto(mode: .closeUp, modeLabel: "Tag", preferHighRes: true)
        }
        guard let prepared else {
            announce("I couldn't capture the tag, sir.")
            return
        }
        let insights = TagReader.inspect(image: prepared.image, profile: styleStore.profile)
        let labelBrand = stylistScanner.currentItem()?.item.brand ?? thriftScanner.lastScan?.result.brand
        if insights.rnNumber != nil || insights.caNumber != nil {
            do {
                let (reply, usage) = try await tagLookupClient.lookup(
                    rn: insights.rnNumber,
                    ca: insights.caNumber,
                    labelBrand: labelBrand,
                    addressPrompt: stylistStore.settings.promptAddress,
                    apiKey: config.anthropicAPIKey
                )
                addStylistUsage(usage)
                let extra = insights.briefSummary.isEmpty ? "" : " (\(insights.briefSummary))"
                transcript.append(TranscriptMessage(role: .assistant, text: reply + extra, captureId: prepared.captureId))
                announce(reply, note: false)
                return
            } catch {
                print("[TagReader] Lookup failed: \(error)")
            }
        }
        if !insights.briefSummary.isEmpty {
            let line = "\(stylistStore.settings.addressPrefix)I couldn't see an RN or CA number, but the tag shows \(insights.briefSummary)."
            transcript.append(TranscriptMessage(role: .assistant, text: line, captureId: prepared.captureId))
            announce(line, note: false)
        } else {
            let line = "Hold the care tag a little closer so I can read the RN or CA number, sir."
            transcript.append(TranscriptMessage(role: .assistant, text: line, captureId: prepared.captureId))
            announce(line, note: false)
        }
    }

    private func startAuthenticityCheck() async {
        guard config.hasDirectKey else {
            announce("The authenticity red-flag check needs your Claude API key in Settings, sir.")
            return
        }
        let seen = stylistScanner.currentItem()
        authBrand = seen?.item.brand ?? thriftScanner.lastScan?.result.brand ?? ""
        authValueEstimate = seen?.evidence?.median ?? seen?.item.resaleEstimate ?? thriftScanner.lastScan?.evidence?.median
        authFindings = []
        authStep = .logo
        transcript.append(TranscriptMessage(role: .system, text: "🔍 Fake check started (4 close-ups: logo, neck tag, care tag, hardware)"))
        askInterview(AuthenticityClient.Step.logo.promptLine)
    }

    private func handleAuthenticityResponse(_ text: String) async {
        guard let step = authStep else { return }
        transcript.append(TranscriptMessage(role: .user, text: text))
        if StylistCommand.isStop(text) {
            finishAuthenticityCheck()
            return
        }
        let low = text.lowercased()
        if low.contains("phone") {
            // One-shot: this close-up comes from the iPhone camera even though
            // the glasses are connected ("use your phone camera for this one, then say phone")
            preferPhoneCloseUp = true
        }
        if !StylistCommand.isSkip(text) {
            let prepared = await capturePreparedPhoto(mode: .closeUp, modeLabel: "Authenticity", preferHighRes: true, forceIPhone: preferPhoneCloseUp)
            preferPhoneCloseUp = false
            guard let prepared else {
                askInterview("I couldn't capture that close-up, sir. Try again or say skip.")
                return
            }
            if let index = transcript.indices.last { transcript[index].captureId = prepared.captureId }
            let image = prepared.image
            // Blur gate: close-up stitching requires high sharpness; prompt iPhone camera if soft
            let wantPhone = prepared.source == .iPhone
            if let detail = GrayThumbnail(image, side: GrayThumbnail.sharpnessSide),
               detail.sharpness < AuthenticityClient.minCloseUpSharpness {
                if wantPhone {
                    askInterview("That close-up is still too soft, sir. Hold the phone steady and try again, or say skip.")
                } else {
                    askInterview("That shot is too blurry for stitching, sir. Use your phone camera for this one, then say phone.")
                }
                return
            }
            do {
                let (finding, usage) = try await authClient.inspectCloseUp(
                    image: image, step: step, brandHint: authBrand, apiKey: config.anthropicAPIKey
                )
                addStylistUsage(usage)
                if let finding {
                    authFindings.append(finding)
                    let reasonLine = finding.reasons.joined(separator: "; ")
                    transcript.append(TranscriptMessage(role: .system,
                        text: "🔍 \(step.shortLabel.capitalized): \(finding.rating.rawValue)" + (reasonLine.isEmpty ? "" : " – \(reasonLine)"),
                        captureId: prepared.captureId))
                }
            } catch {
                transcript.append(TranscriptMessage(role: .system, text: "🔍 Close-up check failed – moving on"))
            }
        }
        if let next = AuthenticityClient.Step(rawValue: step.rawValue + 1) {
            authStep = next
            askInterview(next.promptLine)
        } else {
            finishAuthenticityCheck()
        }
    }

    private func finishAuthenticityCheck() {
        authStep = nil
        guard !authFindings.isEmpty else {
            announce("Fake check cancelled, sir.")
            return
        }
        let verdict = AuthenticityClient.combine(
            authFindings,
            estimatedValue: authValueEstimate,
            addressPrefix: stylistStore.settings.addressPrefix
        )
        transcript.append(TranscriptMessage(role: .assistant, text: "🔍 \(verdict)"))
        announce(verdict, note: false)
    }

    // MARK: Upgrade 11 — Guided Close-Up Condition Grading & Flaw Tolerance Learning

    private func startConditionInspection(targetItemId: UUID?) async {
        guard config.hasDirectKey else {
            announce("Condition inspection needs your Claude API key in Settings, sir.")
            return
        }
        let item: UnifiedItem?
        if let targetItemId {
            item = unifiedStore.items.first(where: { $0.id == targetItemId }) ?? resolveCurrentUnifiedItem()
        } else {
            item = resolveCurrentUnifiedItem()
        }
        let category = item.flatMap { ClosetItem.Category(rawValue: $0.category) } ?? .top
        let desc = item?.title ?? "garment"
        conditionItemId = item?.id
        conditionItemDescription = desc
        conditionBaseValue = item?.estimatedValue
        let hay = "\(item?.brand ?? "") \(item?.itemType ?? "") \(item?.material ?? "")".lowercased()
        conditionIsWorkwear = hay.contains("denim") || hay.contains("carhartt") || hay.contains("workwear")
            || hay.contains("selvedge") || hay.contains("jean")
        conditionSteps = ConditionInspectionClient.steps(for: item?.itemType ?? "", category: category)
        conditionResults = []
        conditionStepIndex = 0
        transcript.append(TranscriptMessage(role: .system,
            text: "🔎 Condition inspection started (\(conditionSteps.count) close-up views for \(desc))"))
        askInterview(conditionSteps[0].promptLine)
    }

    private func handleConditionStepResponse(_ text: String) async {
        guard let idx = conditionStepIndex, conditionSteps.indices.contains(idx) else { return }
        let step = conditionSteps[idx]
        transcript.append(TranscriptMessage(role: .user, text: text))
        let low = text.lowercased()
        if StylistCommand.isStop(text) || low == "done" || low.contains("that's enough") || low.contains("thats enough") {
            finishConditionInspection()
            return
        }
        if low.contains("phone") {
            // One-shot: this close-up comes from the iPhone camera even though
            // the glasses are connected ("use your phone camera for this one, then say phone")
            preferPhoneCloseUp = true
        }
        var flawAlert: String?
        if !StylistCommand.isSkip(text) {
            let prepared = await capturePreparedPhoto(mode: .closeUp, modeLabel: "Condition", preferHighRes: true, forceIPhone: preferPhoneCloseUp)
            preferPhoneCloseUp = false
            guard let prepared else {
                askInterview("I couldn't capture that view, sir. Try again or say skip.")
                return
            }
            if let index = transcript.indices.last { transcript[index].captureId = prepared.captureId }
            let safeImage = prepared.image
            let wantPhone = prepared.source == .iPhone
            if let detail = GrayThumbnail(safeImage, side: GrayThumbnail.sharpnessSide),
               detail.sharpness < AuthenticityClient.minCloseUpSharpness {
                if wantPhone {
                    askInterview("That close-up is still a touch soft, sir. Hold the phone steady and try again, or say skip.")
                } else {
                    askInterview("That close-up is a touch soft, sir. Hold steady or use your phone camera and say phone.")
                }
                return
            }
            if let itemId = conditionItemId {
                unifiedStore.addInspectionPhoto(safeImage, to: itemId, viewLabel: step.label)
            }
            do {
                let (result, usage) = try await conditionClient.inspect(
                    image: safeImage, step: step, itemDescription: conditionItemDescription, apiKey: config.anthropicAPIKey
                )
                addStylistUsage(usage)
                if let result {
                    conditionResults.append(result)
                    let flawNote = result.flaws.first.map { " — \($0.severity) \($0.type) at \($0.location)" } ?? ""
                    transcript.append(TranscriptMessage(role: .system,
                        text: "🔎 \(step.label.capitalized): Grade \(result.grade.rawValue) (\(result.score)/10)\(flawNote)",
                        captureId: prepared.captureId))
                    if let bad = result.flaws.first(where: { $0.severity == "major" || $0.severity == "moderate" }) {
                        flawAlert = "I spot a \(bad.severity) \(bad.type) at the \(bad.location). "
                    }
                }
            } catch {
                transcript.append(TranscriptMessage(role: .system, text: "🔎 Inspection step failed — moving on"))
            }
        }
        let nextIdx = idx + 1
        if conditionSteps.indices.contains(nextIdx) {
            conditionStepIndex = nextIdx
            askInterview((flawAlert ?? "") + conditionSteps[nextIdx].promptLine)
        } else {
            finishConditionInspection()
        }
    }

    private func finishConditionInspection() {
        conditionStepIndex = nil
        let results = conditionResults
        let itemId = conditionItemId
        let baseValue = conditionBaseValue
        let isWorkwear = conditionIsWorkwear
        conditionSteps = []
        conditionResults = []
        conditionItemId = nil
        guard !results.isEmpty else {
            announce("Condition check cancelled, sir.")
            return
        }
        let report = ConditionInspectionClient.combine(
            results,
            baseValue: baseValue,
            isDenimOrWorkwear: isWorkwear,
            multipliers: ConditionMultipliers.load(),
            addressPrefix: stylistStore.settings.addressPrefix
        )
        if let itemId {
            unifiedStore.update(id: itemId) { item in
                item.conditionGrade = report.grade.rawValue
                item.conditionScore = report.score
                item.conditionConfidence = report.confidence
                item.flaws = report.flaws
                item.inspectedViews = report.inspectedViews
                item.conditionNotes = report.summaryNote
                if var draft = item.listingDraft {
                    draft.conditionNotes = report.summaryNote
                    item.listingDraft = draft
                } else if item.status == .bought {
                    item.listingDraft = ListingDraft.make(
                        brand: item.brand, item: item.itemType,
                        color: item.colors.first ?? "", size: item.size,
                        conditionNotes: report.summaryNote,
                        evidence: item.priceEvidence, resale: item.resaleText
                    )
                }
            }
        }
        transcript.append(TranscriptMessage(role: .assistant,
            text: "🔎 Grade \(report.grade.rawValue) (\(report.score)/10, \(report.confidence) confidence): \(report.spokenVerdict)"))
        announce(report.spokenVerdict, note: false)
    }

    /// Instant zero-API learning of personal flaw tolerances ("that stain comes out easy", "I don't mind pilling", "never buy holes")
    private func handleFlawToleranceComment(_ text: String) -> Bool {
        let low = text.lowercased()
        let cues: [(match: [String], term: String)] = [
            (["don't mind pilling", "dont mind pilling", "pilling is fine", "okay with pilling", "ok with pilling"], "tolerates minor pilling"),
            (["stain comes out", "stains come out", "don't mind stains", "dont mind stains", "can wash that out"], "comfortable treating removable stains"),
            (["don't mind fading", "dont mind fading", "love fading", "like the fade", "good fade"], "likes natural vintage fade"),
            (["can sew", "easy fix", "don't mind missing button", "dont mind missing buttons"], "comfortable fixing buttons/seams"),
            (["hate stains", "no stains", "never buy stains", "skip stains"], "avoids any stains"),
            (["no holes", "hate holes", "skip holes", "no moth holes"], "strictly avoids holes"),
            (["hate pilling", "no pilling", "skip pilling"], "avoids pilling"),
        ]
        guard let matched = cues.first(where: { pair in pair.match.contains { low.contains($0) } }) else {
            return false
        }
        transcript.append(TranscriptMessage(role: .user, text: text))
        styleStore.update("Flaw tolerance: \(matched.term)") { profile in
            if let idx = profile.flawTolerances.firstIndex(where: { $0.term == matched.term }) {
                profile.flawTolerances[idx].count += 1
                profile.flawTolerances[idx].firm = true
            } else {
                profile.flawTolerances.append(LearnedTerm(term: matched.term, count: 2, firm: true))
            }
        }
        transcript.append(TranscriptMessage(role: .system, text: "🧠 Style profile: \(matched.term)"))
        announce("Noted, sir — I'll remember that for condition grading.", note: false)
        return true
    }

    // MARK: Import my-colors.json & my-style-profile.json

    func importColors(from url: URL) throws -> String {
        let imported = try ColorsImportFile.read(from: url)
        styleStore.update("Imported color palette") { imported.apply(to: &$0) }
        let count = imported.bestColors?.count ?? 0
        return "Imported your color palette (\(imported.season ?? "custom"), \(count) best colors)."
    }

    func importStyleProfileFile(from url: URL) throws -> String {
        let imported = try StyleProfileImportFile.read(from: url)
        styleStore.replace(with: imported.profile)
        let seeds = imported.closetSeeds()
        if !seeds.isEmpty { closetStore.merge(seeds) }
        return "Imported your style profile and seeded \(seeds.count) closet staples."
    }

    // MARK: Backup (profile + shortlist + finds + liked items + closet in one file)

    func exportStyleBackup() throws -> URL {
        var photos = thriftStore.photoData()
        for entry in stylistStore.shortlist {
            guard let file = entry.photoFile, let url = stylistStore.photoURL(for: entry),
                  let data = try? Data(contentsOf: url) else { continue }
            photos[file] = data
        }
        for (file, data) in likedStore.photoData() {
            photos[file] = data
        }
        for (file, data) in closetStore.photoData() {
            photos[file] = data
        }
        let backup = StyleBackup(profile: styleStore.profile, stylist: stylistStore.settings,
                                 shortlist: stylistStore.shortlist, finds: thriftStore.finds,
                                 likedItems: likedStore.items, closetItems: closetStore.items, photos: photos)
        return try backup.write()
    }

    /// - Returns: what was restored, in plain English
    func importStyleBackup(from url: URL) throws -> String {
        let backup = try StyleBackup.read(from: url)
        styleStore.replace(with: backup.profile)
        var settings = backup.stylist
        settings.firstName = String(settings.firstName.prefix(40))
        stylistStore.settings = settings
        stylistStore.merge(backup.shortlist, photos: backup.photos)
        thriftStore.merge(backup.finds, photos: backup.photos)
        let likedCount = backup.likedItems?.count ?? 0
        if let liked = backup.likedItems {
            likedStore.merge(liked, photos: backup.photos)
        }
        let closetCount = backup.closetItems?.count ?? 0
        if let closet = backup.closetItems {
            closetStore.merge(closet, photos: backup.photos)
        }
        return "Restored your style profile, \(backup.shortlist.count) shortlist items, \(backup.finds.count) finds, \(likedCount) liked items and \(closetCount) closet pieces."
    }

    // MARK: - History

    func resetConversation() {
        transcript.removeAll()
        bridge.resetConversation()
        directClient.reset()
        sessionQuestions = 0
        sessionUsage = DirectClaudeClient.Usage()
        usageTracker.resetSession()
        lastGatewayMode = nil
        gatewayMemorySent = false
        errorMessage = nil
    }
}
