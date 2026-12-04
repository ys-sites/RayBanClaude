import Foundation
import AVFoundation

/// On-device audio cleanup chain for all spoken output (Kokoro and Apple TTS):
/// 1. Optional pitch shift (Butler voice) via `AVAudioUnitTimePitch`
/// 2. 80 Hz high-pass filter + gentle de-ess (~6.5 kHz & 8.5 kHz) via `AVAudioUnitEQ` inside offline `AVAudioEngine`
/// 3. K-weighted integrated loudness normalization to ~−16 LUFS with soft-knee −1 dBFS true-peak limiting
/// 4. Output as 16-bit mono PCM WAV for playback through `AudioDataPlayer` (preserving Bluetooth HFP/A2DP routing).
enum SpeechAudioChain {
    private static let chunkFrames: AVAudioFrameCount = 4096
    private static let tailSeconds = 0.15
    private static let targetLUFS: Double = -16.0
    private static let minGainDB: Double = -12.0
    private static let maxGainDB: Double = 14.0
    private static let ceilingLinear: Float = 0.89125 // −1.0 dBFS

    /// Runs the full AVAudioEngine cleanup/mastering chain + optional gentle compression + −16 LUFS normalization.
    static func processToWAV(samples: [Float], sampleRate: Double, pitchCents: Float = 0,
                             profile: JarvisVoicePreset.AudioProcessingProfile = .standard) -> Data {
        guard !samples.isEmpty, sampleRate > 0 else { return Data() }
        let eqed = (try? renderThroughEngine(samples: samples, sampleRate: sampleRate,
                                             pitchCents: pitchCents, profile: profile)) ?? samples
        let dynamics = profile.enableGentleCompression
            ? applyGentleCompression(eqed, sampleRate: sampleRate)
            : eqed
        let normalized = normalizeLUFS(dynamics, sampleRate: sampleRate, targetLUFS: profile.targetLUFS)
        return encodeWAV(samples: normalized, sampleRate: Int(sampleRate.rounded()))
    }

    /// Extracts mono Float32 samples from any AVAudioPCMBuffer (Float32 or Int16, mono or multi-channel).
    static func extractMonoFloatSamples(from buffer: AVAudioPCMBuffer) -> [Float] {
        let count = Int(buffer.frameLength)
        guard count > 0 else { return [] }
        let channels = max(1, Int(buffer.format.channelCount))
        if let floatData = buffer.floatChannelData {
            if channels == 1 {
                return Array(UnsafeBufferPointer(start: floatData[0], count: count))
            }
            var mono = [Float](repeating: 0, count: count)
            let inv = 1.0 / Float(channels)
            for i in 0..<count {
                var sum: Float = 0
                for ch in 0..<channels { sum += floatData[ch][i] }
                mono[i] = sum * inv
            }
            return mono
        }
        if let int16Data = buffer.int16ChannelData {
            var mono = [Float](repeating: 0, count: count)
            let scale = 1.0 / (Float(Int16.max) * Float(channels))
            for i in 0..<count {
                var sum: Float = 0
                for ch in 0..<channels { sum += Float(int16Data[ch][i]) }
                mono[i] = sum * scale
            }
            return mono
        }
        if let int32Data = buffer.int32ChannelData {
            var mono = [Float](repeating: 0, count: count)
            let scale = 1.0 / (Float(Int32.max) * Float(channels))
            for i in 0..<count {
                var sum: Float = 0
                for ch in 0..<channels { sum += Float(int32Data[ch][i]) }
                mono[i] = sum * scale
            }
            return mono
        }
        return []
    }

    // MARK: - Offline AVAudioEngine chain (Formant-safe TimePitch + HPF + Editorial EQ + gentle de-ess)

