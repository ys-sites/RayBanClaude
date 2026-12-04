import Foundation
import UIKit
import Vision

// MARK: - Part B: "Which one?" and "the other one" (on-device pointing by words)

struct ViewItemHandle: Equatable {
    let index: Int
    let key: String
    let brand: String
    let item: String
    let color: String
    let location: String
    let score: Double
    let horizontal: HorizontalPos
    let vertical: VerticalPos

    enum HorizontalPos: Int {
        case left = -1, center = 0, right = 1

        var label: String {
            switch self {
            case .left: return "on the left"
            case .center: return "in the middle"
            case .right: return "on the right"
            }
        }
    }

    enum VerticalPos: Int {
        case top = 1, middle = 0, bottom = -1
    }

    /// Short spoken handle, e.g. "the green overshirt in the middle"
    var spokenHandle: String {
        let desc = [color, brand, item].filter { !$0.isEmpty }.joined(separator: " ")
        let name = desc.isEmpty ? "item" : desc
        if !location.isEmpty {
            let low = location.lowercased()
            if low.contains("left") || low.contains("right") || low.contains("center") || low.contains("middle") {
                return "the \(name), \(location)"
            }
        }
        return "the \(name) \(horizontal.label)"
    }

    static func parseHorizontal(_ whereText: String) -> HorizontalPos {
        let low = whereText.lowercased()
        if low.contains("left") { return .left }
        if low.contains("right") { return .right }
        return .center
    }

    static func parseVertical(_ whereText: String) -> VerticalPos {
        let low = whereText.lowercased()
        if low.contains("top") || low.contains("upper") || low.contains("above") { return .top }
        if low.contains("bottom") || low.contains("lower") || low.contains("below") { return .bottom }
        return .middle
    }
}

/// Resolves pointing phrases ("the other one", "further left", "the darker one", "the blue one", "next to it")
/// against the last scan's item list completely on-device first.
struct CurrentViewResolver {
    enum Resolution {
        case matched(ViewItemHandle, confirmation: String)
        case needsFreshCenterFrame
        case notFound(String)
    }

    private(set) var items: [ViewItemHandle] = []
    private(set) var lastIndex: Int?
    private(set) var updatedAt: Date = .distantPast

    private static let colorWords = [
        "black", "white", "cream", "ecru", "ivory", "oatmeal", "beige", "sand", "taupe", "camel", "tan",
        "brown", "espresso", "chocolate", "rust", "terracotta", "olive", "green", "forest", "sage",
        "navy", "blue", "slate", "indigo", "grey", "gray", "charcoal", "red", "burgundy", "maroon",
        "yellow", "orange", "pink", "purple", "khaki", "dark", "darker", "light", "lighter",
    ]
    private static let darkColors: Set<String> = ["black", "charcoal", "navy", "espresso", "chocolate", "dark", "burgundy", "forest", "indigo", "brown"]
    private static let lightColors: Set<String> = ["white", "cream", "ecru", "ivory", "oatmeal", "beige", "sand", "light", "tan", "khaki"]

    mutating func update(from seenItems: [StylistScanner.SeenItem]) {
        items = seenItems.enumerated().map { idx, entry in
            ViewItemHandle(
                index: idx,
                key: entry.key,
                brand: entry.item.brand,
                item: entry.item.item,
                color: entry.item.color,
                location: entry.item.location,
                score: entry.item.score,
                horizontal: ViewItemHandle.parseHorizontal(entry.item.location),
                vertical: ViewItemHandle.parseVertical(entry.item.location)
            )
        }
        lastIndex = items.isEmpty ? nil : 0
        updatedAt = Date()
    }

    mutating func rememberDiscussed(key: String) {
        if let idx = items.firstIndex(where: { $0.key == key }) { lastIndex = idx }
    }

    /// True if the utterance looks like a reference/correction to an item in the current view
    static func looksLikePointing(_ text: String) -> Bool {
        let low = " " + text.lowercased().replacingOccurrences(of: "?", with: " ") + " "
        let cues = [
            " the other one ", " other one ", " next to it ", " one next to ", " further left ", " further right ",
            " one on the left ", " one on the right ", " one above ", " one below ", " the darker one ", " the lighter one ",
            " what about this one ", " tell me about the ", " which one ", " no, the ", " no the ",
        ]
        if cues.contains(where: { low.contains($0) }) { return true }
        // e.g. "the green one", "the navy jacket"
        if low.contains(" the ") && low.contains(" one ") { return true }
        return false
    }

