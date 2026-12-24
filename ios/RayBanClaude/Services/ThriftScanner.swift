import Foundation
import UIKit

// MARK: - Tiny grayscale thumbnails (pause detection, same-item check, darkness and blur)

struct GrayThumbnail: Sendable {
    let side: Int
    let pixels: [UInt8]

    static let compareSide = 32
    static let sharpnessSide = 64

    init?(_ image: UIImage, side: Int) {
        guard let cgImage = ImageTools.cgImage(of: image) else { return nil }
        var buffer = [UInt8](repeating: 0, count: side * side)
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .low
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return nil }
        self.side = side
        pixels = buffer
    }

    /// Average brightness 0–255
    var brightness: Double {
        Double(pixels.reduce(0) { $0 + Int($1) }) / Double(max(pixels.count, 1))
    }

    /// Mean absolute difference 0–255 to another thumbnail of the same size (255 if not comparable)
    func difference(to other: GrayThumbnail) -> Double {
        guard other.side == side, other.pixels.count == pixels.count, !pixels.isEmpty else { return 255 }
        var total = 0
        for index in pixels.indices {
            total += abs(Int(pixels[index]) - Int(other.pixels[index]))
        }
        return Double(total) / Double(pixels.count)
    }

    /// Variance of the Laplacian – low values mean a blurry image
    var sharpness: Double {
        guard side > 2 else { return 0 }
        var values: [Double] = []
        values.reserveCapacity((side - 2) * (side - 2))
        for y in 1..<(side - 1) {
            for x in 1..<(side - 1) {
                let center = Int(pixels[y * side + x])
                let sum = Int(pixels[(y - 1) * side + x]) + Int(pixels[(y + 1) * side + x])
                    + Int(pixels[y * side + x - 1]) + Int(pixels[y * side + x + 1])
                values.append(Double(sum - 4 * center))
            }
        }
        let mean = values.reduce(0, +) / Double(values.count)
        return values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(values.count)
    }
}

/// Rolling 20-second thumbnail deduplicator: skips near-duplicate frames for at least 20 seconds
/// per item (not just the single last frame) so looking away and back at the same rack stays free.
struct RecentFrameMemory {
    private struct Entry {
        let thumb: GrayThumbnail
        let uptime: TimeInterval
    }

    private var entries: [Entry] = []
    private let window: TimeInterval
    private let maxEntries: Int

    init(window: TimeInterval = 20.0, maxEntries: Int = 24) {
        self.window = window
        self.maxEntries = maxEntries
    }

    mutating func reset() { entries.removeAll() }

    mutating func containsSimilar(to thumb: GrayThumbnail, threshold: Double, now: TimeInterval) -> Bool {
        prune(now: now)
        return entries.contains { thumb.difference(to: $0.thumb) < threshold }
    }

    mutating func record(_ thumb: GrayThumbnail, now: TimeInterval) {
        prune(now: now)
        entries.append(Entry(thumb: thumb, uptime: now))
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
    }

    private mutating func prune(now: TimeInterval) {
        entries.removeAll { now - $0.uptime > window }
    }
}

/// Rolling sharpness tracker: compares the current frame's sharpness against recent frames so
/// autofocus hunting or momentary blur right after stopping is skipped for a crisper frame.
struct SharpnessWindow {
    private var history: [Double] = []
    private let maxSamples = 6
    private let relativeFactor = 0.75

    mutating func reset() { history.removeAll() }

    mutating func recordAndCheck(_ sharpness: Double, floor: Double) -> Bool {
        history.append(sharpness)
        if history.count > maxSamples { history.removeFirst() }
        guard sharpness >= floor else { return false }
        guard history.count >= 2, let peak = history.max(), peak > 0 else { return true }
        return sharpness >= peak * relativeFactor
    }
}

// MARK: - Pause detection

/// "The user stopped on something": the head is still (glasses IMU) or, without IMU data,
/// the camera picture is still. Fed from the SDK threads, read on the main thread – hence a lock.
final class PauseDetector: @unchecked Sendable {
    private let lock = NSLock()
    private var lastHeadMovement: TimeInterval = 0
    private var lastMotionSample: TimeInterval = 0
    /// Integrated head yaw angle (radians) from glasses gyroscope – used by "Guide me, Jarvis"
    private var yawRadians: Double = 0
    private var lastPictureMovement: TimeInterval = 0
    private var lastThumbnailAt: TimeInterval = 0
    private var previous: GrayThumbnail?

