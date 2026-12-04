import Foundation
import Combine
import CoreGraphics
import UIKit
import simd

// MARK: - Eye-Level Camera Calibration (Prompt 12)

enum GazeTargetMode: String, Codable, Sendable {
    /// ~1 m rack distance (live scanning, single photos, eBay image search)
    case rack
    /// ~35 cm hand distance (tag reading, authenticity, condition close-ups, closet photos)
    case closeUp
}

/// Persisted eye-level gaze calibration for Ray-Ban Meta glasses.
/// All gaze points use normalized 0–1 coordinates with top-left origin.
struct CameraCalibration: Codable, Equatable, Sendable {
    /// Normalized 0–1, top-left origin: where the wearer's eyes look at ~1 m (rack distance)
    var rackGaze: CGPoint
    /// Normalized 0–1, top-left origin: where the wearer's eyes look at ~35 cm (tag / item in hand)
    var closeUpGaze: CGPoint
    /// Fixed camera tilt vs. wearer's head in degrees, measured at calibration
    var rollOffsetDegrees: Double
    /// Size of the vertical gaze window (0.45...0.80, default 0.78 for wide eye-level view without zooming in)
    var cropFraction: CGFloat
    /// Stretch the eye-level crop across 100% of the glasses lens width (trims only floor/lower rack, never zoomed in)
    var wideEyeLevel: Bool
    /// Level the horizon using fresh IMU gravity samples when tilt > 3°
    var rollCorrectionEnabled: Bool
    /// Show the exact last cropped image sent to Claude in Settings → Camera
    var showLastScanCrop: Bool
    var calibratedAt: Date?

    /// True once a real calibration run has completed: `CameraCalibrationController`
    /// sets `calibratedAt` when the QR calibration finishes, and it is persisted
    /// with the calibration. The default (never calibrated) calibration is NOT
    /// verified — chat captures must never claim "eye level ✓" for it.
    var isVerified: Bool { calibratedAt != nil }

    static let cropFractionRange: ClosedRange<CGFloat> = 0.45...0.80
    static let rollDeadbandDegrees: Double = 3.0
    static let maxRollCorrectionDegrees: Double = 25.0
    static let gravityNominal: Double = 9.81
    static let gravityTolerance: Double = 1.5

    static let `default` = CameraCalibration(
        rackGaze: CGPoint(x: 0.52, y: 0.38),
        closeUpGaze: CGPoint(x: 0.56, y: 0.30),
        rollOffsetDegrees: 0,
        cropFraction: 0.78,
        wideEyeLevel: true,
        rollCorrectionEnabled: true,
        showLastScanCrop: false,
        calibratedAt: nil
    )

    init(
        rackGaze: CGPoint,
        closeUpGaze: CGPoint,
        rollOffsetDegrees: Double,
        cropFraction: CGFloat,
        wideEyeLevel: Bool = false,
        rollCorrectionEnabled: Bool = true,
        showLastScanCrop: Bool = false,
        calibratedAt: Date?
    ) {
        self.rackGaze = rackGaze
        self.closeUpGaze = closeUpGaze
        self.rollOffsetDegrees = rollOffsetDegrees
        self.cropFraction = cropFraction
        self.wideEyeLevel = wideEyeLevel
        self.rollCorrectionEnabled = rollCorrectionEnabled
        self.showLastScanCrop = showLastScanCrop
        self.calibratedAt = calibratedAt
    }

    private enum CodingKeys: String, CodingKey {
        case rackGaze, closeUpGaze, rollOffsetDegrees, cropFraction, wideEyeLevel
        case rollCorrectionEnabled, showLastScanCrop, calibratedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CameraCalibration.default
        rackGaze = try c.decodeIfPresent(CGPoint.self, forKey: .rackGaze) ?? d.rackGaze
        closeUpGaze = try c.decodeIfPresent(CGPoint.self, forKey: .closeUpGaze) ?? d.closeUpGaze
        rollOffsetDegrees = try c.decodeIfPresent(Double.self, forKey: .rollOffsetDegrees) ?? d.rollOffsetDegrees
        cropFraction = try c.decodeIfPresent(CGFloat.self, forKey: .cropFraction) ?? d.cropFraction
        wideEyeLevel = try c.decodeIfPresent(Bool.self, forKey: .wideEyeLevel) ?? d.wideEyeLevel
        rollCorrectionEnabled = try c.decodeIfPresent(Bool.self, forKey: .rollCorrectionEnabled) ?? d.rollCorrectionEnabled
        showLastScanCrop = try c.decodeIfPresent(Bool.self, forKey: .showLastScanCrop) ?? d.showLastScanCrop
        calibratedAt = try c.decodeIfPresent(Date.self, forKey: .calibratedAt)
    }