    mutating func resolve(_ text: String) -> Resolution {
        let low = text.lowercased()
        let words = Set(low.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init))

        // If user says "this one" and the cached scan is older than 8s, grab a fresh center frame
        if (low.contains("this one") || low.contains("what about this")) && Date().timeIntervalSince(updatedAt) > 8 {
            return .needsFreshCenterFrame
        }
        guard !items.isEmpty else { return .needsFreshCenterFrame }

        // 1. "the other one" / "next to it" → next item in list
        if low.contains("other one") || low.contains("next to it") || low.contains("one next to") {
            let nextIdx: Int
            if let current = lastIndex, items.count > 1 {
                nextIdx = (current + 1) % items.count
            } else {
                nextIdx = 0
            }
            lastIndex = nextIdx
            let pick = items[nextIdx]
            return .matched(pick, confirmation: "\(pick.spokenHandle.prefix(1).uppercased() + pick.spokenHandle.dropFirst())?")
        }

        // 2. Score every item against position, color, brightness, and garment type cues
        let mentionedColor = Self.colorWords.first { words.contains($0) }
        let wantsLeft = low.contains("left")
        let wantsRight = low.contains("right")
        let wantsCenter = low.contains("center") || low.contains("middle")
        let wantsAbove = low.contains("above") || low.contains("top") || low.contains("upper")
        let wantsBelow = low.contains("below") || low.contains("bottom") || low.contains("lower")
        let wantsDarker = low.contains("darker") || low.contains("dark one")
        let wantsLighter = low.contains("lighter") || low.contains("light one")

        var best: (handle: ViewItemHandle, points: Int)?
        for candidate in items {
            var pts = 0
            let hay = "\(candidate.color) \(candidate.brand) \(candidate.item) \(candidate.location)".lowercased()
            if let c = mentionedColor, !["dark", "darker", "light", "lighter"].contains(c) {
                if hay.contains(c) { pts += 6 }
            }
            if wantsDarker, Self.darkColors.contains(where: { candidate.color.lowercased().contains($0) }) { pts += 5 }
            if wantsLighter, Self.lightColors.contains(where: { candidate.color.lowercased().contains($0) }) { pts += 5 }
            if wantsLeft && candidate.horizontal == .left { pts += 4 }
            if wantsRight && candidate.horizontal == .right { pts += 4 }
            if wantsCenter && candidate.horizontal == .center { pts += 4 }
            if wantsAbove && candidate.vertical == .top { pts += 4 }
            if wantsBelow && candidate.vertical == .bottom { pts += 4 }
            // Match garment nouns ("overshirt", "jacket", "knit", "sweater", "pants", "shirt")
            let itemWords = candidate.item.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            for w in itemWords where w.count >= 4 && words.contains(w) { pts += 5 }
            // Slight nudge away from the item the user just rejected if they started with "no"
            if low.hasPrefix("no") && candidate.index == lastIndex { pts -= 3 }

            if pts > 0, (best == nil || pts > best!.points) {
                best = (candidate, pts)
            }
        }

        if let pick = best?.handle {
            lastIndex = pick.index
            return .matched(pick, confirmation: "\(pick.spokenHandle.prefix(1).uppercased() + pick.spokenHandle.dropFirst())?")
        }

        // Explicit color requested that isn't present in current view
        if let c = mentionedColor {
            return .notFound("I don't see a \(c) one right now, sir. Turn a little left?")
        }
        // Fallback to center-most item
        if let center = items.first(where: { $0.horizontal == .center }) ?? items.first {
            lastIndex = center.index
            return .matched(center, confirmation: "\(center.spokenHandle.prefix(1).uppercased() + center.spokenHandle.dropFirst())?")
        }
        return .notFound("I don't see that item right now, sir. Turn slightly and let me look again.")
    }
}

// MARK: - Part C: "Guide me, Jarvis" (zero-API on-device visual + head-direction guidance)

struct GuideTarget: Sendable {
    let key: String
    let title: String
    let location: String
    let seenAt: Date
    let seenYaw: Double?
    let featurePrintBlob: Data?
    let dominantColor: (r: Double, g: Double, b: Double)?
}

