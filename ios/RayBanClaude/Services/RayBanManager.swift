import Foundation
import Combine
import CoreMedia
import UIKit
import MWDATCore
import MWDATCamera
import MWDATInputs
import MWDATMotion

/// Glasses gestures the app understands (translated from `MWDATInputs.InputEvent`)
enum GlassesGesture: Equatable {
    /// Double tap on the touchpad (or action button): listen immediately, without a wake word
    case listen
    /// Capture button pressed briefly: take a photo and ask “What do you see?”
    case photo
    /// Back gesture: cancel the answer or listening (real glasses don't deliver it yet, according to Meta)
    case cancel
}

/// Camera and gestures of the Ray-Ban Meta (Gen 1 and Gen 2) via the Meta Wearables DAT SDK 1.x.
///
/// As with Meta AI, the glasses do NOT film constantly: they are only “ready”. The device session stays
/// open so that touchpad and capture button events arrive (experimental module `MWDATInputs`) – the
/// camera, however, only starts for a photo (camera → stream → photo) and switches off again after a short
/// grace period. If gestures are turned off, the session ends together with the camera.
///
/// Flow according to the SDK: registration → camera permission → start DeviceSession →
/// wait for `.started` → attach inputs · per photo: add camera → audio (HFP) → stream.
@MainActor
final class RayBanManager: NSObject, ObservableObject, FrameSource {

    // MARK: FrameSource

    @Published private(set) var latestFrame: Data?
    @Published private(set) var latestImage: UIImage?
    /// Non-published latest frame for live scanners – zero SwiftUI redraws when the screen is off/backgrounded
    private(set) var latestScanImage: UIImage?
    /// When `latestScanImage` was received – the scan path updates it on every
    /// frame while the JPEG gate (used for `latestFrame`) is off during a live scan.
    private var latestScanImageAt = Date.distantPast
    /// Measured DAT video/photo pixel dimensions & orientation logged on first real glasses frame
    @Published private(set) var measuredFrameGeometry: String = ""
    private var loggedVideoFrameGeometry = false
    private var loggedPhotoGeometry = false
    /// Updated from SwiftUI scenePhase: skips live preview UI work unless the app is actively in the foreground
    var isForeground: Bool = true {
        didSet {
            if !isForeground { latestImage = nil }
        }
    }
    @Published private(set) var isRunning: Bool = false
    @Published private(set) var connectionStatus: FrameSourceStatus = .disconnected
    @Published private(set) var frameCount: Int = 0
    let sourceType: FrameSourceType = .rayBan

    // MARK: Device status

    @Published private(set) var glassesName: String = "Not connected"
    @Published private(set) var deviceModel: String?
    @Published private(set) var batteryLevel: Int?
    @Published private(set) var hingesOpen: Bool?
    /// Worn (true), taken off (false) or unknown – from the glasses' wear sensor
    @Published private(set) var donned: Bool?
    /// Thrift live scan: camera stays on at a low frame rate, frames and head motion go to the scanner
    @Published private(set) var scanning = false
    /// POV recording in progress: the camera idle-stop must not release the stream.
    /// Set by SessionViewModel at recording start/stop.
    var recordingActive = false
    /// Raw HEVC sample buffers for POV recording — the same stream the AI sees.
    /// Set by SessionViewModel; invoked on the MainActor from the video-frame listener.
    var onVideoSampleBuffer: ((CMSampleBuffer) -> Void)?
    /// Head motion (IMU) arrives from the glasses during a scan
    @Published private(set) var motionActive = false
    @Published private(set) var hasActiveDevice: Bool = false
    @Published private(set) var isRegistered: Bool = false
    /// The Meta AI app is open and waiting for "Allow"
    @Published private(set) var isRegistering = false
    @Published private(set) var registrationLabel: String = "Not registered"
    @Published private(set) var updateHint: String?

    // MARK: Gestures

    /// Touchpad and capture button events are currently reaching the app
    @Published private(set) var gesturesActive: Bool = false
    /// Why gestures don't work (e.g. not enabled)
    @Published private(set) var gestureHint: String?
    /// Recognized gesture – the flow controller decides what happens
    var onGesture: ((GlassesGesture) -> Void)?
    /// Gestures on: session stays open. Off (default): session only for the photo (as before gestures).
    var gesturesEnabled = false {
        didSet {
            guard gesturesEnabled != oldValue else { return }
            gesturesEnabledChanged()
        }
    }

    // MARK: SDK objects

    private var deviceSession: DeviceSession? {
        // The experimental voice quality must not reconfigure audio while a glasses session is open
        didSet { AudioSessionManager.shared.glassesSessionOpen = deviceSession != nil }
    }
    private var camera: Camera?
    private var inputs: Inputs?
    private let sessionTokens = ListenerTokenBag()
    private let streamTokens = ListenerTokenBag()
    private let photoTokens = ListenerTokenBag()
    private let inputsTokens = ListenerTokenBag()
    private let deviceTokens = ListenerTokenBag()
    private var registrationTask: Task<Void, Never>?
    private var deviceMonitorTask: Task<Void, Never>?
    private var captureInProgress = false
    @Published private(set) var lastCaptureFailure: GlassesCaptureFailure?

    /// Query the SDK link independently of the streaming camera's standby state.
    /// Never touches `Wearables.shared` before the SDK configured successfully:
    /// with no Meta credentials (e.g. the simulator/CI) `configure()` fails and
    /// any access to `Wearables.shared` is a fatal error — so this is simply false.
    var glassesConnected: Bool {
        guard WearablesSupport.isConfigured else { return false }
        return Wearables.shared.devices.compactMap { Wearables.shared.deviceForIdentifier($0) }
            .contains { $0.linkState == .connected }
    }
    /// Camera start for a photo
    private var startTask: Task<Void, Never>?
    /// Session setup – concurrent callers wait for the same setup
    private var sessionTask: Task<DeviceSession?, Never>?
    private var sessionAttempt = 0
    /// Permission check – concurrent callers share one check (see ensureAccess)
    private var accessTask: Task<Bool, Never>?
    private var accessAttempt = 0
    private var sessionRetryTask: Task<Void, Never>?
    private var inputsDrain: Task<Void, Never>?
    private var inputsAttachTask: Task<Void, Never>?
    private nonisolated let gate = FrameGate()
    private let photoRequest = PhotoRequest()
    private var photoToken: UUID?
    private var latestFrameAt = Date.distantPast
    private(set) var lastSuccessfulCapture: Date?
    private(set) var lastCaptureKind = "None"
    private(set) var cameraPermissionLabel = "Unknown"

    var diagnosticReport: String {
        "SDK=\(WearablesSupport.isConfigured ? "configured" : "unavailable"); registration=\(isRegistered ? "registered" : "unregistered"); detected=\(hasActiveDevice); link=\(glassesConnected ? "connected" : "disconnected"); permission=\(cameraPermissionLabel); session=\(deviceSession.map { String(describing: $0.state) } ?? "none"); stream=\(camera.map { String(describing: $0.stream.state) } ?? "none"); status=\(connectionStatus.label); lastFailure=\(lastCaptureFailure.map { String(describing: $0) } ?? "none"); \(AudioSessionManager.shared.diagnosticReport)"
    }
    /// Why connecting to the Meta AI app failed (shown in the setup screen)
    @Published private(set) var registrationProblem: String?
    /// Last decoded video picture – the watchdog restarts a stream that says "streaming" but sends nothing
    private var lastPictureAt = Date.distantPast
    private var stallWatchdog: Task<Void, Never>?
    /// Restarts since the last picture arrived
    private var stallRestarts = 0
    private let maxStallRestarts = 3
    private let stallTimeout: TimeInterval = 8
    private let stallCheckInterval: UInt64 = 2_000_000_000     // 2 s
    /// A stream that begins paused gets this long to resume before the user is told what to do
    private let pausedStartGrace: TimeInterval = 8
    /// Glasses are selected as the image source and ready (camera only starts on demand)
    private var isArmed = false
    /// Released before the app is suspended – don't reopen a session on its own
    private var isSuspended = false
    private var idleStopTask: Task<Void, Never>?
    /// Audio (HFP) has been set up once and had time to settle
    private var audioSettled = false

    // MARK: Session and gesture state

