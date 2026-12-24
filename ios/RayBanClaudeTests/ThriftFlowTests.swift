import XCTest
import UIKit
@testable import RayBanClaude

/// "Hey Jarvis, start thrifting" from the spoken command to the spoken find, plus the guided setup.
/// Pure logic only – nothing here needs glasses, a network connection or the Meta SDK.
final class ThriftFlowTests: XCTestCase {

    // MARK: Commands

    func testStartCommandsInNaturalWording() {
        for text in ["start thrifting", "Start thrifting.", "let's go thrifting", "start thrift mode", "start scanning",
                     "please start thrifting now", "start drifting"] {
            XCTAssertEqual(ThriftCommand.parse(text), .start, text)
        }
    }

    func testStopCommands() {
        for text in ["stop thrifting", "stop scanning", "turn thrift mode off", "I'm done thrifting"] {
            XCTAssertEqual(ThriftCommand.parse(text), .stop, text)
        }
    }

    func testQuestionsAndNegationsAreNotCommands() {
        for text in ["should I start thrifting", "don't stop scanning", "what is thrifting", "start the timer",
                     "where can I go thrifting in Montreal"] {
            XCTAssertNil(ThriftCommand.parse(text), text)
        }
    }

    // MARK: Claude's reply

    private let standout = """
    {"hit":false,"confidence":0.4,"brand":"","item":"cable knit sweater","resale":"","style":0.9,"color":"cream",\
    "look":"cream cable knit, lovely texture.","say":""}
    """

    func testStylishPieceWithoutResaleValueIsAStandout() throws {
        let result = try XCTUnwrap(ThriftScanResult.parse(standout))
        XCTAssertFalse(result.hit)
        XCTAssertTrue(result.isStandoutStyle)
        XCTAssertEqual(result.look, "cream cable knit, lovely texture")
    }

    func testDamagedPieceIsNoStandout() throws {
        var result = try XCTUnwrap(ThriftScanResult.parse(standout))
        result.conditionWarning = "Hole at the elbow"
        XCTAssertFalse(result.isStandoutStyle)
    }

    func testReplyWithoutStyleStillParses() throws {
        let result = try XCTUnwrap(ThriftScanResult.parse(#"{"hit":true,"confidence":0.9,"brand":"Carhartt","item":"jacket","resale":"about $70-110","say":"Carhartt jacket"}"#))
        XCTAssertEqual(result.resaleEstimate, 90)
        XCTAssertFalse(result.isStandoutStyle)
    }

    // MARK: Speaking up

    func testFindLeadUsesAddressAndPlural() {
        XCTAssertTrue(FindLead.text(address: "Sir, ", item: "T-shirt", index: 0).hasPrefix("Hey sir, "))
        XCTAssertTrue(FindLead.text(address: "", item: "T-shirt", index: 0).hasPrefix("Hey, "))
        XCTAssertEqual(FindLead.pointer(for: "501 jeans"), "these")
        XCTAssertEqual(FindLead.pointer(for: "leather jacket"), "this")
    }

    func testFindWaitsForAConversationButNotForever() {
        let start = Date()
        var finds = PendingFinds()
        finds.add("jacket", now: start)
        XCTAssertNil(finds.next(othersTalking: true, now: start.addingTimeInterval(2)))
        XCTAssertEqual(finds.next(othersTalking: true, now: start.addingTimeInterval(9)), "jacket")
        XCTAssertNil(finds.next(othersTalking: false, now: start.addingTimeInterval(9)))
    }

    func testOldFindIsNotSpoken() {
        let start = Date()
        var finds = PendingFinds()
        finds.add("jacket", now: start)
        XCTAssertNil(finds.next(othersTalking: false, now: start.addingTimeInterval(60)))
    }

    // MARK: Problems

    func testProblemsFromHTTPStatus() {
        XCTAssertEqual(ScanProblem(status: 401), .badKey)
        XCTAssertEqual(ScanProblem(status: 529), .busy)
        XCTAssertNil(ScanProblem(status: 400))
        let noCredit = Data(#"{"error":{"message":"Your credit balance is too low"}}"#.utf8)
        XCTAssertEqual(ScanProblem(status: ScanProblem.status(400, body: noCredit)), .noCredit)
    }

    func testHiccupsAreReportedOnceAndOnlyWhenTheyLast() {
        var tracker = ScanProblemTracker()
        XCTAssertNil(tracker.failed(.offline))
        XCTAssertNil(tracker.failed(.offline))
        XCTAssertEqual(tracker.failed(.offline), .offline)
        XCTAssertNil(tracker.failed(.offline))
        tracker.succeeded()
        XCTAssertEqual(tracker.failed(.badKey), .badKey)
    }

    // MARK: Glasses video

    func testKeyframeDetection() {
        let parameterSet: [UInt8] = [0, 0, 0, 3, 32 << 1, 1, 0]
        let idr: [UInt8] = [0, 0, 0, 3, 19 << 1, 1, 0]
        let delta: [UInt8] = [0, 0, 0, 3, 1 << 1, 1, 0]
        XCTAssertTrue(VideoFrameDecoder.containsKeyframe(parameterSet + idr))
        XCTAssertFalse(VideoFrameDecoder.containsKeyframe(parameterSet + delta))
        XCTAssertFalse(VideoFrameDecoder.containsKeyframe([0, 0, 0, 200, 38, 1]), "cut off")
        XCTAssertFalse(VideoFrameDecoder.containsKeyframe([UInt8]()))
    }

    // MARK: Guided setup

    func testSetupAsksForOneThingAfterTheOther() {
        var setup = GlassesSetup()
        XCTAssertEqual(setup.next, .claude)
        setup.hasClaudeKey = true
        XCTAssertEqual(setup.next, .microphone)
        setup.micAllowed = true
        XCTAssertEqual(setup.next, .link)
        setup.isLinked = true
        XCTAssertEqual(setup.next, .wear)
        XCTAssertFalse(setup.isOnlyAsleep)
        setup.isConnected = true
        XCTAssertEqual(setup.next, .picture)
        setup.hasSeenPicture = true
        XCTAssertTrue(setup.isReady)
        XCTAssertEqual(setup.doneCount, GlassesSetup.Step.allCases.count)
    }

    func testGlassesInTheirCaseDoNotRestartTheSetup() {
        let setup = GlassesSetup(hasClaudeKey: true, micAllowed: true, isLinked: true, isConnected: false, hasSeenPicture: true)
        XCTAssertTrue(setup.isOnlyAsleep)
    }

    func testKeyCheckOutcomes() {
        XCTAssertEqual(ClaudeKeyCheck.outcome(status: 200), .accepted)
        XCTAssertEqual(ClaudeKeyCheck.outcome(status: 401), .rejected)
        XCTAssertEqual(ClaudeKeyCheck.outcome(status: 529), .unknown)
        XCTAssertFalse(ClaudeConfig.isKeyShaped("sk-ant-"))
    }

    /// The headings silently fall back to the system font if a font file is missing or misnamed
    func testBrandFontsAreBundled() {
        for name in ["Outfit-Medium", "Outfit-SemiBold", "Outfit-Bold"] {
            XCTAssertNotNil(UIFont(name: name, size: 16), name)
        }
    }
}
