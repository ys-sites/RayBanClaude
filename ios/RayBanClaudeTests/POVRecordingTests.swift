import XCTest
import AVFoundation
@testable import RayBanClaude

// MARK: - POV recording tests (simulator-safe)
//
// Everything here runs without glasses and without a microphone: command
// parsing, WAV decoding, metadata round-trip, mic-source mapping and the
// manager's state machine (start/pause/resume/stop with no frames attached —
// stop with no video returns nil, nothing is written to disk).
//
// Hardware tests that XCTSkip in CI (need real Ray-Ban Meta Gen 2 glasses):
//  1. Record while talking to JARVIS — video + mic + Kokoro voice land in one
//     MP4 with matching lip sync.
//  2. Voice commands end-to-end (start/stop/pause/resume/save/duration) with
//     no Claude API request made for any of them.
//  3. Mic fallback: switch the picker to iPhone mic mid-conversation and
//     confirm the recording metadata names it.
//  4. Route change / interruption: take a phone call mid-recording, confirm
//     the file is not corrupted and the mic track has silence, not a jump.
//  5. Glasses disconnect mid-recording: recording auto-pauses, resume is
//     refused while the glasses are still off, works after reconnect.
//  6. Lock the iPhone / background the app mid-recording: recording finalizes
//     and the partial video is saved and playable.
//  7. Export to Photos and Share produce a playable MP4.

@MainActor
final class POVRecordingTests: XCTestCase {

    // MARK: - Voice commands

    func testCommandParsing() {
        XCTAssertEqual(RecordingCommand.parse(text: "Jarvis, start recording"), .start)
        XCTAssertEqual(RecordingCommand.parse(text: "start recording"), .start)
        XCTAssertEqual(RecordingCommand.parse(text: "START RECORDING"), .start)
        XCTAssertEqual(RecordingCommand.parse(text: "Jarvis, stop recording"), .stop)
        XCTAssertEqual(RecordingCommand.parse(text: "Jarvis, pause recording"), .pause)
        XCTAssertEqual(RecordingCommand.parse(text: "Jarvis, resume recording"), .resume)
        XCTAssertEqual(RecordingCommand.parse(text: "Jarvis, save the video"), .save)
        XCTAssertEqual(RecordingCommand.parse(text: "save the recording"), .save)
        XCTAssertEqual(RecordingCommand.parse(text: "Jarvis, how long have we been recording?"), .duration)
        XCTAssertEqual(RecordingCommand.parse(text: "how long are we recording"), .duration)
    }

    func testCommandParsingRejectsOrdinarySpeech() {
        XCTAssertNil(RecordingCommand.parse(text: "What am I looking at?"))
        XCTAssertNil(RecordingCommand.parse(text: "Start the car"))
        XCTAssertNil(RecordingCommand.parse(text: "I'm recording a video later"))
        XCTAssertNil(RecordingCommand.parse(text: "How long have we been walking?"))
        XCTAssertNil(RecordingCommand.parse(text: ""))
    }

    // MARK: - WAV decoding (Kokoro / Apple TTS output)

