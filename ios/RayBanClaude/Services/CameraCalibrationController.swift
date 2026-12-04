import Foundation
import Combine
import UIKit
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins

// MARK: - Hands-Free 2-Step QR Eye-Level Calibration Controller (Prompt 12 Section 4)

@MainActor
final class CameraCalibrationController: ObservableObject {
    enum Phase: Equatable {
        case idle
        case startingCamera
        case rackDistance(samplesCollected: Int, needed: Int)
        case closeUpDistance(samplesCollected: Int, needed: Int)
        case completed(CameraCalibration)
        case timedOut(String)
        case failed(String)

        var isRunning: Bool {
            switch self {
            case .startingCamera, .rackDistance, .closeUpDistance: return true
            default: return false
            }
        }

        var statusText: String {
            switch self {
            case .idle: return "Ready to calibrate"
            case .startingCamera: return "Starting glasses camera …"
            case .rackDistance(let n, let total): return "Eye-level calibration (\(n)/\(total))"
            case .closeUpDistance(let n, let total): return "Step 2 of 2 — Close-up distance (\(n)/\(total))"
            case .completed: return "Calibrated, sir."
            case .timedOut(let msg): return msg
            case .failed(let msg): return msg
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastDetectedPoint: CGPoint?
    @Published private(set) var isStill = false

    static let qrPayload = "RAYBAN-JARVIS-EYE-LEVEL"
    private let requiredSamples = 5
    private let stepTimeout: TimeInterval = 20.0
    private let pollInterval: UInt64 = 200_000_000 // 5 Hz QR check
    private let stillnessNeeded: TimeInterval = 0.25

    private let detector = PauseDetector()
    private var loopTask: Task<Void, Never>?
    private var rackSamples: [(center: CGPoint, rollDegrees: Double)] = []
    private var closeUpSamples: [(center: CGPoint, rollDegrees: Double)] = []
    private var stepStartedAt = Date()
    private var lastSampleAt = Date.distantPast
    private var lastCapturedFrame: UIImage?
    private var busy = false
    private var lastFrameIdentity: ObjectIdentifier?

    var speakLine: ((String) -> Void)?
    var onFinished: ((CameraCalibration, UIImage?) -> Void)?

    /// Generates a crisp high-contrast QR code UIImage using `CIQRCodeGenerator`.
    static func generateQRImage(size: CGFloat = 280) -> UIImage? {
        let context = CIContext()
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(qrPayload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scale = max(1, size / max(output.extent.width, 1))
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = context.createCGImage(transformed, from: transformed.extent) else { return nil }
        return UIImage(cgImage: cg)
    }

    func start(rayBanManager: RayBanManager, existing: CameraCalibration) {
        stop(rayBanManager: rayBanManager)
        lastFrameIdentity = nil
        lastSampleAt = .distantPast
        rackSamples = []
        closeUpSamples = []
        lastDetectedPoint = nil
        lastCapturedFrame = nil
        detector.reset()
        phase = .startingCamera

        loopTask = Task { [weak self] in
            guard let self else { return }
            try? rayBanManager.start()
            let started = await rayBanManager.beginScanning(detector: self.detector, lowFrameRate: false)
            guard !Task.isCancelled else { return }
            guard started else {
                let msg = "I can't reach the glasses camera right now, sir. Open the temples and try again."
                self.phase = .failed(msg)
                self.speakLine?(msg)
                return
            }

            // Single fast eye-level calibration step (no separate close-up step needed — wide eye-level view applies cleanly)
            self.stepStartedAt = Date()
            self.phase = .rackDistance(samplesCollected: 0, needed: self.requiredSamples)
            self.speakLine?("Hold your phone at arm's length, at eye level, and look straight at the centre of the code, sir.")

            guard await self.collectStep(isRack: true, rayBanManager: rayBanManager) else {
                rayBanManager.endScanning()
                return
            }

            self.stepStartedAt = Date()
            self.phase = .closeUpDistance(samplesCollected: 0, needed: self.requiredSamples)
            self.speakLine?("Now hold it close, as if reading a tag, sir.")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard await self.collectStep(isRack: false, rayBanManager: rayBanManager) else {
                rayBanManager.endScanning()
                return
            }
            rayBanManager.endScanning()
            guard let rackMedian = CameraCalibration.medianCalibration(from: self.rackSamples) else {
                self.phase = .failed("Calibration didn't gather enough steady readings, sir.")
                return
            }

            var updated = existing
            updated.rackGaze = rackMedian.gaze
            // Align close-up gaze directly to the calibrated eye-level gaze (no zoomed-in close-up step needed)
            updated.closeUpGaze = CameraCalibration.medianCalibration(from: self.closeUpSamples)?.gaze ?? existing.closeUpGaze
            // Cap measured fixed camera roll offset to sensible physical range
            updated.rollOffsetDegrees = min(max(rackMedian.rollDegrees, -15.0), 15.0)
            updated.calibratedAt = Date()

            UINotificationFeedbackGenerator().notificationOccurred(.success)
            self.phase = .completed(updated)
            self.speakLine?("Calibrated, sir.")
            self.onFinished?(updated, self.lastCapturedFrame)
        }
    }

    func stop(rayBanManager: RayBanManager) {
        loopTask?.cancel()
        loopTask = nil
        busy = false
        if rayBanManager.scanning {
            rayBanManager.endScanning()
        }
        if phase.isRunning { phase = .idle }
    }

    private func collectStep(isRack: Bool, rayBanManager: RayBanManager) async -> Bool {
        while !Task.isCancelled {
            let elapsed = Date().timeIntervalSince(stepStartedAt)
            if elapsed >= stepTimeout {
                let hint = isRack
                    ? "I can't see the code, sir, bring it a little higher."
                    : "I can't see the close-up code, sir, hold it slightly higher and steadier."
                phase = .timedOut(hint)
                speakLine?(hint)
                return false
            }

            let stillness = detector.stillness()
            isStill = stillness.seconds >= stillnessNeeded

            if !busy, isStill, Date().timeIntervalSince(lastSampleAt) >= 0.30,
               let rawImage = rayBanManager.latestScanImage ?? rayBanManager.latestImage {
                if let cg = rawImage.cgImage {
                    let identity = ObjectIdentifier(cg)
                    if identity == lastFrameIdentity {
                        try? await Task.sleep(nanoseconds: pollInterval)
                        continue
                    }
                    lastFrameIdentity = identity
                }
                busy = true
                let upright = ImageTools.normalizedUp(rawImage)
                let detection = await Task.detached(priority: .userInitiated) {
                    Self.detectQR(in: upright)
                }.value
                busy = false
                guard !Task.isCancelled else { return false }

                if let det = detection {
                    lastSampleAt = Date()
                    lastDetectedPoint = det.center
                    lastCapturedFrame = upright
                    if isRack {
                        rackSamples.append(det)
                        phase = .rackDistance(samplesCollected: rackSamples.count, needed: requiredSamples)
                        if rackSamples.count >= requiredSamples { return true }
                    } else {
                        closeUpSamples.append(det)
                        phase = .closeUpDistance(samplesCollected: closeUpSamples.count, needed: requiredSamples)
                        if closeUpSamples.count >= requiredSamples { return true }
                    }
                }
            }

            try? await Task.sleep(nanoseconds: pollInterval)
        }
        return false
    }

    /// Runs Apple Vision QR detection and converts bottom-left coordinates into normalized top-left coordinates.
    nonisolated static func detectQR(in uprightImage: UIImage) -> (center: CGPoint, rollDegrees: Double)? {
        guard let cg = ImageTools.cgImage(of: uprightImage) else { return nil }
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
        guard (try? handler.perform([request])) != nil,
              let obs = request.results?.first(where: { $0.payloadStringValue == qrPayload }) else { return nil }
        let visionCenter = CGPoint(x: obs.boundingBox.midX, y: obs.boundingBox.midY)
        let topLeftCenter = CameraCalibration.visionPointToTopLeft(visionCenter)
        let roll = CameraCalibration.qrRollDegrees(visionTopLeft: obs.topLeft, visionTopRight: obs.topRight, imageSize: uprightImage.size)
        return (center: topLeftCenter, rollDegrees: roll)
    }
}