/// Live on-device guidance back to a previously spotted item using head-direction yaw (when IMU active)
/// + Apple Vision feature print & color-strip matching. Uses ZERO Claude API calls.
@MainActor
final class GuideMeController: ObservableObject {
    @Published private(set) var isGuiding = false
    @Published private(set) var targetTitle = ""

    var currentImage: () -> UIImage? = { nil }
    var currentYaw: () -> Double? = { nil }
    var onSpeak: ((String) -> Void)?
    var onFound: ((String) -> Void)?
    var onStopped: ((String) -> Void)?

    private var target: GuideTarget?
    private var loop: Task<Void, Never>?
    private var startedAt = Date()
    private var lastHintAt = Date.distantPast
    private var bestDistance: Float = .greatestFiniteMagnitude
    private var busy = false

    private let maxDuration: TimeInterval = 90
    private let hintInterval: TimeInterval = 4.0
    private let strongMatchDistance: Float = 0.62
    private let warmMatchDistance: Float = 0.92

    /// Starts guidance and returns the immediate memory-based first instruction.
    func start(target: GuideTarget) -> String {
        stop(silent: true)
        self.target = target
        self.targetTitle = target.title
        self.isGuiding = true
        self.startedAt = Date()
        self.lastHintAt = Date()
        self.bestDistance = .greatestFiniteMagnitude
        self.busy = false

        let opening = Self.initialInstruction(for: target, currentYaw: currentYaw())
        loop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000) // 0.5 s ticks, zero API cost
                await self?.tick()
            }
        }
        return opening
    }

    func stop(silent: Bool = false, message: String? = nil) {
        let wasGuiding = isGuiding
        isGuiding = false
        loop?.cancel()
        loop = nil
        target = nil
        busy = false
        if wasGuiding && !silent, let message {
            onStopped?(message)
        }
    }

    private func tick() async {
        guard isGuiding, let target else { return }
        let now = Date()
        if now.timeIntervalSince(startedAt) >= maxDuration {
            stop(silent: false, message: "I can't find it anymore, sir. It may have been picked up.")
            return
        }
        guard !busy, let image = currentImage() else { return }
        busy = true

        let matchResult = await Task.detached(priority: .utility) {
            Self.evaluateFrame(image, against: target)
        }.value
        busy = false
        guard isGuiding else { return }

        if let dist = matchResult.distance {
            if dist <= strongMatchDistance {
                let side = matchResult.bestSide
                stop(silent: true)
                onFound?("There it is, sir, the \(target.title), \(side).")
                return
            }
            if now.timeIntervalSince(lastHintAt) >= hintInterval {
                lastHintAt = now
                if dist <= warmMatchDistance {
                    onSpeak?("You're close, sir — look \(matchResult.bestSide).")
                } else if dist < bestDistance - 0.08 {
                    onSpeak?("Getting warmer, sir. Keep going that way.")
                } else if let yawHint = Self.yawDirectionHint(targetYaw: target.seenYaw, currentYaw: currentYaw()) {
                    onSpeak?(yawHint)
                }
                bestDistance = min(bestDistance, dist)
            }
        } else if now.timeIntervalSince(lastHintAt) >= hintInterval * 1.5 {
            lastHintAt = now
            if let yawHint = Self.yawDirectionHint(targetYaw: target.seenYaw, currentYaw: currentYaw()) {
                onSpeak?(yawHint)
            }
        }
    }

    // MARK: - Direction & On-Device Vision Matching

    private static func initialInstruction(for target: GuideTarget, currentYaw: Double?) -> String {
        let elapsed = max(5, Int(Date().timeIntervalSince(target.seenAt)))
        let steps = max(2, min(40, elapsed / 2))
        if let targetYaw = target.seenYaw, let nowYaw = currentYaw {
            let delta = normalizeAngle(targetYaw - nowYaw) * 180.0 / .pi
            let dir: String
            if abs(delta) > 135 { dir = delta > 0 ? "behind you to the left" : "behind you to the right" }
            else if delta > 35 { dir = "to your left" }
            else if delta < -35 { dir = "to your right" }
            else { dir = "just ahead of you" }
            return "About \(dir), sir, maybe \(steps) steps back."
        }
        let place = target.location.isEmpty ? "the rack we passed" : target.location
        if elapsed < 90 {
            return "It was on \(place) about \(elapsed) seconds ago, sir. Sweep slowly and I'll guide you in."
        }
        return "It was on \(place) about \(elapsed / 60) minutes ago, sir. Head back that way and I'll watch for it."
    }

    private static func yawDirectionHint(targetYaw: Double?, currentYaw: Double?) -> String? {
        guard let targetYaw, let currentYaw else { return nil }
        let deg = normalizeAngle(targetYaw - currentYaw) * 180.0 / .pi
        if deg > 30 { return "Keep turning left, sir." }
        if deg < -30 { return "Keep turning right, sir." }
        return "You're facing the right direction, sir. Move a touch closer."
    }

    private static func normalizeAngle(_ radians: Double) -> Double {
        var a = radians.truncatingRemainder(dividingBy: 2.0 * .pi)
        if a > .pi { a -= 2.0 * .pi }
        if a < -.pi { a += 2.0 * .pi }
        return a
    }

    private struct FrameEval: Sendable {
        let distance: Float?
        let bestSide: String
    }

    nonisolated private static func evaluateFrame(_ image: UIImage, against target: GuideTarget) -> FrameEval {
        // Compute feature print distance when available
        var featureDist: Float?
        if let blob = target.featurePrintBlob,
           let targetPrint = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: blob),
           let cg = ImageTools.cgImage(of: image) {
            let req = VNGenerateImageFeaturePrintRequest()
            let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
            if (try? handler.perform([req])) != nil,
               let obs = req.results?.first as? VNFeaturePrintObservation {
                var d: Float = .greatestFiniteMagnitude
                if (try? targetPrint.computeDistance(&d, to: obs)) != nil {
                    featureDist = d
                }
            }
        }
        // Check left / center / right horizontal thirds for dominant color proximity
        let bestSide = bestColorStrip(in: image, targetColor: target.dominantColor)
        return FrameEval(distance: featureDist, bestSide: bestSide)
    }

    nonisolated static func dominantColor(of image: UIImage) -> (r: Double, g: Double, b: Double)? {
        let crop = ImageTools.cropGaze(image, gaze: CameraCalibration.currentSnapshot().rackGaze, fraction: 0.50)
        return averageRGB(of: crop)
    }

    nonisolated private static func bestColorStrip(in image: UIImage, targetColor: (r: Double, g: Double, b: Double)?) -> String {
        guard let targetColor, let cg = ImageTools.cgImage(of: image) else { return "just ahead of center" }
        let w = CGFloat(cg.width)
        let h = CGFloat(cg.height)
        guard w > 30, h > 30 else { return "right in the center" }
        let strips: [(String, CGRect)] = [
            ("just left of center", CGRect(x: 0, y: h * 0.2, width: w / 3, height: h * 0.6)),
            ("right in the center", CGRect(x: w / 3, y: h * 0.2, width: w / 3, height: h * 0.6)),
            ("just right of center", CGRect(x: (w * 2) / 3, y: h * 0.2, width: w / 3, height: h * 0.6)),
        ]
        var winner = "right in the center"
        var bestDist = Double.greatestFiniteMagnitude
        for (label, rect) in strips {
            guard let sub = cg.cropping(to: rect),
                  let rgb = averageRGB(of: UIImage(cgImage: sub)) else { continue }
            let dist = abs(rgb.r - targetColor.r) + abs(rgb.g - targetColor.g) + abs(rgb.b - targetColor.b)
            if dist < bestDist {
                bestDist = dist
                winner = label
            }
        }
        return winner
    }

    nonisolated private static func averageRGB(of image: UIImage) -> (r: Double, g: Double, b: Double)? {
        guard let cg = ImageTools.cgImage(of: image) else { return nil }
        let side = 8
        var rgba = [UInt8](repeating: 0, count: side * side * 4)
        let ok = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(
                data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8,
                bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return nil }
        var r = 0.0, g = 0.0, b = 0.0
        let count = Double(side * side)
        for i in stride(from: 0, to: rgba.count, by: 4) {
            r += Double(rgba[i])
            g += Double(rgba[i + 1])
            b += Double(rgba[i + 2])
        }
        return (r / count, g / count, b / count)
    }

    nonisolated static func featurePrintData(for image: UIImage) -> Data? {
        guard let cg = ImageTools.cgImage(of: image) else { return nil }
        let req = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
        guard (try? handler.perform([req])) != nil,
              let obs = req.results?.first as? VNFeaturePrintObservation else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
    }
}