    private var sessionStartedAt: Date = .distantPast
    /// Tapped the touchpad once → session paused (system gesture)
    private var sessionPaused = false
    /// A camera has already run on this session – a restart can fail according to Meta issue #260
    private var sessionHadCamera = false
    /// Consecutive failed session rebuilds
    private var sessionFailures = 0
    /// Inputs have already left the initial `.inactive` state once
    private var inputsLeftInactive = false
    private var inputsRetries = 0
    /// Gestures not available for this app/glasses – stop trying
    private var inputsBlocked = false

    /// For photos only: according to Meta, `hvc1` also delivers with the iPhone locked (background) – `raw` only in the foreground.
    /// Medium resolution spares Bluetooth and battery; the photos themselves still arrive at 1440×1080.
    private let photoStreamConfig = StreamConfiguration(videoCodec: .hvc1, resolution: .medium, frameRate: 15)
    /// Higher resolution (`.high`, 720×1280 in DAT 1.0.1) used ONLY for single-photo close-ups
    /// (tags, authenticity, condition) where the gaze crop trims 40% of the frame.
    private let closeUpPhotoStreamConfig = StreamConfiguration(videoCodec: .hvc1, resolution: .high, frameRate: 15)
    /// Live scan (On pause): 2 fps is the lowest Meta DAT rate that still detects pauses and saves major glasses battery
    private let lowPowerScanStreamConfig = StreamConfiguration(videoCodec: .hvc1, resolution: .medium, frameRate: 2)
    /// Live scan (Continuous): 7 fps keeps up with walking rack-to-rack
    private let continuousScanStreamConfig = StreamConfiguration(videoCodec: .hvc1, resolution: .medium, frameRate: 7)
    private var scanLowFrameRate = true
    private var preferHighResCloseUp = false
    private var streamConfig: StreamConfiguration {
        guard scanning else { return preferHighResCloseUp ? closeUpPhotoStreamConfig : photoStreamConfig }
        return scanLowFrameRate ? lowPowerScanStreamConfig : continuousScanStreamConfig
    }
    /// Receives video frames and head motion for the scanner (thread-safe, used from SDK threads)
    private let scanTap = ScanTap()
    private var motion: Motion?
    private var motionTask: Task<Void, Never>?
    /// Motion could not be attached in this scan – don't keep trying
    private var motionFailed = false
    /// As in Meta's BirdSpotter example: touchpad and both buttons. The capture button alone
    /// reported “active” there but delivered nothing. “Back” belongs to the app – otherwise it ends the session.
    private let inputsConfig = InputsConfiguration(sources: [.captouch, .captureButton, .actionButton], consumeBack: true)
    /// Meta: at least a 2 s pause between two sessions, otherwise the glasses can hang
    private let sessionGap: TimeInterval = 2
    private var lastTeardown: Date = .distantPast
    private let sessionStartTimeout: TimeInterval = 20
    /// The Meta AI app releases its glasses session a few seconds after the
    /// user leaves it; one retry after this pause lets a "session already
    /// exists" failure turn into a working session instead of a dead photo.
    private let sessionReleaseDelay: UInt64 = 3_000_000_000        // 3 s
    private let hfpSettleDelay: UInt64 = 2_000_000_000       // 2 s according to the Meta docs
    private let photoTimeout: UInt64 = 12_000_000_000         // 12 s
    /// How long the camera stays on after a photo (for quick follow-up questions), then it switches off
    private let cameraKeepAlive: UInt64 = 15_000_000_000      // 15 s
    /// Wait at most this long for a running stream
    private let streamReadyTimeout: TimeInterval = 15
    /// Cold wake: no session yet, so the wait must also cover waking sleeping
    /// glasses over Bluetooth plus the whole session start (up to 20 s in
    /// waitUntilStarted). 15 s expired before the camera ever came up.
    private let coldStartStreamTimeout: TimeInterval = 30
    /// Camera restart on the running session – then fall back: rebuild the session
    private let cameraRestartTimeout: TimeInterval = 8
    /// Let the exposure settle briefly after the camera starts
    private let exposureSettleDelay: UInt64 = 400_000_000      // 0.4 s
    /// A photo that is nearly black is retried this many times, after `blackRetryDelay`
    private let blackPhotoRetries = 2
    private let blackRetryDelay: UInt64 = 1_000_000_000        // 1 s
    /// Average brightness (0–255) below which an image counts as black
    private static let blackLuminanceThreshold = 6
    private static let luminanceProbeSize = 8
    private let pollInterval: UInt64 = 100_000_000             // 0.1 s
    /// Wait at most this long for the SDK to list the paired glasses
    private let deviceListTimeout: TimeInterval = 3
    /// Only attach inputs once the glasses are really connected (wait at most this long)
    private let deviceArrivalTimeout: TimeInterval = 10
    /// Pause before (re)attaching the inputs – value from Meta's BirdSpotter example
    private let inputsAttachDelay: UInt64 = 750_000_000        // 0.75 s
    private let maxInputsRetries = 5
    /// Rebuild an aborted session (tap and hold, temple closed) after this pause
    private let sessionRetryDelay: UInt64 = 5_000_000_000      // 5 s
    private let maxSessionRetries = 3
    /// If a session ran this long, earlier failed attempts no longer count
    private let stableSessionDuration: TimeInterval = 60

    private static let pausedMessage = "Paused – tap the glasses' touchpad to resume"

    private var wearables: any WearablesInterface { Wearables.shared }

    /// Session stays open after the photo (for gestures) – otherwise it ends with the camera
    private var keepsSession: Bool { gesturesEnabled && deviceSession != nil }

    /// Status without a running camera
    private var restingStatus: FrameSourceStatus { sessionPaused ? .error(Self.pausedMessage) : .standby }

    func configure(frameInterval: TimeInterval = 1.0, jpegQuality: CGFloat = 0.85) {
        gate.update(frameInterval: frameInterval, jpegQuality: jpegQuality)
    }

    // MARK: - Registration (one-time, via the Meta AI app)

    func startMonitoringRegistration() {
        guard WearablesSupport.isConfigured else {
            registrationLabel = "Meta SDK not available"
            return
        }
        updateRegistration(wearables.registrationState)
        deviceMonitorTask?.cancel()
        deviceMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let connected = self.glassesConnected
                if self.hasActiveDevice != connected {
                    self.hasActiveDevice = connected
                    CameraDiagnostics.shared.log("device link connected=\(connected)")
                }
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        registrationTask?.cancel()
        registrationTask = Task { [weak self] in
            guard let stream = self?.wearables.registrationStateStream() else { return }
            for await state in stream {
                self?.updateRegistration(state)
            }
        }
    }

    /// Sample state for screenshots (`-demo`)
    func loadDemo(linked: Bool) {
        isRegistered = linked
        hasActiveDevice = linked
        batteryLevel = linked ? 82 : nil
    }

    private func updateRegistration(_ state: RegistrationState) {
        isRegistering = state == .registering
        switch state {
        case .registered:
            isRegistered = true
            registrationProblem = nil
            registrationLabel = "Registered"
        case .registering:
            isRegistered = false
            registrationLabel = "Registering …"
        case .available:
            isRegistered = false
            registrationLabel = "Not registered"
        case .unavailable:
            isRegistered = false
            registrationLabel = "Meta AI app missing"
        @unknown default:
            isRegistered = false
            registrationLabel = "Unknown"
        }
    }

    func register() async {
        guard !isRegistered, WearablesSupport.isConfigured else { return }
        registrationProblem = nil
        do {
            connectionStatus = .connecting
            try await wearables.startRegistration()
        } catch {
            CameraDiagnostics.shared.log("Registration failed: \(error)")
            guard error != .alreadyRegistered else { return }
            let problem = describe(error)
            registrationProblem = problem
            connectionStatus = .error(problem)
        }
    }

    func unregister() async {
        guard WearablesSupport.isConfigured else { return }
        stop()
        do {
            try await wearables.startUnregistration()
        } catch {
            connectionStatus = .error("Unregistering failed: \(UserFacingError.message(for: error, fallback: "please try again"))")
        }
    }

    // MARK: - FrameSource