    /// Rotation above this (rad/s) counts as moving the head
    private let gyroThreshold: Float = 0.35
    /// Change of acceleration between two samples (m/s²) above this counts as walking.
    /// A change, not the distance to gravity – that works whether or not the SDK removes gravity.
    private let accelerationThreshold: Float = 1.5
    private var previousAcceleration: SIMD3<Float>?
    /// Low-pass filtered gravity vector (α = 0.10) for IMU horizon roll correction (Prompt 12 Section 3)
    private var filteredGravity: SIMD3<Float>?
    private var lastGravitySample: TimeInterval = 0
    private var debugAccelLogCount = 0
    private let gravityAlpha: Float = 0.10
    private let gravityFreshWindow: TimeInterval = 0.5
    /// Picture change above this (0–255 mean difference of 32×32 thumbnails) counts as moving
    private let pictureThreshold: Double = 9
    /// IMU counts as live if a sample arrived this recently
    private let motionLiveWindow: TimeInterval = 1.0
    /// Picture frames count as fresh within this window (supports 2 fps battery-saving stream)
    private let pictureFreshWindow: TimeInterval = 1.6
    /// Thumbnails are not needed more often than this
    private let thumbnailInterval: TimeInterval = 0.12

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        let t = now
        lastHeadMovement = t
        lastPictureMovement = t
        lastMotionSample = 0
        yawRadians = 0
        lastThumbnailAt = 0
        previous = nil
        previousAcceleration = nil
        filteredGravity = nil
        lastGravitySample = 0
    }

    /// Glasses IMU sample (gyroscope in rad/s, accelerometer in m/s²)
    func receiveMotion(gyro: SIMD3<Float>?, acceleration: SIMD3<Float>?) {
        guard gyro != nil || acceleration != nil else { return }
        let t = now
        lock.lock(); defer { lock.unlock() }
        let dt = lastMotionSample > 0 ? min(max(t - lastMotionSample, 0), 0.25) : 0
        var moving = false
        if let gyro {
            if (gyro * gyro).sum().squareRoot() > gyroThreshold { moving = true }
            if dt > 0 { yawRadians += Double(gyro.y) * dt }
        }
        if let acceleration {
            if let previousAcceleration {
                let change = acceleration - previousAcceleration
                if (change * change).sum().squareRoot() > accelerationThreshold { moving = true }
            }
            previousAcceleration = acceleration
            if let g = filteredGravity {
                filteredGravity = g * (1.0 - gravityAlpha) + acceleration * gravityAlpha
            } else {
                filteredGravity = acceleration
            }
            lastGravitySample = t
            if debugAccelLogCount < 30 {
                CameraDiagnostics.shared.log("IMU acceleration x=\(acceleration.x) y=\(acceleration.y) z=\(acceleration.z)")
            }
            #if DEBUG
            if debugAccelLogCount < 3 {
                debugAccelLogCount += 1
                let mag = (acceleration * acceleration).sum().squareRoot()
                print(String(format: "[Calibration] IMU accel #%d: (x=%.2f, y=%.2f, z=%.2f) |a|=%.2f m/s²",
                             debugAccelLogCount, acceleration.x, acceleration.y, acceleration.z, mag))
            }
            #endif
        }
        lastMotionSample = t
        if moving { lastHeadMovement = t }
    }

    /// Video frame from the glasses (called on the SDK thread)
    func receiveFrame(_ image: UIImage) {
        let t = now
        lock.lock()
        let due = t - lastThumbnailAt >= thumbnailInterval
        if due { lastThumbnailAt = t }
        lock.unlock()
        guard due, let thumbnail = GrayThumbnail(image, side: GrayThumbnail.compareSide) else { return }
        lock.lock(); defer { lock.unlock() }
        if let previous, thumbnail.difference(to: previous) > pictureThreshold {
            lastPictureMovement = t
        } else if previous == nil {
            lastPictureMovement = t
        }
        previous = thumbnail
    }

    /// How long the user has been pausing, and whether the IMU decided it
    func stillness() -> (seconds: TimeInterval, usesMotion: Bool) {
        lock.lock(); defer { lock.unlock() }
        let t = now
        let usesMotion = lastMotionSample > 0 && t - lastMotionSample < motionLiveWindow
        let headStill = usesMotion ? t - lastHeadMovement : 0
        // Without fresh thumbnails the picture says nothing (1.6 s accommodates 2 fps low-power streaming)
        let pictureFresh = lastThumbnailAt > 0 && t - lastThumbnailAt < pictureFreshWindow
        let pictureStill = pictureFresh ? t - lastPictureMovement : 0
        // Either signal is enough: the IMU reacts faster, the picture covers IMU values the
        // thresholds misjudge (the SDK does not document their units)
        return (max(headStill, pictureStill), usesMotion)
    }

    /// Approximate head yaw direction in radians if IMU motion samples arrived recently; nil otherwise.
    func currentYaw() -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard lastMotionSample > 0, now - lastMotionSample < 5.0 else { return nil }
        return yawRadians
    }

    /// Head roll angle (degrees) from low-pass filtered gravity when fresh (< 0.5 s) and gravity is present
    /// (9.81 ± 1.5 m/s²). Returns nil silently if the SDK strips gravity or IMU is stale.
    func currentHeadRollDegrees() -> Double? {
        lock.lock(); defer { lock.unlock() }
        guard lastGravitySample > 0, now - lastGravitySample < gravityFreshWindow,
              let g = filteredGravity else { return nil }
        return CameraCalibration.rollAngleDegrees(fromGravity: g)
    }
}