// MARK: - Part E: Smart Size Advisor (M fitted / L relaxed tops, learning-mode 32/L pants, EU & French sizes)

enum SizeAdvisor {
    private static let japaneseBrands: Set<String> = [
        "uniqlo", "kapital", "visvim", "comme des garcons", "comme des garçons", "issey miyake",
        "yohji yamamoto", "beams", "needles", "nanamica", "snow peak", "auralee", "muji", "wtaps",
    ]

    /// Interprets a readable tag size against the user's profile (M fitted / L relaxed tops, learning pants, EU/FR sizes).
    static func advise(tagSize rawSize: String, category: ClosetItem.Category, brand: String = "",
                       isVintage: Bool = false, profile: StyleProfile) -> String? {
        let clean = rawSize.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !clean.isEmpty else { return nil }

        var notes: [String] = []

        if category == .bottom {
            let confirmed = profile.isPantsSizeConfirmed
            let waist = extractWaist(clean)
            if let waist {
                let target = Int(profile.pantsWaist.filter(\.isNumber)) ?? 32
                if abs(waist - target) <= 1 {
                    notes.append("waist \(waist), close to your size")
                } else if waist < target {
                    notes.append("waist \(waist), likely tight")
                } else {
                    notes.append("waist \(waist), likely loose")
                }
            } else if clean == "L" || clean == "LARGE" || clean == "G" || clean == "GRAND" || clean == "48" || clean == "50" {
                notes.append("\(clean), close to your relaxed pant size")
            } else if clean == "M" || clean == "MEDIUM" || clean == "MOYEN" || clean == "46" {
                notes.append("\(clean), could run snug in the waist")
            } else {
                notes.append("tagged \(clean)")
            }
            if !confirmed {
                notes.append("I'm still learning your pants size")
            }
        } else if category == .top || category == .outerwear {
            // Handle letter sizes, French equivalents (P/M/G/TG), and EU 46/48/50/52/54
            let normalized = normalizeTopSize(clean)
            switch normalized {
            case "M":
                notes.append("M, so fitted on you, sir")
            case "L":
                notes.append("L, the relaxed fit")
            case "XL", "XXL":
                notes.append("\(normalized), probably too big")
            case "S", "XS":
                notes.append("\(normalized), probably too small")
            default:
                notes.append("tagged \(clean)")
            }
        } else if category == .shoes {
            if profile.sizeShoes.isEmpty {
                notes.append("tagged \(clean) — tell me your shoe size so I can remember it")
            } else if clean.contains(profile.sizeShoes.uppercased()) {
                notes.append("your shoe size")
            } else {
                notes.append("tagged \(clean), not your \(profile.sizeShoes)")
            }
        }

        // Soft origin/era sizing hints (never rigid rules)
        if isVintage { notes.append("vintage sizing often runs big") }
        let brandLower = brand.lowercased()
        if japaneseBrands.contains(where: { brandLower.contains($0) }) {
            notes.append("Japanese brands often run small")
        }
        return notes.isEmpty ? nil : notes.joined(separator: "; ")
    }

