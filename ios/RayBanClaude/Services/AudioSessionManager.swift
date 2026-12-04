import Foundation
import AVFoundation

/// Manages the audio session for speaking and listening.
///
/// Important for Ray-Ban Meta Gen 2: in Standard quality the session is configured only ONCE as
/// `.playAndRecord` + Bluetooth HFP and is not switched constantly afterwards –
/// Meta advises against reconfiguring the AVAudioSession while a glasses session
/// is open (otherwise it results in “Device unavailable”).
///
/// Voice quality (Settings → Language & Voice):
/// - Standard: HFP all the time (glasses mic, narrowband call audio).
/// - High quality, iPhone mic: no HFP at all – the glasses play A2DP (full quality), the iPhone mic listens.
///   Mode `.default` instead of `.spokenAudio`: `.spokenAudio` is meant for the `.playback` category,
///   while `.voiceChat`/`.videoChat` force the HFP call profile. `.default` is the plain mode
///   for `.playAndRecord` that lets the route use A2DP.
/// - High quality while speaking: HFP for listening, switched to the A2DP setup only for playback
///   (`beginPlayback()` / `endPlayback()`), and not while a glasses session is open.
final class AudioSessionManager {
    static let shared = AudioSessionManager()

    /// Standard: call audio (HFP) so the glasses microphone can be used
    private let voiceChatOptions: AVAudioSession.CategoryOptions = [.allowBluetoothHFP]
    /// High quality: no HFP – Bluetooth output via A2DP, microphone from the iPhone
    private let highQualityOptions: AVAudioSession.CategoryOptions = [.defaultToSpeaker, .allowBluetoothA2DP]

    /// Selected in Settings. Read on the main thread.
    private(set) var lastError = "None"
    var microphoneLabel: String { routeLabel(AVAudioSession.sharedInstance().currentRoute.inputs) }
    var speakerLabel: String { routeLabel(AVAudioSession.sharedInstance().currentRoute.outputs) }
    var diagnosticReport: String { "microphone=\(microphoneLabel); speaker=\(speakerLabel); audioError=\(lastError)" }

    private func routeLabel(_ ports: [AVAudioSessionPortDescription]) -> String {
        ports.map { "\($0.portType.rawValue) (\($0.portName))" }.joined(separator: ", ")
    }

    func recordError(_ stage: String, error: Error) {
        lastError = "\(stage) failed (\((error as NSError).domain) \((error as NSError).code))"
        CameraDiagnostics.shared.log(lastError)
    }

    var quality: VoiceQuality = .standard
    /// Right after a switch the Bluetooth route needs a moment before the microphone can start again
    var needsSettleDelay: Bool { Date().timeIntervalSince(lastReconfiguration) < 1.0 }
    /// Experimental mode failed this app session → behave like Standard until the app restarts
    private(set) var whileSpeakingDisabled = false
    /// Set by `RayBanManager`: a glasses session (camera/gestures) is open → never switch to A2DP then
    var glassesSessionOpen = false
    /// The session is currently in the A2DP playback setup (experimental mode)
    private(set) var isInPlaybackSetup = false
    /// Last switch to/from the A2DP setup – glasses errors shortly after it count as caused by it
    private(set) var lastReconfiguration: Date = .distantPast

    private var effectiveQuality: VoiceQuality {
        quality == .highQualityWhileSpeaking && whileSpeakingDisabled ? .standard : quality
    }

    private init() {
        setupNotifications()
    }

    /// Setup for listening (and for playback in Standard / iPhone-mic quality).
    /// Idempotent: changes nothing if already suitable.
    func configureForVoiceChat() throws {
        if effectiveQuality == .highQualityPhoneMic {
            try apply(mode: .default, options: highQualityOptions)
            preferBuiltInMic()
        } else {
            try apply(mode: .voiceChat, options: voiceChatOptions)
            routeToBluetoothMicIfAvailable()
        }
        isInPlaybackSetup = false
    }

    /// Before Claude speaks. Only the experimental mode changes anything here.
    /// - Returns: true if the session was switched to the A2DP setup (the microphone must be released before).
    @discardableResult
    func beginPlayback() throws -> Bool {
        guard effectiveQuality == .highQualityWhileSpeaking, !glassesSessionOpen else {
            try configureForVoiceChat()
            return false
        }
        if !isInPlaybackSetup {
            try apply(mode: .default, options: highQualityOptions)
            isInPlaybackSetup = true
            lastReconfiguration = Date()
            print("[Audio] Switched to high quality (A2DP) for playback")
        }
        return true
    }

    /// After Claude spoke: back to the listening setup (only if the experimental mode switched).
    func endPlayback() {
        guard isInPlaybackSetup else { return }
        do {
            try apply(mode: .voiceChat, options: voiceChatOptions)
            routeToBluetoothMicIfAvailable()
            lastReconfiguration = Date()
            print("[Audio] Back to the listening setup (HFP)")
        } catch {
            print("[Audio] Restoring the listening setup failed: \(error)")
        }
        isInPlaybackSetup = false
    }

    /// The experimental mode caused a problem: use Standard for the rest of this app session.
    func disableWhileSpeaking() {
        whileSpeakingDisabled = true
        endPlayback()
    }