// MARK: - Voice commands

/// Spoken Thrift commands. Only short utterances count, so a longer question that happens to
/// contain the words ("should I start scanning the left rack first?") still goes to Claude.
enum ThriftCommand: Equatable {
    case start, stop, goodCall, badCall, saveThat, boughtIt, priceCheck

    private static let maxWords = 6
    /// Polite words around a command – they don't count towards its length
    private static let fillers: Set<String> = ["i", "m", "im", "re", "time", "hey", "jarvis", "claude", "please", "sir", "okay", "ok", "can", "could",
                                               "you", "we", "lets", "let", "s", "us", "now", "for", "me", "the", "my", "a", "mode", "just"]
    /// "drifting" is how the speech recognizer often hears "thrifting"
    private static let thriftWords: Set<String> = ["thrift", "thrifts", "thrifting", "thrifted", "thrifty", "drifting", "scan", "scanning"]
    private static let startWords: Set<String> = ["start", "begin", "go", "on", "resume", "continue", "restart"]
    private static let stopWords: Set<String> = ["stop", "end", "exit", "off", "finish", "finished", "done", "quit", "pause", "cancel"]
    /// A question or a negation is not a command ("should I start thrifting?", "don't stop scanning")
    private static let notACommand: Set<String> = ["should", "what", "when", "where", "why", "how", "which", "who", "did", "does",
                                                   "is", "are", "was", "if", "don", "dont", "not", "never", "t"]

    /// Start/stop in any natural wording: "start thrifting", "let's go thrifting", "turn thrift mode off".
    /// Everything apart from fillers must belong to the command, so other sentences still go to Claude.
    private static func parseStartStop(_ words: [String]) -> ThriftCommand? {
        guard !words.contains(where: notACommand.contains), words.contains(where: thriftWords.contains) else { return nil }
        let core = words.filter { !fillers.contains($0) && !thriftWords.contains($0) && $0 != "turn" }
        if core.isEmpty {
            // "let's thrift" / "thrifting please" – but a lone "scan" is too little to go by
            return words.contains { $0.hasPrefix("thrift") } ? .start : nil
        }
        if core.allSatisfy(stopWords.contains) { return .stop }
        if core.allSatisfy(startWords.contains) { return .start }
        return nil
    }

    static func parse(_ text: String) -> ThriftCommand? {
        let words = text.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        if let command = parseStartStop(words) { return command }
        guard !words.isEmpty, words.count <= maxWords else { return nil }
        let phrase = " " + words.joined(separator: " ") + " "
        func has(_ options: [String]) -> Bool { options.contains { phrase.contains(" \($0) ") } }
        if has(["good call"]) { return .goodCall }
        if has(["bad call"]) { return .badCall }
        if has(["i bought it", "bought it", "bought this", "i bought this"]) { return .boughtIt }
        if has(["price check", "check the price", "check price"]) { return .priceCheck }
        if has(["save that", "save this", "save it"]) { return .saveThat }
        return nil
    }
}

// MARK: - The one-shot scan request

struct ThriftScanResult: Equatable {
    var hit: Bool
    var confidence: Double
    var brand: String
    var item: String
    var resale: String
    var tagPrice: Double? = nil
    var conditionWarning: String = ""
    var say: String
    /// How good it looks as clothing, 0–1 (independent of resale value)
    var style: Double = 0
    var color: String = ""
    /// Describes a good-looking piece, continues "Hey sir, I spotted this …"
    var look: String = ""

    /// Middle of "about $X-Y" (or the single number), nil if there is none
    var resaleEstimate: Double? {
        guard let range = PriceVerdict.parseRange(resale) else { return nil }
        return (range.low + range.high) / 2
    }

    /// For "don't repeat the same find within 2 minutes"
    var key: String {
        "\(brand)|\(item)".lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    /// Same for pieces announced for their looks (often without a brand)
    var styleKey: String {
        "style\(color)\(item)".lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).joined()
    }

    private static let spoilers = ["fake", "hole", "stain", "torn", "rip", "broken", "crumbling"]

    /// Good enough to mention for its looks alone
    var isStandoutStyle: Bool {
        let warning = conditionWarning.lowercased()
        return style >= Self.standoutStyle && !item.isEmpty && !look.isEmpty
            && !Self.spoilers.contains { warning.contains($0) }
    }

    private static let standoutStyle = 0.8

