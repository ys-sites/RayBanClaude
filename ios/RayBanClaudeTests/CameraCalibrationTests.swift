import XCTest
import UIKit
@testable import RayBanClaude

final class CameraCalibrationTests: XCTestCase {
    func testAutomaticSourceFollowsConnectionChanges() {
        XCTAssertEqual(FrameSourceType.preferred(glassesConnected: false), .iPhone)
        XCTAssertEqual(FrameSourceType.preferred(glassesConnected: true), .rayBan)
        XCTAssertEqual(FrameSourceType.preferred(glassesConnected: false), .iPhone)
    }
    func testWindowSlidesAtAllEdgesAndCorners() {
        for x: CGFloat in [0, 0.5, 1] {
            for y: CGFloat in [0, 0.5, 1] {
                let result = CameraCalibration.gazeWindowRect(gaze: CGPoint(x: x, y: y), fraction: 0.6)
                XCTAssertEqual(result.rect.width, 0.6, accuracy: 0.00001)
                XCTAssertEqual(result.rect.height, 0.6, accuracy: 0.00001)
                XCTAssertGreaterThanOrEqual(result.rect.minX, 0)
                XCTAssertGreaterThanOrEqual(result.rect.minY, 0)
                XCTAssertLessThanOrEqual(result.rect.maxX, 1)
                XCTAssertLessThanOrEqual(result.rect.maxY, 1)
                XCTAssertEqual(result.rect.minX, min(max(x - 0.3, 0), 0.4), accuracy: 0.00001)
                XCTAssertEqual(result.rect.minY, min(max(y - 0.3, 0), 0.4), accuracy: 0.00001)
            }
        }
    }

    func testVisionOriginConversion() {
        XCTAssertEqual(CameraCalibration.visionPointToTopLeft(CGPoint(x: 0.2, y: 0.8)).y, 0.2, accuracy: 0.00001)
        XCTAssertEqual(CameraCalibration.visionRectToTopLeft(CGRect(x: 0.1, y: 0.7, width: 0.2, height: 0.2)).minY, 0.1, accuracy: 0.00001)
    }

    func testMedianRejectsNoisyOutliers() throws {
        let samples = [(CGPoint(x: 0.52, y: 0.38), 2.0), (CGPoint(x: 0.51, y: 0.37), 1.0), (CGPoint(x: 0.53, y: 0.39), 3.0), (CGPoint(x: 0.1, y: 0.1), -40.0), (CGPoint(x: 0.9, y: 0.9), 40.0)]
        let result = try XCTUnwrap(CameraCalibration.medianCalibration(from: samples))
        XCTAssertEqual(result.gaze, CGPoint(x: 0.52, y: 0.38))
        XCTAssertEqual(result.rollDegrees, 2)
    }

    func testRollSignDeadbandCapAndMissingSample() {
        XCTAssertEqual(CameraCalibration.effectiveRollCorrectionDegrees(headRollDegrees: 10, rollOffsetDegrees: 2, enabled: true), -12)
        XCTAssertEqual(CameraCalibration.effectiveRollCorrectionDegrees(headRollDegrees: -40, rollOffsetDegrees: 0, enabled: true), 25)
        XCTAssertEqual(CameraCalibration.effectiveRollCorrectionDegrees(headRollDegrees: 2, rollOffsetDegrees: 0, enabled: true), 0)
        XCTAssertEqual(CameraCalibration.effectiveRollCorrectionDegrees(headRollDegrees: nil, rollOffsetDegrees: 10, enabled: true), 0)
    }

    @MainActor func testCropRespectsOrientation() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 200, height: 100), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        }
        for orientation: UIImage.Orientation in [.up, .down, .left, .right, .upMirrored, .downMirrored, .leftMirrored, .rightMirrored] {
            let oriented = UIImage(cgImage: try XCTUnwrap(image.cgImage), scale: 1, orientation: orientation)
            let upright = ImageTools.normalizedUp(oriented)
            let crop = ImageTools.cropGaze(oriented, gaze: CGPoint(x: 0, y: 0), fraction: 0.6)
            XCTAssertEqual(crop.imageOrientation, .up)
            XCTAssertEqual(crop.size.width, upright.size.width * 0.6, accuracy: 1)
            XCTAssertEqual(crop.size.height, upright.size.height * 0.6, accuracy: 1)
        }
    }
}