    private func apply(mode: AVAudioSession.Mode, options: AVAudioSession.CategoryOptions) throws {
        let session = AVAudioSession.sharedInstance()
        let alreadyConfigured = session.category == .playAndRecord
            && session.mode == mode
            && session.categoryOptions == options
            // The high-quality setup must not keep HFP from before
            && (options.contains(.allowBluetoothHFP) || !session.categoryOptions.contains(.allowBluetoothHFP))
        if !alreadyConfigured {
            guard !glassesSessionOpen else {
                throw NSError(domain: "JarvisAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Close the glasses session before changing audio quality"])
            }
            try session.setCategory(.playAndRecord, mode: mode, options: options)
        }
        do { try session.setActive(true) }
        catch { recordError("Audio activation", error: error); throw error }
        CameraDiagnostics.shared.log(diagnosticReport)
    }

    /// iPhone-mic quality: the built-in microphone listens, the glasses only play.
    private func preferBuiltInMic() {
        let session = AVAudioSession.sharedInstance()
        guard let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
              session.currentRoute.inputs.first?.uid != mic.uid else { return }
        setPreferred(mic, in: session)
    }

    /// Order for microphone and speaker: Ray-Ban Meta → other Bluetooth headset → iPhone.
    /// With Bluetooth voice connections (HFP), the speaker automatically follows the microphone.
    func routeToBluetoothMicIfAvailable() {
        // iPhone-mic quality / A2DP playback: no Bluetooth microphone on purpose
        guard effectiveQuality != .highQualityPhoneMic, !isInPlaybackSetup else { return }
        let session = AVAudioSession.sharedInstance()
        guard let inputs = session.availableInputs else { return }
        let current = session.currentRoute.inputs.first

        // 1. The glasses always take priority – also over car, AirPods & co.
        if let glasses = inputs.first(where: Self.isMetaGlasses) {
            if current?.uid != glasses.uid { setPreferred(glasses, in: session) }
            return
        }
        // 2. Otherwise another Bluetooth headset, if one is already active or available
        if let current, Self.isBluetooth(current) { return }
        if let headset = inputs.first(where: { $0.portType == .bluetoothHFP }) ?? inputs.first(where: { $0.portType == .bluetoothLE }) {
            setPreferred(headset, in: session)
            return
        }
        print("[Audio] No glasses and no Bluetooth microphone – using the iPhone")
    }

    private func setPreferred(_ input: AVAudioSessionPortDescription, in session: AVAudioSession) {
        do {
            try session.setPreferredInput(input)
            CameraDiagnostics.shared.log("Preferred microphone requested; " + diagnosticReport)
        } catch {
            recordError("Preferred microphone", error: error)
        }
    }

    private static func isBluetooth(_ port: AVAudioSessionPortDescription) -> Bool {
        port.portType == .bluetoothHFP || port.portType == .bluetoothLE
    }

    /// Ray-Ban Meta / Oakley Meta is recognized by the Bluetooth device name
    static func isMetaGlasses(_ port: AVAudioSessionPortDescription) -> Bool {
        guard isBluetooth(port) || port.portType == .bluetoothA2DP else { return false }
        let name = port.portName.lowercased()
        return ["ray-ban", "rayban", "ray ban", "meta", "oakley"].contains { name.contains($0) }
    }

    var isBluetoothInputActive: Bool {
        AVAudioSession.sharedInstance().currentRoute.inputs.contains(where: Self.isBluetooth)
    }

    /// For display: what are the microphone and voice currently routed through?
    var currentRouteLabel: String {
        "Mic: \(microphoneLabel) ? Speaker: \(speakerLabel)"
    }

    func deactivate() {
        guard !glassesSessionOpen else { return }
        do { try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation) }
        catch { recordError("Audio deactivation", error: error) }
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(self, selector: #selector(handleMediaReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification, object: nil
        )
    }

    @objc private func handleMediaReset(notification: Notification) {
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .audioInterruptionBegan, object: nil)
            NotificationCenter.default.post(name: .hardwareMediaReset, object: nil)
            do {
                try self.configureForVoiceChat()
                NotificationCenter.default.post(name: .audioInterruptionEnded, object: nil)
            } catch { self.recordError("Media services recovery", error: error) }
        }
    }

    @objc private func handleRouteChange(notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: raw) else { return }
        // Glasses (back) or route changed externally → take the glasses back
        if reason == .newDeviceAvailable || reason == .oldDeviceUnavailable || reason == .override || reason == .routeConfigurationChange {
            routeToBluetoothMicIfAvailable()
        }
    }

    @objc private func handleInterruption(notification: Notification) {
        guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            NotificationCenter.default.post(name: .audioInterruptionBegan, object: nil)
        case .ended:
            let optionsRaw = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            if AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume) {
                do { try configureForVoiceChat() } catch { recordError("Interruption recovery", error: error); return }
                NotificationCenter.default.post(name: .audioInterruptionEnded, object: nil)
            }
        @unknown default:
            break
        }
    }
}

extension Notification.Name {
    static let hardwareMediaReset = Notification.Name("hardwareMediaReset")
    static let audioInterruptionBegan = Notification.Name("audioInterruptionBegan")
    static let audioInterruptionEnded = Notification.Name("audioInterruptionEnded")
}