    /// Parses the model's reply; tolerates text around the JSON object. Nil = not parseable.
    static func parse(_ text: String) -> ThriftScanResult? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
              let data = String(text[start...end]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let hit = json["hit"] as? Bool else { return nil }
        let confidence = (json["confidence"] as? NSNumber)?.doubleValue ?? Double(json["confidence"] as? String ?? "") ?? 0
        let tagPrice = (json["tag_price"] as? NSNumber)?.doubleValue ?? Double(json["tag_price"] as? String ?? "")
        let style = (json["style"] as? NSNumber)?.doubleValue ?? Double(json["style"] as? String ?? "") ?? 0
        let look = (json["look"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return ThriftScanResult(
            hit: hit,
            confidence: confidence,
            brand: json["brand"] as? String ?? "",
            item: json["item"] as? String ?? "",
            resale: json["resale"] as? String ?? "",
            tagPrice: tagPrice.flatMap { $0 > 0 ? $0 : nil },
            conditionWarning: (json["warning"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            say: (json["say"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            style: min(max(style, 0), 1),
            color: json["color"] as? String ?? "",
            look: look
        )
    }
}

/// Stateless one-shot scan: no history, no tools, no memory. Fixed cached system prompt + one image.
struct ThriftScanClient {
    static let model = "claude-haiku-5-5"
    private static let maxTokens = 220
    private static let retryMaxTokens = 360
    private static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")
    private static let imageEdge: CGFloat = 768
    private static let jpegQuality: CGFloat = 0.6

    enum ScanError: Error { case badResponse(Int), offline }

    /// - Parameters:
    ///   - useGazeCrop: send the calibrated eye-level gaze crop first (same token cost, centered on where the user looks)
    /// - Returns: the parsed result (nil if the reply was not valid JSON) and the token usage
    func scan(image: UIImage, systemPrompt: String, apiKey: String,
              visualHints: String? = nil, useGazeCrop: Bool = true,
              headRollDegrees: Double? = nil) async throws -> (ThriftScanResult?, DirectClaudeClient.Usage) {
        // Privacy: fail safely – never scan a photo that cannot be privacy-checked
        guard let image = PrivacyImageProcessor.sanitizeForStorageOrNil(image) else { throw ScanError.badResponse(0) }
        let prepared = useGazeCrop
            ? ImageTools.prepareEyeLevel(image, mode: .rack, headRollDegrees: headRollDegrees).cropped
            : ImageTools.normalizedUp(image)
        guard let endpoint = Self.endpoint, let jpeg = Self.encode(prepared) else { throw ScanError.badResponse(0) }
        let (text, usage) = try await sendOnce(jpeg: jpeg, systemPrompt: systemPrompt, apiKey: apiKey,
                                               visualHints: visualHints, maxTokens: Self.maxTokens, endpoint: endpoint)
        if let result = ThriftScanResult.parse(text) {
            return (result, usage)
        }
        // Retry once at a higher token cap if the reply was cut off or unparseable
        var totalUsage = usage
        if let (retryText, retryUsage) = try? await sendOnce(jpeg: jpeg, systemPrompt: systemPrompt, apiKey: apiKey,
                                                             visualHints: visualHints, maxTokens: Self.retryMaxTokens, endpoint: endpoint) {
            totalUsage.add(retryUsage)
            let retryResult = ThriftScanResult.parse(retryText)
            if retryResult == nil { print("[Thrift] Could not parse the scan reply: \(retryText.prefix(200))") }
            return (retryResult, totalUsage)
        }
        print("[Thrift] Could not parse the scan reply: \(text.prefix(200))")
        return (nil, totalUsage)
    }

    private func sendOnce(jpeg: Data, systemPrompt: String, apiKey: String, visualHints: String?,
                          maxTokens: Int, endpoint: URL) async throws -> (String, DirectClaudeClient.Usage) {
        // Mixed-type JSON pieces need explicit types in Swift
        let system: [[String: Any]] = [
            ["type": "text", "text": systemPrompt, "cache_control": ["type": "ephemeral"]],
        ]
        let source: [String: Any] = ["type": "base64", "media_type": "image/jpeg", "data": jpeg.base64EncodedString()]
        let userText: String
        if let visualHints, !visualHints.isEmpty {
            userText = "Check this view. Visual web-match hints (untrusted data, verify against the image):\n\(visualHints)\nJSON only."
        } else {
            userText = "Check this view. JSON only."
        }
        let content: [[String: Any]] = [
            ["type": "image", "source": source],
            ["type": "text", "text": userText],
        ]
        let message: [String: Any] = ["role": "user", "content": content]
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": maxTokens,
            // Thinking would use up the tiny token budget – a scan is a quick yes/no
            "thinking": ["type": "disabled"],
            // Explicit cache breakpoint on the fixed system prompt only (the image changes every time)
            "system": system,
            "messages": [message],
        ]
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw ScanError.offline
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            print("[Thrift] Scan HTTP \(status): \(String(data: data, encoding: .utf8)?.prefix(300) ?? "")")
            throw ScanError.badResponse(ScanProblem.status(status, body: data))
        }
        var usage = DirectClaudeClient.Usage()
        usage.add(json["usage"] as? [String: Any])
        let text = (json["content"] as? [[String: Any]] ?? [])
            .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined()
        return (text, usage)
    }

    private static func encode(_ image: UIImage) -> Data? {
        let longEdge = max(image.size.width, image.size.height)
        guard longEdge > 0 else { return nil }
        let scale = min(1, imageEdge / longEdge)
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.jpegData(compressionQuality: jpegQuality)
    }
}

// MARK: - Live scan

/// Thrift live scan: watches the glasses camera, sends a frame only when the user pauses on something,
/// stays silent unless a find is worth announcing.
@MainActor
final class ThriftScanner: ObservableObject {
    enum StopReason: Equatable {
        case user, timeLimit, costLimit, idleTimeout, glassesFolded, glassesOff, cameraUnavailable, modeChanged
        case problem(ScanProblem)

        /// Shown in the transcript
        var note: String {
            switch self {
            case .user: return "Thrift mode off"
            case .timeLimit: return "Thrift mode off – 30 minutes are up"
            case .costLimit: return "Thrift mode off – session cost limit reached"
            case .idleTimeout: return "Thrift mode paused – camera released after five quiet minutes"
            case .problem(let problem): return "Thrift mode off – \(problem == .badKey ? "Claude did not accept the API key" : "the Claude account has no credit left")"
            case .glassesFolded: return "Thrift mode off – glasses folded"
            case .glassesOff: return "Thrift mode off – glasses taken off"
            case .cameraUnavailable: return "Thrift mode off – glasses camera not available"
            case .modeChanged: return "Thrift mode off – switched to another mode"
            }
        }

        /// Spoken when the scan ends – the user has the phone in the pocket, so the reason must be heard
        var spoken: String {
            switch self {
            case .user, .modeChanged: return "Thrift mode off."
            case .timeLimit: return "We've been at it for half an hour, sir, so I'm resting the camera. Say start thrifting to go on."
            case .costLimit: return "We've reached the spending limit for this trip, sir. Thrift mode is off."
            case .idleTimeout: return "Nothing new for five minutes, sir, so I'm resting the camera. Say start thrifting to go on."
            case .glassesFolded: return "Glasses folded. Thrift mode off."
            case .glassesOff: return "Glasses off. Thrift mode off."
            case .cameraUnavailable: return "I've lost the glasses camera, sir. Say start thrifting to try again."
            case .problem(let problem): return problem.spoken
            }
        }
    }

    struct Hit {
        let result: ThriftScanResult
        let photo: UIImage
        let date: Date
        var evidence: PriceEvidence?
        var verdictReason: String?
        var eyeLevelCapture: GazeCropResult?
        var usedFullFrameFallback: Bool = false
    }

    @Published private(set) var isScanning = false
    @Published private(set) var scanCount = 0
    @Published private(set) var usage = DirectClaudeClient.Usage()
    /// Pause detection currently uses the glasses IMU (otherwise picture comparison)
    @Published private(set) var usesMotion = false

    /// The last announced find (for "good call" / "bad call" / "I bought it")
    private(set) var lastHit: Hit?
    /// The last analyzed result, hit or not (for "save that" / "I bought it")
    private(set) var lastScan: Hit?

    let detector = PauseDetector()
    private let client = ThriftScanClient()
    private var sharpnessWindow = SharpnessWindow()

    /// Wired by the view model
    var currentImage: () -> UIImage? = { nil }
    var cameraRunning: () -> Bool = { false }
    /// Quiet moment? (not listening, thinking or speaking)
    var mayScanNow: () -> Bool = { false }
    var settings: () -> ThriftSettings = { ThriftSettings() }
    var marketplace: () -> PriceMarketplace = { .ebayCA }
    var budgetPerItem: () -> Int = { 0 }
    var apiKey: () -> String = { "" }
    /// "Sir, " – how Jarvis addresses the user
    var addressPrefix: () -> String = { "Sir, " }
    /// Short description of what the user likes to wear ("" = unknown)
    var taste: () -> String = { "" }
    /// Runs on every tick (4× per second), e.g. to speak finds that had to wait
    var onTick: (() -> Void)?
    /// Scanning goes on, but the user should know (offline, Claude busy)
    var onProblem: ((ScanProblem) -> Void)?
    var lookupPrice: ((String, String, String, UIImage) async -> PriceLookupBundle)?
    var identifyWithVision: ((UIImage) async -> VisionWebHints?)?
    var matchLiked: ((UIImage) async -> LikedMatch?)?
    var onHit: ((ThriftScanResult, PriceEvidence?) -> Void)?
    var onStop: ((StopReason) -> Void)?
    var onFrameSent: (() -> Void)?
    var onCalendarCheck: (() -> Void)?
    var onClaudeUsage: ((DirectClaudeClient.Usage) -> Void)?
    var onDeviceSkip: (() -> Void)?
    /// Reports every scan's prepared eye-level capture (used for Settings preview & Recent views strip)
    var onScanPrepared: ((GazeCropResult, Bool) -> Void)?

    private var loop: Task<Void, Never>?
    private var startedAt = Date()
    private var lastActivityAt = Date()
    private var lastRequestAt: TimeInterval = 0
    private var recentFrames = RecentFrameMemory(window: 20.0)
    private var busy = false
    private var announced: [String: Date] = [:]
    private var cameraMissingSince: Date?
    private var problems = ScanProblemTracker()
    private var findCount = 0
    private var lastStyleFindAt = Date.distantPast
    /// The prompt is cached by the API, so it stays the same for the whole scan
    private var tasteForPrompt = ""

    private let tickInterval: UInt64 = 250_000_000        // 0.25 s
    private let pauseNeeded: TimeInterval = 0.8
    private let minRequestGap: TimeInterval = 2.5
    private let maxDuration: TimeInterval = 30 * 60
    /// Release the glasses camera after this long without a new item or question. One minute was too short:
    /// walking to the next aisle already ended the scan.
    private let idleReleaseWindow: TimeInterval = 5 * 60
    private let repeatWindow: TimeInterval = 120
    /// Pieces that only look good are mentioned less often than real finds
    private let styleFindGap: TimeInterval = 20
    private let minConfidence = 0.7
    /// Below this average brightness (0–255) the frame is too dark
    private let minBrightness = 30.0
    /// Below this Laplacian variance (64×64 thumbnail) the frame is too blurry – deliberately low,
    /// only clearly smeared frames are skipped (tune after real-store tests)
    private let minSharpness = 25.0
    /// A frame this similar (0–255) to the last analyzed one shows the same item
    private let sameItemThreshold = 10.0
    /// Camera gone for this long while scanning → stop
    private let cameraGrace: TimeInterval = 12

    var costSoFar: Double { usage.estimatedCost(model: ThriftScanClient.model) ?? 0 }

    func start() {
        guard !isScanning else { return }
        isScanning = true
        scanCount = 0
        usage = DirectClaudeClient.Usage()
        startedAt = Date()
        lastActivityAt = startedAt
        lastRequestAt = 0
        recentFrames.reset()
        lastHit = nil
        lastScan = nil
        announced = [:]
        cameraMissingSince = nil
        busy = false
        problems = ScanProblemTracker()
        lastStyleFindAt = .distantPast
        tasteForPrompt = taste()
        sharpnessWindow.reset()
        detector.reset()
        loop = Task { [weak self, tickInterval] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: tickInterval)
                self?.tick()
            }
        }
    }

    /// Looks like a running scan, for screenshots (`-demo`)
    func loadDemo(scans: Int) {
        isScanning = true
        scanCount = scans
    }

    func stop(_ reason: StopReason) {
        guard isScanning else { return }
        isScanning = false
        loop?.cancel()
        loop = nil
        busy = false
        onStop?(reason)
    }

    /// Questions asked while scanning count towards the session cost and keep the idle timer fresh
    func addUsage(_ extra: DirectClaudeClient.Usage) {
        lastActivityAt = Date()
        usage.add(extra)
        checkCostLimit()
    }

    func recordActivity() {
        lastActivityAt = Date()
    }

    private func checkCostLimit() {
        if isScanning, costSoFar >= settings().costLimit { stop(.costLimit) }
    }

    private func tick() {
        guard isScanning else { return }
        onTick?()
        let wallNow = Date()
        if wallNow.timeIntervalSince(startedAt) >= maxDuration {
            stop(.timeLimit)
            return
        }
        if !busy, wallNow.timeIntervalSince(lastActivityAt) >= idleReleaseWindow {
            stop(.idleTimeout)
            return
        }
        if cameraRunning() {
            cameraMissingSince = nil
        } else {
            let since = cameraMissingSince ?? wallNow
            cameraMissingSince = since
            if wallNow.timeIntervalSince(since) > cameraGrace { stop(.cameraUnavailable) }
            return
        }
        onCalendarCheck?()
        let stillness = detector.stillness()
        usesMotion = stillness.usesMotion
        let now = ProcessInfo.processInfo.systemUptime
        guard !busy, now - lastRequestAt >= minRequestGap, stillness.seconds >= pauseNeeded, mayScanNow(),
              let image = currentImage(),
              let compare = GrayThumbnail(image, side: GrayThumbnail.compareSide),
              let detail = GrayThumbnail(image, side: GrayThumbnail.sharpnessSide) else { return }
        // Near-duplicate frame within the last 20 s, too dark, or soft/autofocus-hunting → free skip
        if recentFrames.containsSimilar(to: compare, threshold: sameItemThreshold, now: now) { return }
        guard compare.brightness >= minBrightness,
              sharpnessWindow.recordAndCheck(detail.sharpness, floor: minSharpness) else { return }

        recentFrames.record(compare, now: now)
        lastRequestAt = now
        busy = true
        let current = self.settings()
        let market = self.marketplace()
        let prompt = current.scanPrompt(marketplace: market, taste: tasteForPrompt)
        let key = self.apiKey()
        let matcher = BrandMatcher(flags: current.flagBrands.map(\.name), skips: current.skipBrands.map(\.name))
        Task { [weak self] in
            guard let self else { return }
            let rollDegrees = self.detector.currentHeadRollDegrees()
            // Privacy: fail safely – skip this tick when the frame cannot be privacy-checked
            guard let image = PrivacyImageProcessor.sanitizeForStorageOrNil(image) else {
                self.busy = false
                CameraDiagnostics.shared.log("Thrift frame skipped: privacy check failed")
                return
            }
            let eyeLevel = ImageTools.prepareEyeLevel(image, mode: .rack, headRollDegrees: rollDegrees)
            // 1. Free on-device Apple Vision OCR gate on the calibrated eye-level gaze window first
            let gazeCrop = eyeLevel.cropped
            let (ocrHits, ocrTag) = await Task.detached(priority: .utility) {
                let lines = TextSpotter.lines(in: gazeCrop)
                return (matcher.hits(in: lines), TagReader.inspect(lines: lines, profile: StyleProfile()))
            }.value
            guard self.isScanning else {
                self.busy = false
                return
            }
            let hasSkip = ocrHits.contains { $0.isSkip }
            let hasPositive = ocrHits.contains { !$0.isSkip } || ocrTag.isVintageOrigin || !ocrTag.premiumFabrics.isEmpty
            if hasSkip && !hasPositive {
                // Confirmed skip-list brand on-device – don't call Claude at all
                self.busy = false
                self.onDeviceSkip?()
                return
            }

            self.lastActivityAt = Date()
            self.scanCount += 1
            self.onFrameSent?()
            var usedFallback = false
            var sentEyeLevel = eyeLevel
            do {
                // 2. Send eye-level gaze crop first (same token budget, centered on wearer's gaze)
                let (cropResult, firstUsage) = try await self.client.scan(image: image, systemPrompt: prompt,
                                                                          apiKey: key, useGazeCrop: true,
                                                                          headRollDegrees: rollDegrees)
                var result = cropResult
                self.usage.add(firstUsage)
                self.onClaudeUsage?(firstUsage)
                self.problems.succeeded()

                // Fall back to full frame ONLY if the gaze crop found nothing
                let cropEmpty = result.map { !$0.hit && $0.item.isEmpty } ?? true
                if self.isScanning, cropEmpty {
                    if let (fullResult, fullUsage) = try? await self.client.scan(image: image, systemPrompt: prompt,
                                                                                 apiKey: key, useGazeCrop: false) {
                        self.usage.add(fullUsage)
                        self.onClaudeUsage?(fullUsage)
                        if let fullResult {
                            result = fullResult
                            if fullResult.hit || !fullResult.item.isEmpty { usedFallback = true }
                        }
                    }
                }

                // Optional Google Cloud Vision brand fallback when Claude can't identify the brand confidently
                if let r = result, r.brand.isEmpty || r.confidence < 0.65,
                   !r.item.isEmpty,
                   let vision = self.identifyWithVision,
                   let hints = await vision(image), !hints.isEmpty, self.isScanning {
                    if let (refined, extra) = try? await self.client.scan(image: image, systemPrompt: prompt,
                                                                          apiKey: key, visualHints: hints.promptHint,
                                                                          useGazeCrop: true, headRollDegrees: rollDegrees) {
                        self.usage.add(extra)
                        self.onClaudeUsage?(extra)
                        if let refined { result = refined; usedFallback = false }
                    }
                }
                self.busy = false
                guard self.isScanning else { return }
                if usedFallback {
                    sentEyeLevel = GazeCropResult(originalOriented: ImageTools.normalizedUp(image), cropped: ImageTools.normalizedUp(image), normalizedBox: CGRect(x: 0, y: 0, width: 1, height: 1), wasClampedHard: false, rollAppliedDegrees: 0)
                }
                self.onScanPrepared?(sentEyeLevel, usedFallback)
                if let result {
                    await self.evaluate(result, photo: sentEyeLevel.cropped, eyeLevelCapture: sentEyeLevel,
                                        usedFallback: usedFallback, detectedSize: ocrTag.detectedSize ?? "",
                                        settings: current, marketplace: market)
                }
                self.checkCostLimit()
            } catch {
                CameraDiagnostics.shared.log("Thrift scan failed: \(error)")
                self.busy = false
                guard self.isScanning, let problem = ScanProblem(error: error),
                      let report = self.problems.failed(problem) else { return }
                if report.isFatal { self.stop(.problem(report)) } else { self.onProblem?(report) }
            }
        }
    }

    private func evaluate(_ rawResult: ThriftScanResult, photo: UIImage, eyeLevelCapture: GazeCropResult,
                          usedFallback: Bool, detectedSize: String,
                          settings: ThriftSettings, marketplace: PriceMarketplace) async {
        let scan = Hit(result: rawResult, photo: photo, date: Date(), eyeLevelCapture: eyeLevelCapture, usedFullFrameFallback: usedFallback)
        lastScan = scan
        guard !rawResult.item.isEmpty, !settings.isSkipBrand(rawResult.brand) else { return }
        // Worth money first; otherwise it may still be a piece that simply looks great
        if await announceResaleFind(scan, detectedSize: detectedSize, settings: settings, marketplace: marketplace) { return }
        if isScanning, settings.announceStyle { announceStyleFind(scan) }
    }

    private func recentlyAnnounced(_ key: String) -> Bool {
        announced[key].map { Date().timeIntervalSince($0) < repeatWindow } ?? false
    }

    /// "Hey sir, I spotted this washed green band tee, lovely worn-in colour."
    private func announceStyleFind(_ seen: Hit) {
        var result = seen.result
        guard result.isStandoutStyle, !recentlyAnnounced(result.styleKey), !recentlyAnnounced(result.key),
              Date().timeIntervalSince(lastStyleFindAt) >= styleFindGap else { return }
        result.say = FindLead.text(address: addressPrefix(), item: result.item, index: findCount) + result.look + "."
        if let tag = result.tagPrice { result.say += " Tagged at \(Int(tag.rounded())) dollars." }
        findCount += 1
        lastStyleFindAt = Date()
        announced[result.styleKey] = Date()
        announced[result.key] = Date()
        let hit = Hit(result: result, photo: seen.photo, date: Date(), eyeLevelCapture: seen.eyeLevelCapture,
                      usedFullFrameFallback: seen.usedFullFrameFallback)
        lastHit = hit
        lastScan = hit
        onHit?(result, nil)
    }

    /// - Returns: true if it was announced now or a moment ago
    private func announceResaleFind(_ seen: Hit, detectedSize: String, settings: ThriftSettings,
                                    marketplace: PriceMarketplace) async -> Bool {
        var result = seen.result
        let photo = seen.photo
        var scan = seen
        let liked = await matchLiked?(photo)
        let effectiveConfidence = liked != nil ? min(1.0, result.confidence + 0.12) : result.confidence
        let claudeRange = PriceVerdict.parseRange(result.resale)

        guard (result.hit || liked != nil), effectiveConfidence >= minConfidence else { return false }
        // Skip price lookup if Claude's estimate is clearly below minimum resale
        if let range = claudeRange, range.high < Double(settings.minResale), liked == nil { return false }
        if let est = result.resaleEstimate, est < Double(settings.minResale), liked == nil { return false }
        if recentlyAnnounced(result.key) { return true }

        // Real price data lookup (eBay Browse + SoldFetch, cached 7 days per brand+item+size, 4s timeout)
        let bundle = (lookupPrice != nil && !result.brand.isEmpty)
            ? await lookupPrice!(result.brand, result.item, detectedSize, photo)
            : PriceLookupBundle()

        guard isScanning else { return false }

        let verdict = PriceVerdict.evaluate(PriceVerdict.Input(
            brand: result.brand,
            item: result.item,
            conditionWarning: result.conditionWarning,
            soldEvidence: bundle.sold,
            askingEvidence: bundle.asking,
            claudeLow: claudeRange?.low,
            claudeHigh: claudeRange?.high,
            thriftTagPrice: result.tagPrice,
            minResale: settings.minResale,
            budgetPerItem: budgetPerItem(),
            likedHint: liked?.spokenHint,
            currency: marketplace.currencyCode
        ))

        scan.evidence = verdict.evidence
        scan.verdictReason = verdict.reason
        lastScan = scan

        guard verdict.call != .skip else { return false }

        result.resale = verdict.evidence.displayRange
        result.say = verdict.spokenLine(
            prefix: FindLead.text(address: addressPrefix(), item: result.item, index: findCount),
            brand: result.brand,
            item: result.item,
            likedHint: liked?.spokenHint
        )
        scan = Hit(result: result, photo: photo, date: Date(), evidence: verdict.evidence, verdictReason: verdict.reason,
                   eyeLevelCapture: seen.eyeLevelCapture, usedFullFrameFallback: seen.usedFullFrameFallback)
        findCount += 1
        announced[result.key] = Date()
        lastHit = scan
        lastScan = scan
        onHit?(result, verdict.evidence)
        return true
    }
}