    /// Select the glasses as the image source: checks registration and camera permission and opens (with gestures)
    /// the session – but doesn't film yet.
    func start() throws {
        isArmed = true
        isSuspended = false
        guard startTask == nil, sessionTask == nil, deviceSession == nil else { return } // already running / starting
        Task { [weak self] in
            guard let self, await self.ensureAccess(), self.isArmed, self.deviceSession == nil else { return }
            self.connectionStatus = .standby
            self.ensureGestureSession(resetRetries: true)
        }
    }

    func stop() {
        isArmed = false
        cancelPendingWork()
        teardown(status: .disconnected)
    }

    /// Only a fresh frame from a currently running capture – never an old one
    func consumeFrame() -> Data? {
        isRunning ? latestFrame : nil
    }

    /// Start the camera early (e.g. while the user is still saying “What does it say on …”)
    func prepareCapture() {
        guard isArmed else { return }
        scheduleIdleStop()
        // Already running, starting (stream not yet “streaming”) or session being set up
        guard camera == nil, startTask == nil else { return }
        startTask = Task { [weak self] in
            await self?.startStreaming()
            self?.startTask = nil
        }
    }

    // MARK: - Thrift live scan

    /// Keep the camera on for the live scan. Uses the running camera if there is one (a restart on the
    /// same session can fail, Meta issue #260), otherwise starts at 2 fps (On pause) or 7 fps (Continuous).
    func beginScanning(detector: PauseDetector, lowFrameRate: Bool = true) async -> Bool {
        lastCaptureFailure = nil
        guard hingesOpen != false else {
            lastCaptureFailure = .hingesClosed
            return false
        }
        if !isArmed { try? start() }
        scanning = true
        scanLowFrameRate = lowFrameRate
        motionFailed = false
        stallRestarts = 0
        scanTap.set(detector)
        idleStopTask?.cancel()
        var running = isRunning
        if !running { running = await bringUpCamera() }
        guard running, scanning else {
            endScanning()
            return false
        }
        attachMotion()
        return true
    }

    /// Back to normal: the camera switches off after the usual grace period
    func endScanning() {
        guard scanning else { return }
        scanning = false
        scanTap.set(nil)
        detachMotion()
        scheduleIdleStop()
    }

    /// While scanning: restart the camera if it went away (e.g. after a short pause)
    func keepScanCameraAlive() {
        guard scanning, !isRunning, !sessionPaused, stallRestarts <= maxStallRestarts else { return }
        prepareCapture()
    }

    /// Head motion from the glasses IMU (experimental Meta module; needs Motion enabled for the app)
    private func attachMotion() {
        guard scanning, motion == nil, !motionFailed, let session = deviceSession, session.state == .started else { return }
        do {
            guard let created = try session.addMotion(configuration: MotionConfiguration(samplingRate: .hz15)) else {
                print("[Glasses] Motion not available on these glasses")
                motionFailed = true
                return
            }
            motion = created
            let samples = created.samples
            let tap = scanTap
            motionTask = Task.detached {
                for await sample in samples {
                    if Task.isCancelled { break }
                    tap.motion(gyro: sample.gyroscope?.simd, acceleration: sample.accelerometer?.simd)
                }
            }
            created.start()
            motionActive = true
        } catch {
            print("[Glasses] Motion could not be attached: \(error) – using picture comparison")
            motionFailed = true
        }
    }

    private func detachMotion() {
        motionTask?.cancel()
        motionTask = nil
        motionActive = false
        guard let current = motion else { return }
        current.stop()
        motion = nil
        try? deviceSession?.removeMotion()
    }

    /// Active head roll (degrees) estimated from fresh glasses IMU gravity, or nil if unavailable/stale
    func activeHeadRollDegrees() -> Double? {
        scanTap.currentRollDegrees()
    }

    /// Trigger a higher-resolution close-up photo (`.high` stream resolution in DAT 1.0.1) for tags,
    /// authenticity, and condition inspection. Keeps `.medium` for live 2/7 fps scanning.
    func captureCloseUpPhoto() async -> Data? {
        let result = await capturePhotoResult(highResolution: true)
        return try? result.get()
    }

    func capturePhoto() async -> Data? {
        let result = await capturePhotoResult()
        return try? result.get()
    }

    /// Silent in-conversation capture: returns the freshest frame from the live
    /// video stream the AI already reads — never fires the hardware photo
    /// capture (`stream.capturePhoto`), so the glasses play no shutter sound
    /// and JARVIS keeps talking without interruption. The audio session is
    /// never touched on this path.
    ///
    /// If the camera is asleep, it is woken through the video stream only
    /// (same silent path — no photo request). Returns nil when no fresh,
    /// usable frame arrives in time; callers must NOT fall back to a hardware
    /// capture here, or the shutter sound comes back.
    func captureSilentFrame() async -> Data? {
        guard !captureInProgress else { return nil }
        captureInProgress = true
        defer { captureInProgress = false; scheduleIdleStop() }
        // A new attempt owns the failure record: without this, a stale
        // failure from an earlier state (e.g. "missing permission" from
        // before the grant) survives into this attempt's diagnostics.
        lastCaptureFailure = nil
        if !isRunning {
            // Wake the camera through the stream only — bringUpCamera never
            // issues a photo request, so nothing audible happens.
            if !isArmed { try? start() }
            guard await bringUpCamera() else { return nil }
        }
        let deadline = Date().addingTimeInterval(3)
        while Date() < deadline {
            if let frame = freshSilentFrame() { return frame }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }

    /// Freshest usable stream frame, or nil. Prefers the already-encoded
    /// stream JPEG; during a live scan the JPEG gate is off, so the latest
    /// scanned UIImage is encoded instead. A nearly-black frame is useless
    /// to the AI and counts as no frame.
    /// `since:` additionally requires the frame to be newer than a moment
    /// (the hardware photo fallback: only a frame that arrived after the
    /// photo was requested counts). Also rejects undecodable bytes — the
    /// stream JPEG should always decode, and a corrupt frame is useless.
    private func freshSilentFrame(maxAge: TimeInterval = 2.0, since: Date? = nil) -> Data? {
        let now = Date()
        let earliest = since ?? .distantPast
        if let frame = latestFrame, latestFrameAt >= earliest,
           now.timeIntervalSince(latestFrameAt) <= maxAge, UIImage(data: frame) != nil,
           !Self.isNearlyBlack(frame) {
            lastCaptureKind = "Glasses video frame (silent)"
            return frame
        }
        if latestScanImageAt >= earliest, latestScanImageAt >= now.addingTimeInterval(-maxAge),
           let image = latestScanImage,
           let jpeg = image.jpegData(compressionQuality: 0.85), !Self.isNearlyBlack(jpeg) {
            lastCaptureKind = "Glasses scan frame (silent)"
            return jpeg
        }
        return nil
    }

    func capturePhotoResult(highResolution: Bool = false) async -> Result<Data, GlassesCaptureFailure> {
        guard !captureInProgress else { return .failure(.unknown("Another capture is in progress.")) }
        captureInProgress = true
        defer { captureInProgress = false; preferHighResCloseUp = false; scheduleIdleStop() }
        let began = Date()
        var failure: GlassesCaptureFailure = .streamTimeout
        for attempt in 0..<2 {
            lastCaptureFailure = nil
            CameraDiagnostics.shared.log("capture attempt=\(attempt + 1) armed=\(isArmed) paused=\(sessionPaused) hinges=\(String(describing: hingesOpen)) registered=\(isRegistered) linked=\(glassesConnected) stream=\(String(describing: camera?.stream.state))")
            if !isArmed { try? start() }
            preferHighResCloseUp = highResolution && !scanning
            if highResolution && !scanning && camera != nil {
                cancelPendingWork()
                teardown(status: .connecting)
            }
            // Did the stream come up this attempt? Only a photo failure
            // (stream up, photo lost) earns a second cycle — see below.
            var cameraUp = false
            if hingesOpen == false { failure = .hingesClosed }
            else if await bringUpCamera() {
                cameraUp = true
                try? await Task.sleep(nanoseconds: exposureSettleDelay)
                if let data = await takePhoto() {
                    if Self.isNearlyBlack(data) { failure = .blackFrame }
                    else if let image = UIImage(data: data) {
                        CameraDiagnostics.shared.log("source=Glasses pixels=\(image.cgImage?.width ?? 0)x\(image.cgImage?.height ?? 0) orientation=\(image.imageOrientation.rawValue) captureSeconds=\(Date().timeIntervalSince(began))")
                        lastSuccessfulCapture = Date()
                        return .success(data)
                    } else { failure = .unknown("Invalid photo data.") }
                } else { failure = .streamTimeout }
            } else if sessionPaused { failure = .sessionPausedByMeta }
            else if let reason = lastCaptureFailure { failure = reason }
            else if case .error(let detail) = connectionStatus { failure = .unknown(detail) }
            CameraDiagnostics.shared.log("capture failure=\(failure) rebuilding=\(attempt == 0 && cameraUp)")
            // A wake failure already rebuilt the session once inside
            // bringUpCamera. A second full cycle only repeats the same long
            // wait while the glasses are not answering — fail fast and let
            // the caller fall back to the iPhone camera instead. A photo
            // failure (stream was up) still gets its one full retry.
            if !cameraUp { break }
            if attempt == 0 {
                cancelPendingWork()
                teardown(status: .connecting)
            }
        }
        lastCaptureFailure = failure
        return .failure(failure)
    }

    /// True if the JPEG is (almost) completely black. Undecodable data counts as not black.
    nonisolated private static func applyOrientationOverride(_ image: UIImage) -> UIImage {
        let selected = UserDefaults.standard.string(forKey: "JarvisCameraOrientation") ?? "SDK metadata"
        let options: [String: UIImage.Orientation] = ["Up": .up, "Right": .right, "Down": .down, "Left": .left]
        guard let orientation = options[selected], let cg = image.cgImage else { return image }
        return UIImage(cgImage: cg, scale: image.scale, orientation: orientation)
    }

    private static func isNearlyBlack(_ data: Data) -> Bool {
        guard let cgImage = UIImage(data: data)?.cgImage else { return false }
        let side = luminanceProbeSize
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return false }
        let average = pixels.reduce(0) { $0 + Int($1) } / pixels.count
        return average < blackLuminanceThreshold
    }