    func gazePoint(for mode: GazeTargetMode) -> CGPoint {
        switch mode {
        case .rack: return rackGaze
        case .closeUp: return closeUpGaze
        }
    }

    // MARK: - Persistence & Thread-Safe Snapshot

    private static let storageKey = "RayBanClaudeCameraCalibrationV1"
    private static let snapshotLock = NSLock()
    private static var cachedSnapshot: CameraCalibration?

    static func load() -> CameraCalibration {
        let loaded = UserDefaults.standard.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(CameraCalibration.self, from: $0) } ?? .default
        updateSnapshot(loaded)
        return loaded
    }

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        Self.updateSnapshot(self)
    }

    static func currentSnapshot() -> CameraCalibration {
        snapshotLock.lock()
        if let cached = cachedSnapshot {
            snapshotLock.unlock()
            return cached
        }
        snapshotLock.unlock()
        return load()
    }

    private static func updateSnapshot(_ value: CameraCalibration) {
        snapshotLock.lock()
        cachedSnapshot = value
        snapshotLock.unlock()
    }

    // MARK: - Pure Calibration & Geometry Math (Unit-Tested)

    /// Computes a normalized top-left window centered on `gaze`, sliding (never shrinking) so it stays
    /// strictly inside `[0, 1] × [0, 1]`. When `fullWidth == true`, stretches horizontally to 100% of the
    /// glasses field of view while framing vertically at eye level (trims only floor/lower rack).
    static func gazeWindowRect(gaze: CGPoint, fraction: CGFloat, fullWidth: Bool = false) -> (rect: CGRect, clampedHard: Bool) {
        let hSize = min(max(fraction, 0.20), 1.0)
        let wSize: CGFloat = fullWidth ? 1.0 : hSize
        let gx = min(max(gaze.x, 0.0), 1.0)
        let gy = min(max(gaze.y, 0.0), 1.0)
        let idealX = fullWidth ? 0.0 : (gx - wSize / 2.0)
        let idealY = gy - hSize / 2.0
        let clampedX = min(max(idealX, 0.0), 1.0 - wSize)
        let clampedY = min(max(idealY, 0.0), 1.0 - hSize)
        let displacement = max(abs(clampedX - idealX), abs(clampedY - idealY))
        return (CGRect(x: clampedX, y: clampedY, width: wSize, height: hSize), displacement > 0.04)
    }

    /// Converts a Vision normalized point (bottom-left origin) to UIKit / top-left normalized coordinates.
    static func visionPointToTopLeft(_ point: CGPoint) -> CGPoint {
        CGPoint(x: min(max(point.x, 0.0), 1.0), y: min(max(1.0 - point.y, 0.0), 1.0))
    }

    /// Converts a Vision normalized rect (bottom-left origin) to UIKit / top-left normalized coordinates.
    static func visionRectToTopLeft(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.origin.x, y: 1.0 - rect.origin.y - rect.size.height, width: rect.size.width, height: rect.size.height)
    }

    /// Computes QR roll angle (degrees) from Vision topLeft & topRight corners (bottom-left origin).
    /// Positive degrees mean the QR code appears tilted clockwise in the image.
    static func qrRollDegrees(visionTopLeft: CGPoint, visionTopRight: CGPoint, imageSize: CGSize = CGSize(width: 1, height: 1)) -> Double {
        let tl = visionPointToTopLeft(visionTopLeft)
        let tr = visionPointToTopLeft(visionTopRight)
        return atan2(Double((tr.y - tl.y) * imageSize.height), Double((tr.x - tl.x) * imageSize.width)) * 180.0 / .pi
    }

    /// Robust median gaze point and roll offset from N calibration samples (e.g. 5 still QR detections).
    static func medianCalibration(from samples: [(center: CGPoint, rollDegrees: Double)]) -> (gaze: CGPoint, rollDegrees: Double)? {
        guard !samples.isEmpty else { return nil }
        let xs = samples.map { Double($0.center.x) }.sorted()
        let ys = samples.map { Double($0.center.y) }.sorted()
        let rolls = samples.map(\.rollDegrees).sorted()
        return (
            gaze: CGPoint(x: median(xs), y: median(ys)),
            rollDegrees: median(rolls)
        )
    }

    private static func median(_ sorted: [Double]) -> Double {
        let count = sorted.count
        guard count > 0 else { return 0 }
        let mid = count / 2
        return count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2.0 : sorted[mid]
    }

    /// Estimates camera head roll (degrees) from low-pass filtered gravity vector in camera frame.
    /// Returns nil if magnitude is not within 9.81 ± 1.5 m/s² (e.g. SDK stripped gravity or motion spike).
    static func rollAngleDegrees(fromGravity gravity: SIMD3<Float>) -> Double? {
        let mag = Double((gravity * gravity).sum().squareRoot())
        guard abs(mag - gravityNominal) <= gravityTolerance else { return nil }
        let mapping = UserDefaults.standard.string(forKey: "JarvisIMURollMapping") ?? "Unverified"
        switch mapping {
        case "X / -Y": return atan2(Double(gravity.x), Double(-gravity.y)) * 180 / .pi
        case "-X / -Y": return atan2(Double(-gravity.x), Double(-gravity.y)) * 180 / .pi
        case "X / -Z": return atan2(Double(gravity.x), Double(-gravity.z)) * 180 / .pi
        case "-X / -Z": return atan2(Double(-gravity.x), Double(-gravity.z)) * 180 / .pi
        default: return nil
        }
    }

    /// Computes counter-rotation angle in degrees (`-(roll + rollOffsetDegrees)`) to level the horizon.
    /// Returns 0 when disabled, unavailable, or total tilt is within the 3° deadband; capped at ±25°.
    static func effectiveRollCorrectionDegrees(
        headRollDegrees: Double?,
        rollOffsetDegrees: Double,
        enabled: Bool
    ) -> Double {
        guard enabled, let headRollDegrees else { return 0 }
        let total = headRollDegrees + rollOffsetDegrees
        guard abs(total) > rollDeadbandDegrees else { return 0 }
        let capped = min(max(total, -maxRollCorrectionDegrees), maxRollCorrectionDegrees)
        return -capped
    }

    /// Prompt guidance injected into cached vision system prompts (Prompt 12 Section 8).
    static let promptGazeHint =
        "The image is cropped to the wearer's gaze; the item nearest the centre is what they are looking at. Left/right are from the wearer's view."
}