    private static func renderThroughEngine(samples: [Float], sampleRate: Double, pitchCents: Float,
                                            profile: JarvisVoicePreset.AudioProcessingProfile) throws -> [Float] {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
              let inputChannel = input.floatChannelData?[0] else { return samples }
        input.frameLength = AVAudioFrameCount(samples.count)
        for i in samples.indices { inputChannel[i] = samples[i] }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let bandCount = profile.usesEditorialEQ ? 6 : 3
        let eq = AVAudioUnitEQ(numberOfBands: bandCount)

        // Band 0: High-pass at 80 Hz to remove low-frequency rumble and plosive boom
        let highPass = eq.bands[0]
        highPass.filterType = .highPass
        highPass.frequency = profile.highPassHz
        highPass.bandwidth = 0.7
        highPass.bypass = false

        // Band 1: Gentle de-ess around 6.5 kHz to tame sibilance on open-ear glasses speakers
        let deEssPrimary = eq.bands[1]
        deEssPrimary.filterType = .parametric
        deEssPrimary.frequency = profile.deEssPrimaryHz
        deEssPrimary.bandwidth = 0.85
        deEssPrimary.gain = profile.deEssPrimaryGainDB
        deEssPrimary.bypass = false

        // Band 2: Secondary sibilance smoothing around 8.5 kHz
        let deEssUpper = eq.bands[2]
        deEssUpper.filterType = .parametric
        deEssUpper.frequency = profile.deEssUpperHz
        deEssUpper.bandwidth = 1.0
        deEssUpper.gain = profile.deEssUpperGainDB
        deEssUpper.bypass = false

        if profile.usesEditorialEQ {
            // Band 3: Smooth chest presence (medium-low authority without boominess)
            let warmth = eq.bands[3]
            warmth.filterType = .parametric
            warmth.frequency = profile.warmthHz
            warmth.bandwidth = profile.warmthBandwidth
            warmth.gain = profile.warmthGainDB
            warmth.bypass = false

            // Band 4: Gentle mud cleanup for clear open-ear glasses playback
            let mudCut = eq.bands[4]
            mudCut.filterType = .parametric
            mudCut.frequency = profile.mudCutHz
            mudCut.bandwidth = profile.mudCutBandwidth
            mudCut.gain = profile.mudCutGainDB
            mudCut.bypass = false

            // Band 5: Refined British RP articulation presence
            let presence = eq.bands[5]
            presence.filterType = .parametric
            presence.frequency = profile.presenceHz
            presence.bandwidth = profile.presenceBandwidth
            presence.gain = profile.presenceGainDB
            presence.bypass = false
        }

        engine.attach(player)
        engine.attach(eq)

        if pitchCents != 0 {
            let pitch = AVAudioUnitTimePitch()
            pitch.pitch = pitchCents
            // Higher overlap (16.0) preserves formant structure and crisp British consonants
            pitch.overlap = min(max(profile.pitchOverlap, 3.0), 32.0)
            engine.attach(pitch)
            engine.connect(player, to: pitch, format: format)
            engine.connect(pitch, to: eq, format: format)
        } else {
            engine.connect(player, to: eq, format: format)
        }
        engine.connect(eq, to: engine.mainMixerNode, format: format)

        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: chunkFrames)
        try engine.start()
        defer {
            player.stop()
            engine.stop()
        }

        player.scheduleBuffer(input, completionHandler: nil)
        player.play()