    /// Start the camera and wait for the stream. If it doesn't restart on the continuing session
    /// (Meta issue #260), the whole session is rebuilt once (with at least a 2 s pause).
    /// A cold wake gets the longer cold-start budget: with no session yet, the
    /// wait also covers waking sleeping glasses over Bluetooth plus the whole
    /// session start, which the old 15 s cut off before the camera ever came
    /// up ("the glasses camera didn't wake up"). The rebuild applies to a cold
    /// start too — a stuck camera stream needs it just as much as a warm one.
    private func bringUpCamera() async -> Bool {
        CameraDiagnostics.shared.log("bringUpCamera armed=\(isArmed) paused=\(sessionPaused) camera=\(camera != nil)")
        let reused = sessionHadCamera && deviceSession != nil
        prepareCapture()
        idleStopTask?.cancel() // don't switch off during startup
        if await waitForStreaming(timeout: reused ? cameraRestartTimeout : coldStartStreamTimeout) { return true }
        guard isArmed, !isRunning, !sessionPaused else { return false }
        // The glasses are busy with another app: rebuilding hits the same
        // wall — fail fast with the recorded reason instead of waiting out
        // a second long cycle.
        // Same for a paused stream: only the wearer can resume it.
        if lastCaptureFailure == .sessionInUse || lastCaptureFailure == .sessionPausedByMeta { return false }
        print("[Glasses] Camera does not restart on the running session – rebuilding session")
        startTask?.cancel()
        startTask = nil
        teardown(status: .connecting)
        prepareCapture()
        idleStopTask?.cancel()
        return await waitForStreaming(timeout: streamReadyTimeout)
    }

    private func waitForStreaming(timeout: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var pausedSince: Date?
        while Date() < deadline {
            if isRunning { return true }
            // Started while the glasses weren't worn: it resumes when they are put on and tapped
            if camera?.stream.state == .paused {
                let since = pausedSince ?? Date()
                pausedSince = since
                if Date().timeIntervalSince(since) < pausedStartGrace {
                    try? await Task.sleep(nanoseconds: pollInterval)
                    continue
                }
                lastCaptureFailure = .sessionPausedByMeta
                return false
            }
            // Startup is done, but without a camera or with an error → stop waiting
            if startTask == nil {
                if camera == nil { return false }
                if case .error = connectionStatus { return false }
            }
            try? await Task.sleep(nanoseconds: pollInterval)
        }
        return isRunning
    }

    /// After the grace period without another photo: release the camera (and the session too, without gestures)
    private func scheduleIdleStop() {
        idleStopTask?.cancel()
        idleStopTask = nil
        // The live scan keeps the camera on – it switches off when the scan ends.
        // A POV recording keeps it on too (the recorder needs the stream).
        guard !scanning, !recordingActive else { return }
        idleStopTask = Task { [weak self, cameraKeepAlive] in
            try? await Task.sleep(nanoseconds: cameraKeepAlive)
            guard !Task.isCancelled, let self, self.isArmed else { return }
            self.startTask?.cancel()
            self.startTask = nil
            if self.keepsSession {
                self.stopCamera(status: self.restingStatus)
            } else {
                self.teardown(status: .standby)
            }
        }
    }

    private func takePhoto() async -> Data? {
        guard let stream = camera?.stream, stream.state == .streaming else { return nil }
        let requestedAt = Date()
        let photo: Data? = await withCheckedContinuation { continuation in
            let id = photoRequest.begin(continuation, timeout: photoTimeout)
            photoToken = id
            if let camera { subscribeToPhoto(camera, requestID: id) }
            if !stream.capturePhoto(format: .jpeg) { photoRequest.resolve(nil, id: id) }
        }
        if let photo {
            lastCaptureKind = "Glasses photograph"
            return photo
        }
        // A timed-out SDK photo can still be rescued from a fresh video frame.
        // During a live scan the frames land in latestScanImage, not
        // latestFrame — the old check looked at latestFrame only, so a Thrift
        // scan whose photo timed out had no fallback even while frames were
        // arriving. `since:` keeps the old rule: the frame must be newer than
        // the photo request.
        if camera?.stream === stream, isRunning,
           let frame = freshSilentFrame(maxAge: 2.0, since: requestedAt) {
            lastCaptureKind = "Glasses video-frame fallback"
            // A timed-out SDK photo can still arrive. Retire its camera before another request.
            stopCamera(status: .standby)
            return frame
        }
        stopCamera(status: .standby)
        return nil
    }

    private func resolvePhoto(_ data: Data?) {
        guard let id = photoToken else { return }
        photoRequest.resolve(data, id: id)
        photoToken = nil
    }

    // MARK: - Flow

    /// SDK ready, glasses registered, camera permission granted? (Granting may open the Meta AI app once)
    /// Concurrent callers share one check: `start()` and the session builder
    /// both call this at once, and two simultaneous `requestPermission`
    /// calls can make one throw a spurious "missing permission" — exactly
    /// the contradiction in the 7:18 PM hardware report (permission read
    /// as granted while the last failure said missing).
    private func ensureAccess() async -> Bool {
        if let pending = accessTask { return await pending.value }
        accessAttempt += 1
        let attempt = accessAttempt
        let task = Task { [weak self] () -> Bool in
            let result = await self?.checkAccess() ?? false
            if self?.accessAttempt == attempt { self?.accessTask = nil }
            return result
        }
        accessTask = task
        return await task.value
    }

    private func checkAccess() async -> Bool {
        guard WearablesSupport.isConfigured else {
            connectionStatus = .error("Meta SDK not available – restart the app")
            return false
        }
        guard wearables.registrationState == .registered else {
            lastCaptureFailure = .notRegistered
            connectionStatus = .error("Glasses not linked yet – tap Connect glasses")
            await register()
            return false
        }
        do {
            let permission = try await wearables.checkPermissionStatus(.camera)
            cameraPermissionLabel = String(describing: permission)
            CameraDiagnostics.shared.log("DAT camera permission=\(permission)")
            if permission != .granted {
                guard try await wearables.requestPermission(.camera) == .granted else {
                    cameraPermissionLabel = "Denied"
                    lastCaptureFailure = .permissionMissing
                    connectionStatus = .error("Camera permission denied – allow it in the Meta AI app")
                    return false
                }
            }
        } catch {
            // The CHECK threw (glasses off/disconnected, or a raced request) —
            // that is not a denial. Record it as its own failure and drop the
            // label, so a stale "Granted" can never sit next to it again.
            lastCaptureFailure = .permissionCheckFailed
            cameraPermissionLabel = "Unknown"
            // The SDK error text is localized (it used to come back in German);
            // show a fixed English message and keep the raw error in diagnostics only.
            print("[Glasses] Camera permission check failed: \(error.localizedDescription)")
            connectionStatus = .error("Camera permission not possible – the glasses are switched off or disconnected")
            return false
        }
        cameraPermissionLabel = "Granted"
        return true
    }