    private static func normalizeTopSize(_ raw: String) -> String {
        switch raw {
        case "S", "SMALL", "P", "PETIT", "46", "EU 46", "IT 46": return "S"
        case "M", "MEDIUM", "MOYEN", "48", "EU 48", "IT 48": return "M"
        case "L", "LARGE", "G", "GRAND", "50", "EU 50", "IT 50": return "L"
        case "XL", "TG", "TRES GRAND", "TRÈS GRAND", "52", "54", "EU 52", "EU 54": return "XL"
        case "XXL", "TTG", "56": return "XXL"
        case "XS", "TP", "44": return "XS"
        default: return raw
        }
    }

    private static func extractWaist(_ raw: String) -> Int? {
        // Handles "32x30", "W32 L30", "32/30", "EU 48" (EU trousers: 46≈W30, 48≈W32, 50≈W34)
        if let match = raw.range(of: #"(?:W\s*)?([2-4][0-9])(?:\s*[X/L]\s*[2-3][0-9])?"#, options: .regularExpression) {
            let digits = String(raw[match]).filter(\.isNumber)
            if let num = Int(digits.prefix(2)) {
                if num >= 44 && num <= 56 { return num - 16 } // EU trouser conversion (48 → 32)
                if num >= 26 && num <= 44 { return num }
            }
        }
        return nil
    }
}
