import XCTest
import UIKit
@testable import RayBanClaude

/// Simulator tests for the Settings → Usage tracker (session / today / all-time).
/// No network, no glasses, no API key needed – pure bucket math + UserDefaults round-trip.
final class UsageTrackerTests: XCTestCase {

    /// Fresh tracker with all three buckets zeroed (the test host shares UserDefaults
    /// across runs, so every test starts from a known state).
    @MainActor
    private func freshTracker() -> UsageTracker {
        let tracker = UsageTracker()
        tracker.resetSession()
        tracker.resetToday()
        tracker.resetAllTime()
        return tracker
    }

    @MainActor
    private func sampleUsage() -> DirectClaudeClient.Usage {
        DirectClaudeClient.Usage(
            inputTokens: 1_000_000,
            outputTokens: 1_000_000,
            cacheReadTokens: 500_000,
            cacheWriteTokens: 100_000,
            webSearches: 2
        )
    }

    @MainActor
    func testRecordClaudeAccumulatesTokensAndCostInAllThreeBuckets() {
        let tracker = freshTracker()
        // Haiku 5.5: $0.10 in / $0.50 out / $0.01 cache-read / $0.125 cache-write per M tokens, $0.01 per web search
        // 0.10 + 0.50 + 0.005 + 0.0125 + 0.02 = $0.6375
        tracker.recordClaude(sampleUsage(), model: "claude-haiku-5-5", isScan: false)

        for bucket in [tracker.session, tracker.today, tracker.allTime] {
            XCTAssertEqual(bucket.claudeCalls, 1)
            XCTAssertEqual(bucket.inputTokens, 1_000_000)
            XCTAssertEqual(bucket.outputTokens, 1_000_000)
            XCTAssertEqual(bucket.cacheReadTokens, 500_000)
            XCTAssertEqual(bucket.cacheWriteTokens, 100_000)
            XCTAssertEqual(bucket.webSearches, 2)
            XCTAssertEqual(bucket.scans, 0)
            XCTAssertEqual(bucket.costUSD, 0.6375, accuracy: 0.000001)
            XCTAssertEqual(bucket.costCAD, 0.6375 * UsageTracker.Bucket.usdToCAD, accuracy: 0.000001)
        }
    }

    @MainActor
    func testScanCallsCountSeparatelyFromPlainCalls() {
        let tracker = freshTracker()
        tracker.recordClaude(sampleUsage(), model: "claude-haiku-5-5", isScan: true)
        tracker.recordClaude(sampleUsage(), model: "claude-haiku-5-5", isScan: false)

        XCTAssertEqual(tracker.session.claudeCalls, 2)
        XCTAssertEqual(tracker.session.scans, 1)
        XCTAssertEqual(tracker.session.scanCostUSD, 0.6375, accuracy: 0.000001)
        XCTAssertEqual(tracker.session.costUSD, 1.275, accuracy: 0.000001)
    }

    @MainActor
    func testUnknownModelCountsTokensButCostsZero() {
        let tracker = freshTracker()
        tracker.recordClaude(sampleUsage(), model: "claude-unknown-model", isScan: false)

        XCTAssertEqual(tracker.session.claudeCalls, 1)
        XCTAssertEqual(tracker.session.inputTokens, 1_000_000)
        XCTAssertEqual(tracker.session.costUSD, 0, accuracy: 0.000001)
    }

    @MainActor
    func testCacheHitRate() {
        let tracker = freshTracker()
        XCTAssertNil(tracker.session.cacheHitRate)
        tracker.recordClaude(sampleUsage(), model: "claude-haiku-5-5", isScan: false)
        // 500k cache-read / (1M in + 500k read + 100k write) = 500/1600
        XCTAssertEqual(tracker.session.cacheHitRate ?? -1, 500.0 / 1600.0, accuracy: 0.000001)
    }

    @MainActor
    func testPriceLookupAndOnDeviceSkipCounters() {
        let tracker = freshTracker()
        tracker.recordPriceLookup(fromCache: false)
        tracker.recordPriceLookup(fromCache: false)
        tracker.recordPriceLookup(fromCache: true)
        tracker.recordOnDeviceSkip()

        XCTAssertEqual(tracker.session.priceLookups, 2)
        XCTAssertEqual(tracker.session.priceCacheHits, 1)
        XCTAssertEqual(tracker.session.onDeviceSkipped, 1)
        XCTAssertEqual(tracker.today.priceLookups, 2)
        XCTAssertEqual(tracker.allTime.onDeviceSkipped, 1)
    }

    @MainActor
    func testResetSessionKeepsTodayAndAllTime() {
        let tracker = freshTracker()
        tracker.recordClaude(sampleUsage(), model: "claude-haiku-5-5", isScan: false)
        tracker.resetSession()

        XCTAssertEqual(tracker.session.claudeCalls, 0)
        XCTAssertEqual(tracker.session.costUSD, 0, accuracy: 0.000001)
        XCTAssertEqual(tracker.today.claudeCalls, 1)
        XCTAssertEqual(tracker.allTime.claudeCalls, 1)
    }

    @MainActor
    func testResetAllTimeKeepsSessionAndToday() {
        let tracker = freshTracker()
        tracker.recordClaude(sampleUsage(), model: "claude-haiku-5-5", isScan: false)
        tracker.resetAllTime()

        XCTAssertEqual(tracker.allTime.claudeCalls, 0)
        XCTAssertEqual(tracker.allTime.costUSD, 0, accuracy: 0.000001)
        XCTAssertEqual(tracker.session.claudeCalls, 1)
        XCTAssertEqual(tracker.today.claudeCalls, 1)
    }

    @MainActor
    func testScanCostPerHourIsNilWithoutEnoughScanTime() {
        let tracker = freshTracker()
        XCTAssertNil(tracker.session.scanCostPerHourCAD)
    }

    @MainActor
    func testScanTimeAccumulatesBetweenStartAndStop() {
        let tracker = freshTracker()
        tracker.scanStarted()
        Thread.sleep(forTimeInterval: 0.05)
        tracker.scanStopped()
        XCTAssertGreaterThan(tracker.session.scanSeconds, 0)
    }
}
