import CoreMedia
import Foundation
import UIKit
import VideoToolbox

/// Turns the glasses' compressed video (HEVC, `.hvc1`) into pictures.
///
/// The Meta SDK only converts uncompressed (`.raw`) frames with `makeUIImage()`. The app streams
/// `.hvc1`, because that keeps running with the iPhone locked, so every frame must be decoded here –
/// otherwise the live view, the scanners and the silent capture never receive a picture.
///
/// Thread-safe: the SDK does not say which thread delivers the frames. Use a new decoder for every stream.
final class VideoFrameDecoder: @unchecked Sendable {
    private let lock = NSLock()
    private var session: VTDecompressionSession?
    private var format: CMFormatDescription?
    private var needsKeyframe = true
    private var failuresInARow = 0
    /// A few failures can be a transmission glitch; after that the session itself is broken
    private let maxFailures = 3

    deinit { invalidate() }

    /// - Returns: the decoded picture, or nil when this frame can't be shown (still waiting for a
    ///   keyframe, damaged frame). Never an older picture: callers treat every result as fresh.
    func decode(_ sampleBuffer: CMSampleBuffer) -> UIImage? {
        // Uncompressed frame: the pixels are already there
        if let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) { return Self.image(from: pixels) }
        guard let data = CMSampleBufferGetDataBuffer(sampleBuffer),
              let incoming = CMSampleBufferGetFormatDescription(sampleBuffer) else { return nil }

        lock.lock(); defer { lock.unlock() }
        guard let session = readySession(for: incoming) else { return nil }
        if needsKeyframe, !Self.containsKeyframe(data) { return nil }

        // Without flags VideoToolbox decodes synchronously: the handler has run when the call returns
        let output = PixelBox()
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sampleBuffer, flags: [], infoFlagsOut: nil
        ) { frameStatus, _, imageBuffer, _, _ in
            if frameStatus == noErr { output.pixels = imageBuffer }
        }
        guard status == noErr, let pixels = output.pixels else {
            failuresInARow += 1
            if failuresInARow >= maxFailures { invalidate() }
            return nil
        }
        failuresInARow = 0
        needsKeyframe = false
        return Self.image(from: pixels)
    }

    // MARK: Session (call with the lock held)

    private func readySession(for incoming: CMFormatDescription) -> VTDecompressionSession? {
        if let session, let format,
           CMFormatDescriptionEqual(format, otherFormatDescription: incoming)
            || VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: incoming) {
            return session
        }
        invalidate()
        // Software decoding: iOS takes hardware decoders away from apps in the background,
        // and scanning must go on with the iPhone in the pocket
        let decoder = [kVTVideoDecoderSpecification_EnableHardwareAcceleratedVideoDecoder: false] as CFDictionary
        let output = [kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA] as CFDictionary
        var created: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault, formatDescription: incoming, decoderSpecification: decoder,
            imageBufferAttributes: output, outputCallback: nil, decompressionSessionOut: &created)
        guard status == noErr, let created else {
            CameraDiagnostics.shared.log("Video decoder could not start (\(status))")
            return nil
        }
        session = created
        format = incoming
        return created
    }

    private func invalidate() {
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil
        format = nil
        needsKeyframe = true
        failuresInARow = 0
    }

    private static func image(from pixels: CVPixelBuffer) -> UIImage? {
        var cgImage: CGImage?
        VTCreateCGImageFromCVPixelBuffer(pixels, options: nil, imageOut: &cgImage)
        return cgImage.map { UIImage(cgImage: $0) }
    }

    // MARK: Keyframes

    private static func containsKeyframe(_ buffer: CMBlockBuffer) -> Bool {
        let length = CMBlockBufferGetDataLength(buffer)
        guard length > 0 else { return false }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(buffer, atOffset: 0, dataLength: length, destination: &bytes) == noErr
        else { return false }
        return containsKeyframe(bytes)
    }

    /// HEVC data is a row of units, each with a 4-byte big-endian length in front. A picture that can
    /// be decoded on its own has a unit of type 16–21 (BLA, IDR, CRA).
    static func containsKeyframe(_ bytes: [UInt8]) -> Bool {
        let prefix = 4
        var offset = 0
        while offset + prefix < bytes.count {
            let length = bytes[offset..<(offset + prefix)].reduce(0) { $0 << 8 | Int($1) }
            let start = offset + prefix
            guard length > 0, start + length <= bytes.count else { return false }
            let unitType = (bytes[start] >> 1) & 0x3F
            if (16...21).contains(unitType) { return true }
            offset = start + length
        }
        return false
    }

    /// Carries the decoded pixels out of the (synchronous) handler
    private final class PixelBox: @unchecked Sendable {
        var pixels: CVPixelBuffer?
    }
}
