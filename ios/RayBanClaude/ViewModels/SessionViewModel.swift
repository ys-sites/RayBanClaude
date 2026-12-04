import Foundation
import Combine
import SwiftUI
import UIKit
import MWDATCore

enum SessionState: String {
    case disconnected = "Offline"
    case idle = "Ready, sir."
    case standby = "Standby"
    case listening = "Listening, sir."
    case thinking = "Thinking, sir."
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
    /// One canonical result for every prepared capture (photo + privacy + calibration + chat record).
    /// A single shared type so producers and consumers can never drift apart again.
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
            config.save()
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

    /// Sample conversation for screenshots (`-demo`): nothing is started or sent
    private func loadDemo() {
        activeFrameSource = .rayBan
        isConnected = true
        frameSourceStatus = .connected
        modeManager.setActiveMode(VisionMode.hvac)
        transcript = [
            TranscriptMessage(role: .user, text: "How old is the boiler and what does F28 mean?"),
            TranscriptMessage(role: .assistant, text: "A Thermavia CondPro 24 from 2014, so a good twelve years old. F28 means: ignition failed – first check whether the gas valve is open."),
            TranscriptMessage(role: .user, text: "Set a timer for ten minutes for the pasta."),
            TranscriptMessage(role: .system, text: "📱 Timer \"Pasta\" set for 10 min"),
            TranscriptMessage(role: .assistant, text: "On it – I'll let you know in ten minutes."),
        ]
        var confirmation: ActionConfirmation?
        if DemoMode.showConfirmation {
            transcript.append(TranscriptMessage(role: .user, text: "Call Mom."))
            transcript.append(TranscriptMessage(role: .system, text: "📱 Follow-up on the iPhone: call Mom (mobile)"))
            confirmation = ActionConfirmation(kind: .call, title: "Call Mom?",
                                              options: [.init(label: "Mom (mobile)", value: "+490000000000")])
        }
        phoneActions.showDemo(timerLabel: "Pasta", seconds: 9 * 60 + 41, confirmation: confirmation)
        memory.loadDemo(["Daughter is named Mia, birthday on May 3", "Drinks espresso without sugar", "Works as a heating engineer"])
        state = .standby
    }