    /// Get the started session – builds it if needed. Concurrent callers (photo and gestures)
    /// wait for the same setup so that two sessions never arise.
    private func startedSession() async -> DeviceSession? {
        // Funnel for every session path (start, streaming, gesture session, retries):
        // never reach the SDK when it never configured (simulator/CI without Meta
        // credentials) — `Wearables.shared` would fatal-error there.
        guard WearablesSupport.isConfigured else { return nil }
        if let session = deviceSession, sessionTask == nil {
            switch session.state {
            case .started:
                // The session is up — any failure recorded before it is stale.
                lastCaptureFailure = nil
                return session
            case .paused:
                connectionStatus = .error(Self.pausedMessage)
                return nil
            default:
                // Stuck or already ended → tear down cleanly and rebuild
                teardown(status: .connecting)
            }
        }
        if let pending = sessionTask { return await pending.value }
        sessionAttempt += 1
        let attempt = sessionAttempt
        let task = Task { [weak self] () -> DeviceSession? in
            let session = await self?.openSession()
            if self?.sessionAttempt == attempt { self?.sessionTask = nil }
            return session
        }
        sessionTask = task
        return await task.value
    }

    /// The paired glasses to run the session on: a connected one first, then a compatible one.
    /// The list can arrive a moment after start-up, so wait briefly for it.
    private func pairedDeviceIdentifier() async -> DeviceIdentifier? {
        let deadline = Date().addingTimeInterval(deviceListTimeout)
        var devices: [Device] = []
        repeat {
            devices = Wearables.shared.devices.compactMap { Wearables.shared.deviceForIdentifier($0) }
            if !devices.isEmpty { break }
            try? await Task.sleep(nanoseconds: pollInterval)
        } while Date() < deadline && !Task.isCancelled
        let rank: (Device) -> Int = { device in
            if device.linkState == .connected { return 0 }
            return device.compatibility() == .compatible ? 1 : 2
        }
        return devices.min { rank($0) < rank($1) }?.identifier
    }

    /// Create and start the session and (with gestures) attach the inputs
    private func openSession() async -> DeviceSession? {
        connectionStatus = .connecting

        // 1. Registration and camera permission
        guard await ensureAccess(), !Task.isCancelled else { return nil }
        let sinceLast = Date().timeIntervalSince(lastTeardown)
        if sinceLast < sessionGap {
            try? await Task.sleep(nanoseconds: UInt64((sessionGap - sinceLast) * 1_000_000_000))
        }
        guard !Task.isCancelled, isArmed else { return nil }

        // Establish audio before opening a Meta session. Keep its category stable thereafter.
        do {
            try AudioSessionManager.shared.configureForVoiceChat()
            if !audioSettled {
                try await Task.sleep(nanoseconds: hfpSettleDelay)
                audioSettled = true
            }
            CameraDiagnostics.shared.log("Audio ready " + AudioSessionManager.shared.diagnosticReport)
        } catch {
            lastCaptureFailure = .unknown("Audio session setup failed.")
            connectionStatus = .error("Audio session setup failed")
            AudioSessionManager.shared.recordError("Camera audio setup", error: error)
            return nil
        }

        // 2. Device session. The Meta AI app may still hold the glasses
        // session for a few seconds after the user leaves it — one delayed
        // retry lets that release land instead of failing outright. Every
        // failure here is recorded as this attempt's failure: it used to
        // leave only `connectionStatus`, so the diagnostics kept showing an
        // older failure and Claude could not tell why the session failed.
        var session: DeviceSession?
        for attempt in 0..<2 {
            guard let identifier = await pairedDeviceIdentifier() else {
                connectionStatus = .error("No paired glasses found. Connect them in the Meta AI app, then \"Connect glasses via Meta AI\".")
                lastCaptureFailure = .sessionFailed("No paired glasses found. Connect them in the Meta AI app, then try again.")
                return nil
            }
            do {
                // Named device, not AutoDeviceSelector: that one fills in asynchronously and is still
                // empty right after the tap, which fails with noEligibleDevice (see Meta's BirdSpotter sample)
                let created = try wearables.createSession(deviceSelector: SpecificDeviceSelector(device: identifier))
                deviceSession = created
                // Subscribe before start() – publishers don't replay anything
                created.statePublisher.listen { [weak self] state in
                    Task { @MainActor [weak self] in self?.handle(sessionState: state, of: created) }
                }.store(in: sessionTokens)
                created.errorPublisher.listen { [weak self] error in
                    Task { @MainActor [weak self] in self?.handle(sessionError: error, of: created) }
                }.store(in: sessionTokens)
                try created.start()
                session = created
                break
            } catch {
                if error == .sessionAlreadyExists, attempt == 0 {
                    // The other app's session is still winding down; drop the
                    // half-built session and try once more after a pause.
                    sessionTokens.clear()
                    deviceSession?.stop()
                    deviceSession = nil
                    CameraDiagnostics.shared.log("Glasses session busy (another app?) – retrying after release delay")
                    try? await Task.sleep(nanoseconds: sessionReleaseDelay)
                    guard !Task.isCancelled, isArmed else { return nil }
                    continue
                }
                lastCaptureFailure = error == .sessionAlreadyExists
                    ? .sessionInUse
                    : .sessionFailed(describe(error))
                connectionStatus = .error(describe(error))
                if deviceSession != nil { teardown(status: .error(describe(error))) }
                await handleUpdateRequirement(error)
                return nil
            }
        }
        guard let session else { return nil }
        guard await waitUntilStarted(session), deviceSession === session else {
            if Task.isCancelled { return nil }
            CameraDiagnostics.shared.log("Device session did not start in time, state=\(session.state)")
            // A reported session error says more than "timed out"
            if lastCaptureFailure == nil {
                lastCaptureFailure = .sessionFailed("The glasses didn't answer in time. Put them on, close the Meta AI app and try again.")
            }
            if deviceSession === session {
                teardown(status: .error("The glasses didn't answer in time – put them on and close the Meta AI app"))
            }
            return nil
        }
        if session.state == .paused {
            // Keep the session: a tap on the touchpad resumes it
            sessionPaused = true
            lastCaptureFailure = .sessionPausedByMeta
            connectionStatus = .error(Self.pausedMessage)
            observeDevice(session.device)
            return nil
        }
        sessionStartedAt = Date()
        observeDevice(session.device)

        // 3. Gestures – independent of the photo, which may already be waiting
        if gesturesEnabled { scheduleInputsAttach(to: session, waitForDevice: true) }
        // A session is up: any failure recorded before it (e.g. a stale
        // "missing permission" from before the grant) is no longer current.
        lastCaptureFailure = nil
        return session
    }

    private func waitUntilStarted(_ session: DeviceSession) async -> Bool {
        let deadline = Date().addingTimeInterval(sessionStartTimeout)
        while Date() < deadline, !Task.isCancelled {
            switch session.state {
            case .started, .paused: return true
            case .stopping, .stopped: return false
            case .idle, .starting: try? await Task.sleep(nanoseconds: pollInterval)
            }
        }
        return false
    }

    private func startStreaming() async {
        connectionStatus = .connecting

        // 1.–2. Registration, permission and session (usually already running for gestures)
        guard let session = await startedSession(), !Task.isCancelled, camera == nil else { return }

        // 3. Camera + stream – a stopped camera is invalid, so add it anew for every photo
        let cam: Camera
        do {
            guard let created = try session.addCamera(config: streamConfig) else {
                failCamera("Glasses camera not available")
                return
            }
            cam = created
        } catch {
            failCamera(describe(error))
            return
        }
        camera = cam
        sessionHadCamera = true
        subscribe(to: cam)

        guard !Task.isCancelled, camera === cam else { return }
        cam.stream.start()
    }