/// Result of preparing a glasses frame for eye-level analysis (roll levelling + clamped gaze crop).
struct GazeCropResult {
    let originalOriented: UIImage
    let cropped: UIImage
    /// Normalized 0–1 top-left rect of the gaze window within the rotated frame
    let normalizedBox: CGRect
    /// True when the gaze window hit an edge hard enough to warrant checking calibration
    let wasClampedHard: Bool
    /// Counter-rotation applied in degrees (0 if skipped)
    let rollAppliedDegrees: Double
}

/// Observable store for CameraCalibration and the last scan crop preview (Settings → Camera).
@MainActor
final class CameraCalibrationStore: ObservableObject {
    @Published var calibration: CameraCalibration {
        didSet { calibration.save() }
    }
    @Published private(set) var lastScanFullImage: UIImage?
    @Published private(set) var lastScanCropImage: UIImage?
    @Published private(set) var lastScanGazeBox: CGRect?
    @Published private(set) var lastScanClampedHard: Bool = false

    init() {
        self.calibration = CameraCalibration.load()
    }

    func recordLastScan(full: UIImage, crop: UIImage, gazeBox: CGRect, clampedHard: Bool) {
        lastScanFullImage = full
        lastScanCropImage = crop
        lastScanGazeBox = gazeBox
        lastScanClampedHard = clampedHard
    }

    func resetToDefault() {
        calibration = .default
    }
}