    func testWAVRoundTrip() {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.0, -1.0, 0.25, -0.25]
        let wav = SpeechAudioChain.encodeWAV(samples: samples, sampleRate: 24_000)
        XCTAssertGreaterThan(wav.count, 44)
        guard let decoded = POVRecordingWriter.parseWAV(wav) else {
            XCTFail("parseWAV failed on a WAV this app produced")
            return
        }
        XCTAssertEqual(decoded.sampleRate, 24_000)
        XCTAssertEqual(decoded.samples.count, samples.count)
        for (index, sample) in samples.enumerated() {
            XCTAssertEqual(decoded.samples[index], sample, accuracy: 0.001)
        }
    }

    func testDecodeVoiceAudioAcceptsWAV() {
        let samples = [Float](repeating: 0.25, count: 2_400)
        let wav = SpeechAudioChain.encodeWAV(samples: samples, sampleRate: 24_000)
        let decoded = POVRecordingWriter.decodeVoiceAudio(wav)
        XCTAssertNotNil(decoded)
        XCTAssertEqual(decoded?.samples.count, 2_400)
        XCTAssertEqual(decoded?.sampleRate, 24_000)
    }

    func testDecodeVoiceAudioRejectsGarbage() {
        XCTAssertNil(POVRecordingWriter.decodeVoiceAudio(Data([1, 2, 3, 4])))
        XCTAssertNil(POVRecordingWriter.decodeVoiceAudio(Data()))
    }

    // MARK: - Metadata

    func testRecordingMetadataRoundTrip() throws {
        let recording = POVRecording(
            id: UUID(), fileName: "test.mp4", startedAt: Date(timeIntervalSince1970: 1_700_000_000),
            duration: 83, videoSource: "Glasses", micLabel: "Glasses mic",
            jarvisIncluded: true, fileSize: 12_345_678, wasInterrupted: true,
            interruptionNote: "Glasses disconnected")
        let data = try JSONEncoder().encode(recording)
        let decoded = try JSONDecoder().decode(POVRecording.self, from: data)
        XCTAssertEqual(decoded, recording)
        XCTAssertEqual(decoded.durationLabel, "01:23")
        XCTAssertEqual(decoded.sizeLabel, "12.3 MB")
    }

    func testDurationFormatting() {
        XCTAssertEqual(POVRecordingManager.formatDuration(5), "00:05")
        XCTAssertEqual(POVRecordingManager.formatDuration(83), "01:23")
        XCTAssertEqual(POVRecordingManager.formatDuration(3_661), "1:01:01")
    }

    // MARK: - Mic source mapping

    func testMicSourceMapping() {
        XCTAssertNil(POVMicSource.automatic.voiceQuality)
        XCTAssertEqual(POVMicSource.glasses.voiceQuality, .standard)
        XCTAssertEqual(POVMicSource.iPhone.voiceQuality, .highQualityPhoneMic)
    }

    func testQualitySizes() {
        XCTAssertEqual(POVQuality.high.iPhoneSize.width, 1920)
        XCTAssertEqual(POVQuality.high.iPhoneSize.height, 1080)
        XCTAssertEqual(POVQuality.medium.iPhoneSize.width, 1280)
        XCTAssertEqual(POVQuality.medium.iPhoneSize.height, 720)
        XCTAssertEqual(POVQuality.low.iPhoneSize.width, 854)
        XCTAssertEqual(POVQuality.low.iPhoneSize.height, 480)
    }

    // MARK: - Manager state machine (no frames, no files)

    func testStartPauseResumeStopWithNoFrames() async {
        let recorder = POVRecordingManager()
        XCTAssertEqual(recorder.state, .idle)
        recorder.start(videoSource: .iPhone, micLabel: "iPhone mic")
        XCTAssertEqual(recorder.state, .recording)
        recorder.pause()
        XCTAssertEqual(recorder.state, .paused)
        recorder.resume()
        XCTAssertEqual(recorder.state, .recording)
        // No video frames ever arrived, so there is nothing to save.
        let saved = await recorder.stop()
        XCTAssertNil(saved)
        XCTAssertEqual(recorder.state, .idle)
    }

    func testStopWhenIdleReturnsNil() async {
        let recorder = POVRecordingManager()
        let result = await recorder.stop()
        XCTAssertNil(result)
        XCTAssertEqual(recorder.state, .idle)
    }

    func testPauseWhenIdleIsNoop() async {
        let recorder = POVRecordingManager()
        recorder.pause()
        XCTAssertEqual(recorder.state, .idle)
    }

    func testElapsedSpoken() async {
        let recorder = POVRecordingManager()
        recorder.start(videoSource: .iPhone, micLabel: "iPhone mic")
        // Immediately after start the spoken elapsed time is ~0 seconds.
        XCTAssertTrue(recorder.elapsedSpoken.contains("second"))
        _ = await recorder.stop()
    }
}