    private func subscribe(to cam: Camera) {
        let stream = cam.stream
        // Ignore old callbacks from an already stopped camera – the camera comes and goes
        stream.statePublisher.listen { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.camera === cam else { return }
                self.handle(state: state)
            }
        }.store(in: streamTokens)

        // `makeUIImage()` only works for uncompressed frames – these are HEVC, so decode them here
        let decoder = VideoFrameDecoder()
        stream.videoFramePublisher.listen { [weak self, gate, scanTap] frame in
            let receivedAt = Date()
            // Conversion off the main thread, only the result goes to the UI
            let image = decoder.decode(frame.sampleBuffer).map { Self.applyOrientationOverride($0) }
            if let image { scanTap.frame(image) }
            // During live scan we consume UIImage directly; skip redundant 1-second JPEG encoding
            let jpeg = scanTap.isActive ? nil : image.flatMap { gate.jpegIfDue($0) }
            Task { @MainActor [weak self] in
                guard let self, self.camera === cam else { return }
                // POV recording reads the same stream the AI sees — one camera
                // session, no competing capture. `frame.sampleBuffer` is the
                // compressed HEVC frame the recorder passes through untouched –
                // also when it could not be decoded for the preview.
                if self.recordingActive {
                    self.onVideoSampleBuffer?(frame.sampleBuffer)
                }
                guard let image else { return }
                self.lastPictureAt = receivedAt
                self.stallRestarts = 0
                self.latestScanImage = image
                self.latestScanImageAt = receivedAt
                if !self.loggedVideoFrameGeometry {
                    self.loggedVideoFrameGeometry = true
                    let pxW = image.cgImage?.width ?? Int(image.size.width)
                    let pxH = image.cgImage?.height ?? Int(image.size.height)
                    let info = "\(pxW)×\(pxH) orient=\(image.imageOrientation.rawValue)"
                    self.measuredFrameGeometry = info
                    CameraDiagnostics.shared.log("DAT video " + info)
                    #if DEBUG
                    print("[Calibration] First DAT video frame: \(info)")
                    #endif
                }
                // Lower screen work: skip live preview updates unless the app is actively in the foreground
                if self.isForeground {
                    self.latestImage = image
                    self.frameCount += 1
                }
                if let jpeg { self.latestFrame = jpeg; self.latestFrameAt = receivedAt }
            }
        }.store(in: streamTokens)