        guard let chunk = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunkFrames) else {
            return samples
        }
        let extraTail = pitchCents != 0 ? tailSeconds : 0.04
        let total = AVAudioFramePosition(samples.count) + AVAudioFramePosition(sampleRate * extraTail)
        var output: [Float] = []
        output.reserveCapacity(Int(total))
        while engine.manualRenderingSampleTime < total {
            let remaining = AVAudioFrameCount(total - engine.manualRenderingSampleTime)
            let status = try engine.renderOffline(min(chunkFrames, remaining), to: chunk)
            guard status == .success, let channel = chunk.floatChannelData?[0] else { break }
            output.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(chunk.frameLength)))
        }
        return output.isEmpty ? samples : output
    }

    /// Smooth, transparent vocal glue compression (threshold −18 dB, 1.8:1 ratio, 8 ms attack / 90 ms release)
    /// inspired by ys-sites/video ffmpeg-skill light voice chain. Keeps phrasing even without radio harshness.
    private static func applyGentleCompression(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard !samples.isEmpty, sampleRate > 0 else { return samples }
        let thresholdDB = -18.0
        let ratio = 1.8
        let attackCoeff = exp(-1.0 / max(1.0, sampleRate * 0.008))
        let releaseCoeff = exp(-1.0 / max(1.0, sampleRate * 0.090))
        var envelope = 0.0
        var out = [Float](repeating: 0, count: samples.count)
        let eps = 1e-9

        for i in samples.indices {
            let v = Double(samples[i])
            let mag = abs(v)
            let coeff = mag > envelope ? attackCoeff : releaseCoeff
            envelope = coeff * envelope + (1.0 - coeff) * mag
            let envDB = 20.0 * log10(envelope + eps)
            if envDB > thresholdDB {
                let targetDB = thresholdDB + (envDB - thresholdDB) / ratio
                let gain = pow(10.0, (targetDB - envDB) / 20.0)
                out[i] = Float(v * gain)
            } else {
                out[i] = samples[i]
            }
        }
        return out
    }

    // MARK: - Loudness normalization to −16 LUFS (ITU-R BS.1770 K-weighted active-speech gating)

    private struct Biquad {
        let b0, b1, b2, a1, a2: Double
        var z1 = 0.0
        var z2 = 0.0

        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2
            z2 = b2 * x - a2 * y
            return y
        }

        /// High-shelf filter (+4 dB at 1681 Hz) – ITU-R BS.1770 Stage 1 pre-filter
        static func kShelf(sampleRate: Double) -> Biquad {
            let db = 4.0
            let f0 = 1681.974450955533
            let q = 0.7071752369554196
            let k = tan(.pi * f0 / sampleRate)
            let v0 = pow(10.0, db / 20.0)
            let root2 = 1.0 / q
            let norm = 1.0 / (1.0 + root2 * k + k * k)
            return Biquad(
                b0: (v0 + sqrt(2.0 * v0) * k + k * k) * norm,
                b1: 2.0 * (k * k - v0) * norm,
                b2: (v0 - sqrt(2.0 * v0) * k + k * k) * norm,
                a1: 2.0 * (k * k - 1.0) * norm,
                a2: (1.0 - root2 * k + k * k) * norm
            )
        }

        /// RLB high-pass filter (~38 Hz) – ITU-R BS.1770 Stage 2 weighting
        static func rlbHighPass(sampleRate: Double) -> Biquad {
            let f0 = 38.13547087602444
            let q = 0.5003270373238773
            let k = tan(.pi * f0 / sampleRate)
            let norm = 1.0 / (1.0 + k / q + k * k)
            return Biquad(
                b0: norm,
                b1: -2.0 * norm,
                b2: norm,
                a1: 2.0 * (k * k - 1.0) * norm,
                a2: (1.0 - k / q + k * k) * norm
            )
        }
    }

    private static func normalizeLUFS(_ samples: [Float], sampleRate: Double, targetLUFS: Double) -> [Float] {
        guard !samples.isEmpty else { return samples }
        var shelf = Biquad.kShelf(sampleRate: sampleRate)
        var rlb = Biquad.rlbHighPass(sampleRate: sampleRate)

        let blockLen = max(1, Int(sampleRate * 0.4)) // 400 ms gating blocks
        var blockEnergies: [Double] = []
        var blockSum = 0.0
        var blockCount = 0
        var totalSum = 0.0

        for s in samples {
            let weighted = rlb.process(shelf.process(Double(s)))
            let sq = weighted * weighted
            totalSum += sq
            blockSum += sq
            blockCount += 1
            if blockCount == blockLen {
                blockEnergies.append(blockSum / Double(blockLen))
                blockSum = 0
                blockCount = 0
            }
        }
        if blockCount > 0 && blockEnergies.isEmpty {
            blockEnergies.append(blockSum / Double(blockCount))
        }

        // Absolute gate (−70 LUFS) + relative gate (−10 dB below ungated mean) so pauses don't pull volume up
        let absGate = pow(10.0, (-70.0 + 0.691) / 10.0)
        let activeBlocks = blockEnergies.filter { $0 > absGate }
        let meanSquare: Double
        if !activeBlocks.isEmpty {
            let ungatedMean = activeBlocks.reduce(0, +) / Double(activeBlocks.count)
            let relGate = ungatedMean * 0.1 // −10 dB
            let gated = activeBlocks.filter { $0 > relGate }
            meanSquare = gated.isEmpty ? ungatedMean : (gated.reduce(0, +) / Double(gated.count))
        } else {
            meanSquare = totalSum / Double(samples.count)
        }

        guard meanSquare > 1e-10 else { return samples }
        let measuredLUFS = -0.691 + 10.0 * log10(meanSquare)
        let gainDB = min(max(targetLUFS - measuredLUFS, minGainDB), maxGainDB)
        let gain = Float(pow(10.0, gainDB / 20.0))

        // Apply loudness gain with smooth soft-knee limiting above 0.80 so peaks never exceed −1 dBFS
        let knee: Float = 0.80
        let headroom = ceilingLinear - knee
        return samples.map { sample in
            let scaled = sample * gain
            let mag = abs(scaled)
            guard mag > knee else { return scaled }
            let excess = (mag - knee) / headroom
            let limited = knee + headroom * tanh(excess)
            return scaled >= 0 ? limited : -limited
        }
    }

    // MARK: - 16-bit mono PCM WAV

    static func encodeWAV(samples: [Float], sampleRate: Int) -> Data {
        var data = Data()
        data.reserveCapacity(44 + samples.count * 2)
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let byteCount = UInt32(samples.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + byteCount)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate * 2)); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(byteCount)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            append(Int16((clamped * Float(Int16.max)).rounded()))
        }
        return data
    }
}
