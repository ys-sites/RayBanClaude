import XCTest
@testable import RayBanClaude

final class HardwareRepairTests: XCTestCase {
    func testLegacyConfigSpeaksTypedRepliesByDefault() throws {
        let config = try JSONDecoder().decode(ClaudeConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(config.speakTypedReplies)
        var disabled = config
        disabled.speakTypedReplies = false
        let restored = try JSONDecoder().decode(ClaudeConfig.self, from: JSONEncoder().encode(disabled))
        XCTAssertFalse(restored.speakTypedReplies)
    }

    @MainActor
    func testPhotoATimeoutCannotResolvePhotoB() async {
        let request = PhotoRequest()
        var oldID = UUID()
        let a = await withCheckedContinuation { continuation in
            let id = request.begin(continuation, timeout: 60_000_000_000)
            oldID = id
            request.resolve(Data([1]), id: id)
        }
        XCTAssertEqual(a, Data([1]))
        let b = await withCheckedContinuation { continuation in
            let id = request.begin(continuation, timeout: 60_000_000_000)
            request.resolve(nil, id: oldID)
            XCTAssertEqual(request.id, id)
            request.resolve(Data([2]), id: id)
            request.resolve(nil, id: id)
        }
        XCTAssertEqual(b, Data([2]))
        XCTAssertNil(request.id)
    }

    @MainActor
    func testCaptureCancellationResolvesWaiter() async {
        let request = PhotoRequest()
        let data = await withCheckedContinuation { continuation in
            _ = request.begin(continuation, timeout: 60_000_000_000)
            request.cancel()
            request.cancel()
        }
        XCTAssertNil(data)
    }
}