        stream.errorPublisher.listen { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, self.camera === cam else { return }
                self.handle(error: error)
            }
        }.store(in: streamTokens)
    }

    private func subscribeToPhoto(_ cam: Camera, requestID: UUID) {
        photoTokens.clear()
        let stream = cam.stream
        stream.photoDataPublisher.listen { [weak self] photo in
            let data = photo.data
            Task { @MainActor [weak self] in
                guard let self, self.camera === cam, self.photoRequest.id == requestID else { return }
                if !self.loggedPhotoGeometry, let ui = UIImage(data: data) {
                    self.loggedPhotoGeometry = true
                    let pxW = ui.cgImage?.width ?? Int(ui.size.width)
                    let pxH = ui.cgImage?.height ?? Int(ui.size.height)
                    let info = "\(pxW)×\(pxH) orient=\(ui.imageOrientation.rawValue)"
                    if self.measuredFrameGeometry.isEmpty { self.measuredFrameGeometry = info }
                    #if DEBUG
                    print("[Calibration] First DAT photo capture: \(info)")
                    #endif
                }
                if let raw = UIImage(data: data) {
                    let adjusted = Self.applyOrientationOverride(raw)
                    self.photoRequest.resolve(ImageTools.normalizedUp(adjusted).jpegData(compressionQuality: 0.9), id: requestID)
                } else { self.photoRequest.resolve(nil, id: requestID) }
            }
        }.store(in: photoTokens)

    }

    private func handle(state: StreamState) {
        CameraDiagnostics.shared.log("DAT stream=\(state)")
        switch state {
        case .streaming:
            isRunning = true
            connectionStatus = .connected
            if lastCaptureFailure == .sessionPausedByMeta { lastCaptureFailure = nil }
            if scanning { attachMotion() }
            watchForStall()
        case .paused:
            // Tapped the touchpad once → stream paused; don't restart
            isRunning = false
            connectionStatus = .error(Self.pausedMessage)
        case .waitingForDevice, .starting, .stopping:
            connectionStatus = .connecting
        case .stopped:
            isRunning = false
            if isArmed {
                // Ended externally (e.g. temple closed) → tear down the camera, the next photo restarts it
                let status = connectionStatus.isReady || connectionStatus == .connecting ? restingStatus : connectionStatus
                if keepsSession { stopCamera(status: status) } else { teardown(status: status) }
            } else if connectionStatus == .connecting || connectionStatus == .connected {
                connectionStatus = .disconnected
            }
        @unknown default:
            break
        }
    }

    private func handle(error: StreamError) {
        if error == .photoCaptureFailed {
            resolvePhoto(nil)
            return // Stream keeps running
        }
        let message = describe(error)
        CameraDiagnostics.shared.log("DAT stream error=\(error)")
        switch error {
        case .hingesClosed: lastCaptureFailure = .hingesClosed
        case .permissionDenied: lastCaptureFailure = .permissionMissing
        default: lastCaptureFailure = .unknown(message)
        }
        failCamera(message)
    }

    /// The session can stay "started" or end silently after an error – this is the only place that says why
    private func handle(sessionError error: DeviceSessionError, of session: DeviceSession) {
        guard deviceSession === session else { return }
        CameraDiagnostics.shared.log("DAT session error=\(error)")
        let message = describe(error)
        switch error {
        case .deviceNotWorn: lastCaptureFailure = .notWorn
        case .sessionAlreadyExists: lastCaptureFailure = .sessionInUse
        case .notRegistered: lastCaptureFailure = .notRegistered
        default: lastCaptureFailure = .sessionFailed(message)
        }
        if !isRunning { connectionStatus = .error(message) }
    }

    /// The stream can report "streaming" without delivering pictures. Rebuild it then, a limited number of times.
    private func watchForStall() {
        stallWatchdog?.cancel()
        lastPictureAt = Date()
        stallWatchdog = Task { [weak self, stallCheckInterval, stallTimeout] in
            while true {
                try? await Task.sleep(nanoseconds: stallCheckInterval)
                guard !Task.isCancelled, let self, self.isRunning, self.camera != nil else { return }
                guard Date().timeIntervalSince(self.lastPictureAt) > stallTimeout else { continue }
                self.recoverFromStall()
                return
            }
        }
    }

    private func recoverFromStall() {
        stallRestarts += 1
        CameraDiagnostics.shared.log("No pictures for \(Int(stallTimeout)) s although streaming – restart \(stallRestarts)/\(maxStallRestarts)")
        guard stallRestarts <= maxStallRestarts else {
            lastCaptureFailure = .noVideo
            failCamera("The glasses camera sends no pictures – put the glasses in the case briefly, then try again")
            return
        }
        // Rebuild the whole session: a second camera on the same session often stays dead (Meta issue #260)
        let stillNeeded = scanning || recordingActive || captureInProgress
        teardown(status: stillNeeded ? .connecting : .standby)
        if stillNeeded { prepareCapture() }
    }

    /// Camera failed: tear down only it (session stays for gestures) – without gestures, everything
    private func failCamera(_ message: String) {
        if keepsSession {
            stopCamera(status: .error(message))
        } else {
            teardown(status: .error(message))
        }
    }

    /// Release camera and session immediately (e.g. before iOS suspends the app), but stay ready.
    /// Back in the foreground, `restoreGestureSession()` brings the gestures back.
    func releaseCamera() {
        isSuspended = true
        cancelPendingWork()
        guard deviceSession != nil else { return }
        teardown(status: isArmed ? .standby : .disconnected)
    }

    /// Rebuild the gesture session (e.g. when the app comes to the foreground)
    func restoreGestureSession() {
        isSuspended = false
        ensureGestureSession(resetRetries: true)
    }

    private func cancelPendingWork() {
        idleStopTask?.cancel()
        idleStopTask = nil
        startTask?.cancel()
        startTask = nil
        sessionRetryTask?.cancel()
        sessionRetryTask = nil
        sessionTask?.cancel()
        sessionTask = nil
        sessionAttempt += 1
    }

    /// Release only the camera – the session (and with it the gestures) stays open
    private func stopCamera(status: FrameSourceStatus) {
        stallWatchdog?.cancel()
        stallWatchdog = nil
        resolvePhoto(nil)
        photoRequest.cancel()
        photoTokens.clear()
        latestFrameAt = .distantPast
        streamTokens.clear()
        camera?.stop()
        camera = nil
        isRunning = false
        latestFrame = nil
        latestImage = nil
        latestScanImage = nil
        connectionStatus = status
    }

    /// Tear everything down, top to bottom: inputs → camera → session
    private func teardown(status: FrameSourceStatus) {
        if deviceSession != nil { lastTeardown = Date() }
        inputsAttachTask?.cancel()
        inputsAttachTask = nil
        detachInputs(from: deviceSession)
        inputsRetries = 0
        inputsBlocked = false
        detachMotion()
        stopCamera(status: status)
        sessionTokens.clear()
        deviceSession?.stop()
        deviceSession = nil
        sessionHadCamera = false
        sessionPaused = false
    }

    // MARK: - Persistent session for gestures

    /// Set up the session for gestures if none is running (idempotent)
    private func ensureGestureSession(resetRetries: Bool = false) {
        if resetRetries { sessionFailures = 0 }
        guard isArmed, !isSuspended, gesturesEnabled, deviceSession == nil, sessionTask == nil, startTask == nil else { return }
        Task { [weak self] in
            guard let self else { return }
            guard await self.startedSession() != nil else {
                self.scheduleSessionRetry()
                return
            }
            if self.camera == nil, self.startTask == nil { self.connectionStatus = self.restingStatus }
        }
    }

    /// Rebuild an aborted or failed session after a pause – limited so the
    /// app doesn't wrestle endlessly with another app (e.g. Meta AI) over the glasses
    private func scheduleSessionRetry() {
        // Temples closed: don't try – when they open, `apply` rebuilds the session
        guard isArmed, !isSuspended, gesturesEnabled, hingesOpen != false, sessionFailures < maxSessionRetries else { return }
        // Already scheduled (e.g. a startup error reports via the status and the return value) → count only once
        guard sessionRetryTask == nil else { return }
        sessionFailures += 1
        sessionRetryTask = Task { [weak self, sessionRetryDelay] in
            try? await Task.sleep(nanoseconds: sessionRetryDelay)
            guard !Task.isCancelled, let self else { return }
            self.sessionRetryTask = nil
            self.ensureGestureSession()
        }
    }

    private func handle(sessionState state: DeviceSessionState, of session: DeviceSession) {
        guard deviceSession === session else { return } // old session
        switch state {
        case .paused:
            sessionPaused = true
            connectionStatus = .error(Self.pausedMessage)
        case .started:
            guard sessionPaused else { return }
            sessionPaused = false
            if lastCaptureFailure == .sessionPausedByMeta { lastCaptureFailure = nil }
            connectionStatus = isRunning ? .connected : .standby
            if gesturesEnabled, inputs == nil { scheduleInputsAttach(to: session, waitForDevice: true) }
        case .stopped:
            // Ended externally: tap and hold on the touchpad, temples closed, glasses off
            sessionEnded()
        case .idle, .starting, .stopping:
            break
        }
    }

    private func sessionEnded() {
        if Date().timeIntervalSince(sessionStartedAt) > stableSessionDuration { sessionFailures = 0 }
        idleStopTask?.cancel()
        idleStopTask = nil
        startTask?.cancel()
        startTask = nil
        let status: FrameSourceStatus = isArmed
            ? (connectionStatus.isReady || connectionStatus == .connecting ? .standby : connectionStatus)
            : .disconnected
        teardown(status: status)
        scheduleSessionRetry()
    }

    private func gesturesEnabledChanged() {
        if gesturesEnabled {
            ensureGestureSession(resetRetries: true)
            if let session = deviceSession, inputs == nil { scheduleInputsAttach(to: session, waitForDevice: false) }
            return
        }
        inputsAttachTask?.cancel()
        inputsAttachTask = nil
        sessionRetryTask?.cancel()
        sessionRetryTask = nil
        detachInputs(from: deviceSession)
        gestureHint = nil
        // Without gestures as before: session only while the camera runs
        if camera == nil, startTask == nil, deviceSession != nil {
            teardown(status: isArmed ? .standby : .disconnected)
        }
    }

    // MARK: - Gestures (MWDATInputs, experimental)

    /// Attach inputs (again) – after a short pause, when the glasses are really there and no photo
    /// is being transferred. Attached too early, they fail silently once (`deviceDisconnected`).
    private func scheduleInputsAttach(to session: DeviceSession, waitForDevice: Bool) {
        guard gesturesEnabled, !inputsBlocked, inputsAttachTask == nil else { return }
        inputsAttachTask = Task { [weak self, inputsAttachDelay, pollInterval, deviceArrivalTimeout] in
            try? await Task.sleep(nanoseconds: inputsAttachDelay)
            if waitForDevice {
                let deadline = Date().addingTimeInterval(deviceArrivalTimeout)
                while session.device?.linkState != .connected, Date() < deadline, !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: pollInterval)
                }
            }
            // Don't touch anything while a photo is coming over Bluetooth – otherwise it drops out again
            while self?.photoRequest.id != nil, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pollInterval)
            }
            guard !Task.isCancelled, let self else { return }
            self.inputsAttachTask = nil
            guard self.isArmed, self.gesturesEnabled, self.deviceSession === session, session.state == .started else { return }
            self.detachInputs(from: session)
            self.attachInputs(to: session)
        }
    }

    private func attachInputs(to session: DeviceSession) {
        guard inputs == nil else { return }
        let attached: Inputs?
        do {
            attached = try session.addInputs(configuration: inputsConfig)
        } catch {
            print("[Glasses] Gestures not attached: \(error.localizedDescription)")
            retryInputs(on: session)
            return
        }
        guard let attached else {
            // Session is running, but the glasses offer no gestures – a fact, not an error
            gestureHint = "These glasses report no gestures"
            return
        }
        inputs = attached
        inputsLeftInactive = false
        // Subscribe right away – these publishers don't replay anything either
        attached.statePublisher.listen { [weak self] state in
            Task { @MainActor [weak self] in self?.handle(inputsState: state, of: attached) }
        }.store(in: inputsTokens)
        attached.errorPublisher.listen { [weak self] error in
            Task { @MainActor [weak self] in self?.handle(inputsError: error, of: attached) }
        }.store(in: inputsTokens)
        let events = attached.events
        inputsDrain = Task { [weak self] in
            for await event in events {
                self?.handle(inputEvent: event)
            }
            // Stream ended (e.g. after an error) – the capability stays attached, so reattach
            guard !Task.isCancelled, let self, self.inputs === attached, let session = self.deviceSession else { return }
            self.retryInputs(on: session)
        }
    }

    /// Reattach inputs, at most `maxInputsRetries` times in a row (reset as soon as they are active)
    private func retryInputs(on session: DeviceSession) {
        guard !inputsBlocked, inputsAttachTask == nil else { return }
        guard inputsRetries < maxInputsRetries else {
            gestureHint = "Glasses gestures are not responding – switch the glasses off and on"
            return
        }
        inputsRetries += 1
        scheduleInputsAttach(to: session, waitForDevice: false)
    }

    private func detachInputs(from session: DeviceSession?) {
        inputsDrain?.cancel()
        inputsDrain = nil
        inputsTokens.clear()
        if inputs != nil { try? session?.removeInputs() }
        inputs = nil
        inputsLeftInactive = false
        gesturesActive = false
    }

    private func handle(inputsState state: InputsState, of capability: Inputs) {
        guard inputs === capability, let session = deviceSession else { return }
        switch state {
        case .active:
            inputsLeftInactive = true
            inputsRetries = 0
            gesturesActive = true
            gestureHint = nil
        case .activating, .deactivating:
            inputsLeftInactive = true
        case .inactive:
            gesturesActive = false
            // “inactive” is also the initial state – only a relapse counts (e.g. after a photo
            // or an activation that timed out after 10 s)
            guard inputsLeftInactive else { return }
            retryInputs(on: session)
        @unknown default:
            break
        }
    }

    private func handle(inputsError error: InputsError, of capability: Inputs) {
        guard inputs === capability else { return }
        print("[Glasses] Gesture error: \(error.description)")
        switch error {
        case .permissionDenied:
            inputsBlocked = true
            gesturesActive = false
            gestureHint = "Gestures not enabled – is developer mode on in the Meta AI app?"
        case .capabilityUnavailable:
            inputsBlocked = true
            gesturesActive = false
            gestureHint = "These glasses offer no gestures to apps"
        default:
            // Reattaching handles everything else (errors leave the capability attached)
            if let session = deviceSession { retryInputs(on: session) }
        }
    }

    /// Translate a glasses gesture into the app's language. Everything is logged – how the real
    /// glasses split double press and swipe has not yet been measured on hardware.
    private func handle(inputEvent event: InputEvent) {
        print("[Glasses] Gesture: \(event)")
        switch event {
        case .select:
            // Double tap on the touchpad (single tap and hold stay with the system)
            onGesture?(.listen)
        case .capture(let pressType, _, _):
            // Short press only – hold and double press stay unused
            guard pressType == .shortPress else { return }
            onGesture?(.photo)
        case .button:
            // Action button (Oakley Meta Vanguard) like double tap
            onGesture?(.listen)
        case .back:
            onGesture?(.cancel)
        case .nav, .drag:
            // Swipe (otherwise the glasses' volume) – deliberately no action
            break
        @unknown default:
            break
        }
    }

    // MARK: - Device state (name, battery, temples)

    private func observeDevice(_ device: Device?) {
        deviceTokens.clear()
        guard let device else { return }
        hasActiveDevice = true
        glassesName = device.name.isEmpty ? device.nameOrId() : device.name
        deviceModel = Self.modelName(device.deviceType())
        apply(DeviceState(linkState: device.linkState, batteryLevel: device.batteryLevel, hingeState: device.hingeState))
        switch device.compatibility() {
        case .deviceUpdateRequired: updateHint = "Glasses update required: open the Meta AI app and update the firmware."
        case .sdkUpdateRequired: updateHint = "This app version is too old for the glasses firmware – please update RayBan Claude."
        default: updateHint = nil
        }
        device.addDeviceStateListener { [weak self] state in
            Task { @MainActor [weak self] in self?.apply(state) }
        }.store(in: deviceTokens)
    }

    private func apply(_ state: DeviceState) {
        // Temples open again or glasses reconnected → rebuild the gesture session
        let returned = (state.hingeState == .open && hingesOpen == false)
            || (state.linkState == .connected && !hasActiveDevice)
        batteryLevel = state.batteryLevel
        hasActiveDevice = state.linkState == .connected
        switch state.hingeState {
        case .open: hingesOpen = true
        case .closed: hingesOpen = false
        default: hingesOpen = nil
        }
        switch state.donState {
        case .donned: donned = true
        case .doffed: donned = false
        default: donned = nil
        }
        // The camera restarts at the next photo anyway – only the session for gestures comes back
        if returned { ensureGestureSession(resetRetries: true) }
    }

    static func modelName(_ type: DeviceType) -> String {
        switch type {
        case .rayBanMeta: return "Ray-Ban Meta"
        case .rayBanMetaOptics: return "Ray-Ban Meta Optics"
        case .metaRayBanDisplay: return "Meta Ray-Ban Display"
        case .oakleyMetaHSTN: return "Oakley Meta HSTN"
        case .oakleyMetaVanguard: return "Oakley Meta Vanguard"
        case .metaGlasses: return "Meta glasses"
        default: return "Unknown glasses"
        }
    }

    // MARK: - Error texts

    private func handleUpdateRequirement(_ error: DeviceSessionError) async {
        guard error == .datAppOnTheGlassesUpdateRequired else { return }
        // Never touch `Wearables.shared` before the SDK configured (simulator/CI).
        guard WearablesSupport.isConfigured else { return }
        try? await wearables.openDATGlassesAppUpdate()
    }

    private func describe(_ error: RegistrationError) -> String {
        switch error {
        case .metaAINotInstalled: return "Install the Meta AI app first and pair your glasses there."
        case .networkUnavailable: return "No internet connection – connecting the glasses needs it once."
        case .unauthorized, .configurationInvalid:
            return "Meta did not allow this app. Turn on Developer Mode in the Meta AI app – since December 2026 Meta also asks for a verified developer account."
        default: return "Connecting failed – open the Meta AI app once, check that the glasses are connected there, then try again."
        }
    }

    private func describe(_ error: DeviceSessionError) -> String {
        switch error {
        case .deviceNotWorn: return "Put the glasses on – the camera only works while you wear them."
        case .notRegistered: return "Glasses not linked yet – tap Connect glasses."
        case .noEligibleDevice: return "No glasses found. Switch them on, open the temples, connected in the Meta AI app?"
        case .sessionAlreadyExists: return "The glasses are already in use by another app."
        case .thermalCritical, .thermalEmergency: return "Glasses too warm – let them cool down briefly."
        case .batteryCritical: return "Glasses battery almost empty – please charge."
        case .peakPowerShutdown: return "Glasses shut down due to a power spike – wait a moment."
        case .datAppOnTheGlassesUpdateRequired: return "Update needed on the glasses – the Meta AI app will open."
        case .insufficientSDKVersion: return "This app version is too old for the glasses – please update RayBan Claude."
        case .dwaUnavailable, .dwaOutOfStuRange: return "Glasses software reports a problem – open the Meta AI app and update the glasses."
        default: return "Glasses session failed: \(UserFacingError.message(for: error, fallback: "please restart the app"))"
        }
    }

    private func describe(_ error: StreamError) -> String {
        switch error {
        case .deviceNotFound: return "Glasses not found. Switch them on and open the temples."
        case .deviceNotConnected: return "Glasses disconnected – check Bluetooth."
        case .permissionDenied: return "Camera permission missing – allow it in the Meta AI app."
        case .hingesClosed: return "Temples closed – open them to continue."
        case .thermalHot: return "Glasses too warm – stream paused."
        case .batteryLow: return "Glasses battery low – please charge."
        case .peakPowerLimit: return "Power limit reached – wait a moment."
        case .timeout: return "Timed out – try again."
        case .videoStreamingError, .audioStreamingError: return "Video stream interrupted – reconnect."
        case .internalError: return "Internal SDK error – restart the app."
        default: return "Glasses error: \(UserFacingError.message(for: error, fallback: "please try again"))"
        }
    }
}

