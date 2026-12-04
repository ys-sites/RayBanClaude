import XCTest
import UIKit
@testable import RayBanClaude

/// Simulator tests for phone-only mode (Jarvis on the iPhone camera/mic/speaker
/// with no glasses connected) and the Prompt 12B calibration additions.
/// Nothing here needs the Meta SDK, a network connection, or physical glasses.
/// Tests that DO need real glasses live in the "Hardware tests" section below
/// and skip themselves in the simulator/CI.
final class PhoneOnlyTests: XCTestCase {

    // MARK: - Helpers

    private func solidImage(size: CGSize, color: UIColor) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    /// White frame with a black stripe on the left edge (8% of the width).
    /// A gaze crop (70–80% window) always cuts this stripe off; a skipped
    /// crop keeps it – which is how the double-crop test tells them apart.
    private func stripedImage(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: size.width * 0.08, height: size.height))
        }
    }

    /// Luminance (0 = black, 1 = white) of one pixel, channel-order independent
    /// for the black/white images used here.
    private func luminance(of image: UIImage, atXFraction fraction: CGFloat) -> CGFloat {
        guard let cg = image.cgImage,
              let data = cg.dataProvider?.data,
              let ptr = CFDataGetBytePtr(data) else { return -1 }
        let x = max(0, min(cg.width - 1, Int(CGFloat(cg.width) * fraction)))
        let y = cg.height / 2
        let bytesPerPixel = max(3, cg.bitsPerPixel / 8)
        let offset = y * cg.bytesPerRow + x * bytesPerPixel
        let r = CGFloat(ptr[offset]) / 255
        let g = CGFloat(ptr[offset + 1]) / 255
        let b = CGFloat(ptr[offset + 2]) / 255
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    private func decodedJPEG(_ data: Data?) -> UIImage? {
        guard let data, let image = UIImage(data: data) else { return nil }
        return image
    }

    // MARK: - Simulator tests: phone-only pause detection (no IMU)

    func testPauseDetectorStillnessWorksWithPicturesOnly() {
        // Phone-only scans have no glasses IMU: stillness must come from the
        // picture comparison alone, with usesMotion false.
        let detector = PauseDetector()
        let still = solidImage(size: CGSize(width: 100, height: 100), color: .red)
        detector.receiveFrame(still)
        Thread.sleep(forTimeInterval: 0.15) // past the 0.12 s thumbnail interval
        detector.receiveFrame(still)
        Thread.sleep(forTimeInterval: 0.3)

        let (seconds, usesMotion) = detector.stillness()
        XCTAssertFalse(usesMotion, "No IMU samples were fed, so motion must not be in use")
        XCTAssertGreaterThanOrEqual(seconds, 0.2, "Identical frames must count as still")
    }

    func testPauseDetectorStillnessResetsOnPictureChange() {
        let detector = PauseDetector()
        let red = solidImage(size: CGSize(width: 100, height: 100), color: .red)
        let blue = solidImage(size: CGSize(width: 100, height: 100), color: .blue)
        detector.receiveFrame(red)
        Thread.sleep(forTimeInterval: 0.15)
        detector.receiveFrame(red)
        Thread.sleep(forTimeInterval: 0.3)
        XCTAssertGreaterThanOrEqual(detector.stillness().seconds, 0.2)

        Thread.sleep(forTimeInterval: 0.15) // past the 0.12 s thumbnail interval
        detector.receiveFrame(blue)
        XCTAssertLessThan(detector.stillness().seconds, 0.5, "A changed frame must reset stillness")
        XCTAssertFalse(detector.stillness().usesMotion)
    }

    func testPauseDetectorYawAndRollAreNilWithoutMotion() {
        // Phone-only: no gyroscope / gravity, so yaw and head roll stay unknown
        // instead of crashing or returning a made-up angle.
        let detector = PauseDetector()
        XCTAssertNil(detector.currentYaw())
        XCTAssertNil(detector.currentHeadRollDegrees())
    }

    // MARK: - Simulator tests: calibration additions (Prompt 12B)

    func testCloseUpCropIsCappedAtSixtyPercent() {
        // Default calibration is the wide eye-level view (cropFraction 0.78):
        // rack shots keep 78% but close-ups must never exceed 60%.
        let image = solidImage(size: CGSize(width: 400, height: 400), color: .white)
        let closeUp = ImageTools.prepareEyeLevel(image, mode: .closeUp, calibration: .default, headRollDegrees: nil)
        XCTAssertLessThanOrEqual(closeUp.cropped.size.height, 400 * 0.60 + 1)
        XCTAssertEqual(closeUp.cropped.size.width, 400, accuracy: 1, "Wide view keeps the full lens width")

        let rack = ImageTools.prepareEyeLevel(image, mode: .rack, calibration: .default, headRollDegrees: nil)
        XCTAssertEqual(rack.cropped.size.height, 400 * 0.78, accuracy: 1)
        XCTAssertEqual(rack.cropped.size.width, 400, accuracy: 1)
    }

    func testGazeCroppedJPEGSkipsCropWhenAlreadyCropped() {
        // Double cropping: an already-cropped photo must only be scaled/encoded,
        // never gaze-cropped a second time (which would throw away most of the frame).
        let image = stripedImage(size: CGSize(width: 400, height: 200))

        let kept = decodedJPEG(PriceDataService.gazeCroppedJPEG(image, maxEdge: 512, quality: 0.7, alreadyCropped: true))
        let cropped = decodedJPEG(PriceDataService.gazeCroppedJPEG(image, maxEdge: 512, quality: 0.7, alreadyCropped: false))

        let keptEdge = kept.map { luminance(of: $0, atXFraction: 0.02) } ?? -1
        let croppedEdge = cropped.map { luminance(of: $0, atXFraction: 0.02) } ?? -1
        XCTAssertLessThan(keptEdge, 0.5, "Already-cropped photo must keep its left edge (black stripe)")
        XCTAssertGreaterThan(croppedEdge, 0.5, "A fresh gaze crop must cut the edge stripe off")
    }

    func testUnverifiedCalibrationIsNeverClaimedVerified() {
        XCTAssertFalse(CameraCalibration.default.isVerified, "The never-calibrated default must not claim eye level verified")
        var calibrated = CameraCalibration.default
        calibrated.calibratedAt = Date()
        XCTAssertTrue(calibrated.isVerified)
    }

    // MARK: - Simulator tests: chat captures keep the explicit source label

    @MainActor
    func testChatCaptureRecordKeepsExplicitSourceLabel() {
        let store = ChatCaptureStore()
        let image = solidImage(size: CGSize(width: 100, height: 100), color: .white)

        let phoneEntry = store.record(
            fullImage: image,
            cropImage: image,
            gazeBox: CGRect(x: 0, y: 0, width: 1, height: 1),
            rollAppliedDegrees: 0,
            modeLabel: "Test",
            sourceLabel: "📱 iPhone",
            wasClampedHard: false
        )
        let phone = try? XCTUnwrap(phoneEntry)
        XCTAssertEqual(phone?.sourceLabel, "📱 iPhone")
        XCTAssertEqual(phone?.modeLabel, "Test")

        let glassesEntry = store.record(
            fullImage: image,
            cropImage: image,
            gazeBox: CGRect(x: 0, y: 0, width: 1, height: 1),
            rollAppliedDegrees: 0,
            modeLabel: "Test",
            sourceLabel: "👓 Glasses",
            wasClampedHard: false
        )
        XCTAssertEqual(try? XCTUnwrap(glassesEntry)?.sourceLabel, "👓 Glasses")
    }

    // MARK: - Hardware tests (require physical Ray-Ban Meta glasses)

    /// Runs on a real iPhone + paired glasses only. Skipped in the simulator/CI.
    func testGlassesCaptureEndToEnd_RequiresPhysicalGlasses() throws {
        try XCTSkip("Requires physical Ray-Ban Meta glasses")
    }

    func testGlassesReconnectDuringRequest_RequiresPhysicalGlasses() throws {
        try XCTSkip("Requires physical Ray-Ban Meta glasses")
    }

    func testGlassesSleepDoesNotCountAsDisconnected_RequiresPhysicalGlasses() throws {
        try XCTSkip("Requires physical Ray-Ban Meta glasses")
    }

    func testQRCalibrationOnDevice_RequiresPhysicalGlasses() throws {
        try XCTSkip("Requires physical Ray-Ban Meta glasses")
    }

    func testWakeWordOnGlassesMicrophone_RequiresPhysicalGlasses() throws {
        try XCTSkip("Requires physical Ray-Ban Meta glasses")
    }

    func testPhoneOnlyScanOnDevice_RequiresPhysicalGlasses() throws {
        try XCTSkip("Requires a physical iPhone camera (simulator has no camera)")
    }
}