/// Throttles JPEG generation (thread-safe, runs in the glasses listener).
/// Hands frames and IMU samples from the SDK threads to the scanner's pause detector (nil = not scanning)
final class ScanTap: @unchecked Sendable {
    private let lock = NSLock()
    private var detector: PauseDetector?

    func set(_ detector: PauseDetector?) {
        lock.lock(); defer { lock.unlock() }
        self.detector = detector
    }

    private var current: PauseDetector? {
        lock.lock(); defer { lock.unlock() }
        return detector
    }

    /// A live scan is receiving the frames
    var isActive: Bool { current != nil }

    func frame(_ image: UIImage) { current?.receiveFrame(image) }

    func motion(gyro: SIMD3<Float>?, acceleration: SIMD3<Float>?) {
        current?.receiveMotion(gyro: gyro, acceleration: acceleration)
    }

    func currentRollDegrees() -> Double? {
        current?.currentHeadRollDegrees()
    }
}

final class FrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var frameInterval: TimeInterval = 1.0
    private var jpegQuality: CGFloat = 0.85
    private var lastCapture: Date = .distantPast

    func update(frameInterval: TimeInterval, jpegQuality: CGFloat) {
        lock.lock(); defer { lock.unlock() }
        self.frameInterval = frameInterval
        self.jpegQuality = jpegQuality
    }

    func jpegIfDue(_ image: UIImage) -> Data? {
        lock.lock()
        let now = Date()
        guard now.timeIntervalSince(lastCapture) >= frameInterval else {
            lock.unlock()
            return nil
        }
        lastCapture = now
        let quality = jpegQuality
        lock.unlock()
        return image.jpegData(compressionQuality: quality)
    }
}
