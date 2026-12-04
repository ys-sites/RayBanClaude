import Foundation

// MARK: - Marketplace & Currency

/// Regional eBay marketplace and display currency (defaults to Canada / CAD for Montreal).
enum PriceMarketplace: String, Codable, CaseIterable, Identifiable, Sendable {
    case ebayCA = "EBAY_CA"
    case ebayUS = "EBAY_US"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .ebayCA: return "eBay Canada (CAD)"
        case .ebayUS: return "eBay US (USD)"
        }
    }

    var currencyCode: String {
        switch self {
        case .ebayCA: return "CAD"
        case .ebayUS: return "USD"
        }
    }

    var currencySymbol: String {
        switch self {
        case .ebayCA: return "CA$"
        case .ebayUS: return "$"
        }
    }

    /// Site slug for SoldFetch (`ebay.ca` / `ebay.com`)
    var soldFetchSite: String {
        switch self {
        case .ebayCA: return "ebay.ca"
        case .ebayUS: return "ebay.com"
        }
    }

    var spokenCurrency: String {
        switch self {
        case .ebayCA: return "CAD"
        case .ebayUS: return "USD"
        }
    }
}

// MARK: - Price Data Settings (keys stored in Keychain only)

struct PriceDataSettings: Codable, Equatable, Sendable {
    var marketplace: PriceMarketplace = .ebayCA
    var ebayEnabled: Bool = true
    var soldFetchEnabled: Bool = true
    /// Optional visual identification fallback – off by default
    var googleVisionEnabled: Bool = false

    /// Per-session API call caps
    var ebayCap: Int = 40
    var soldFetchCap: Int = 10
    var visionCap: Int = 10

    // Secrets – persisted in KeychainStore, never serialized into UserDefaults or backups
    var ebayClientId: String = ""
    var ebayClientSecret: String = ""
    var soldFetchAPIKey: String = ""
    var googleVisionAPIKey: String = ""

    static let ebayCapRange: ClosedRange<Int> = 0...100
    static let soldFetchCapRange: ClosedRange<Int> = 0...50
    static let visionCapRange: ClosedRange<Int> = 0...50

    var hasEbayKeys: Bool {
        !ebayClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !ebayClientSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasSoldFetchKey: Bool {
        !soldFetchAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasGoogleVisionKey: Bool {
        !googleVisionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canUseEbay: Bool { ebayEnabled && hasEbayKeys && ebayCap > 0 }
    var canUseSoldFetch: Bool { soldFetchEnabled && hasSoldFetchKey && soldFetchCap > 0 }
    var canUseGoogleVision: Bool { googleVisionEnabled && hasGoogleVisionKey && visionCap > 0 }
    var hasAnyPriceSource: Bool { canUseEbay || canUseSoldFetch }

    private enum CodingKeys: String, CodingKey {
        case marketplace, ebayEnabled, soldFetchEnabled, googleVisionEnabled
        case ebayCap, soldFetchCap, visionCap
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PriceDataSettings()
        marketplace = (try? c.decodeIfPresent(PriceMarketplace.self, forKey: .marketplace)) ?? d.marketplace
        ebayEnabled = try c.decodeIfPresent(Bool.self, forKey: .ebayEnabled) ?? d.ebayEnabled
        soldFetchEnabled = try c.decodeIfPresent(Bool.self, forKey: .soldFetchEnabled) ?? d.soldFetchEnabled
        googleVisionEnabled = try c.decodeIfPresent(Bool.self, forKey: .googleVisionEnabled) ?? d.googleVisionEnabled
        ebayCap = try c.decodeIfPresent(Int.self, forKey: .ebayCap) ?? d.ebayCap
        soldFetchCap = try c.decodeIfPresent(Int.self, forKey: .soldFetchCap) ?? d.soldFetchCap
        visionCap = try c.decodeIfPresent(Int.self, forKey: .visionCap) ?? d.visionCap
    }

    private static let storageKey = "RayBanClaudePriceDataSettings"

    func save() {
        if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
        KeychainStore.set(ebayClientId.trimmingCharacters(in: .whitespacesAndNewlines), for: .ebayClientId)
        KeychainStore.set(ebayClientSecret.trimmingCharacters(in: .whitespacesAndNewlines), for: .ebayClientSecret)
        KeychainStore.set(soldFetchAPIKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .soldFetchAPIKey)
        KeychainStore.set(googleVisionAPIKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .googleVisionAPIKey)
    }

    static func load() -> PriceDataSettings {
        var settings = UserDefaults.standard.data(forKey: storageKey)
            .flatMap { try? JSONDecoder().decode(PriceDataSettings.self, from: $0) } ?? PriceDataSettings()
        settings.ebayClientId = KeychainStore.get(.ebayClientId)
        settings.ebayClientSecret = KeychainStore.get(.ebayClientSecret)
        settings.soldFetchAPIKey = KeychainStore.get(.soldFetchAPIKey)
        settings.googleVisionAPIKey = KeychainStore.get(.googleVisionAPIKey)
        return settings
    }
}

// MARK: - Price Evidence & Links (stored on finds, shortlist and 7-day cache)

struct PriceLink: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var url: String
    var price: Double?
    var currency: String

    var validURL: URL? {
        guard let parsed = URL(string: url),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return parsed
    }

    var priceLabel: String? {
        guard let price, price > 0 else { return nil }
        let sym = currency == "CAD" ? "CA$" : "$"
        return "\(sym)\(Int(price.rounded()))"
    }
}

struct PriceEvidence: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Hashable, Sendable {
        case sold, asking, estimate

        var badge: String {
            switch self {
            case .sold: return "SOLD"
            case .asking: return "ASKING"
            case .estimate: return "ESTIMATE"
            }
        }
    }

    var kind: Kind
    var source: String
    var currency: String
    var median: Double
    var low: Double
    var high: Double
    var sampleCount: Int
    var activeCount: Int?
    var soldCount90d: Int?
    var medianDaysSinceSale: Double?
    var sellThroughRate: Double?
    var date: Date
    var links: [PriceLink]

    var currencySymbol: String { currency == "CAD" ? "CA$" : "$" }

    /// Compact range for UI and logs, e.g. "CA$55–70 SOLD"
    var displayRange: String {
        let lo = Int(low.rounded())
        let hi = Int(high.rounded())
        let range = (hi > lo + 2) ? "\(currencySymbol)\(lo)–\(hi)" : "\(currencySymbol)\(Int(median.rounded()))"
        return "\(range) \(kind.badge)"
    }

    /// Plain-English summary for Settings details (e.g. "SoldFetch · 14 sold in 90d · 64% sell-through")
    var detailLine: String {
        var parts = [source]
        if let sold = soldCount90d, sold > 0 {
            parts.append("\(sold) sold (90d)")
        } else if sampleCount > 0 {
            parts.append("\(sampleCount) comps")
        }
        if let active = activeCount {
            parts.append("\(active) active")
        }
        if let str = sellThroughRate {
            parts.append("\(Int((str * 100).rounded()))% STR")
        }
        if let days = medianDaysSinceSale {
            parts.append("median \(Int(days.rounded()))d ago")
        }
        return parts.joined(separator: " · ")
    }

    /// Sell-through speed phrase (based on Nerdwright STR bands: 60%+ fast, 50-59% healthy, 30-49% slower, <30% slow)
    var speedPhrase: String? {
        if let str = sellThroughRate {
            if str >= 0.60 { return "they sell fast" }
            if str >= 0.50 { return "steady demand" }
            if str >= 0.30 { return "slower mover" }
            return "slow seller"
        }
        if let days = medianDaysSinceSale, let sold = soldCount90d {
            if sold >= 8 && days <= 21 { return "they sell fast" }
            if sold <= 2 && days > 45 { return "slow seller" }
        }
        if let active = activeCount, kind == .asking {
            if active >= 60 { return "lots of competition" }
            if active <= 8 && sampleCount > 0 { return "few listed" }
        }
        return nil
    }

    /// Always states what kind of price it is: "sold for about…", "listed around…", or "my estimate is…"
    var spokenPrice: String {
        let lo = Int(low.rounded())
        let hi = Int(high.rounded())
        let mid = Int(median.rounded())
        let amount = (hi > lo + 3) ? "about \(lo) to \(hi)" : "about \(mid)"
        switch kind {
        case .sold: return "sold for \(amount) on eBay recently"
        case .asking: return "listed around \(amount) on eBay"
        case .estimate: return "my estimate is \(amount)"
        }
    }
}

// MARK: - Trimmed Statistics (adapted from resell-agent, MIT)

enum PriceStats {
    struct Summary: Sendable {
        let median: Double
        let low: Double
        let high: Double
        let count: Int
    }

    /// Drops the extreme 10% on each side (when sample >= 5) to filter outlier/lot listings,
    /// then computes median and 25th–75th percentile range.
    static func trimmed(_ raw: [Double]) -> Summary? {
        let positive = raw.filter { $0.isFinite && $0 > 0 }.sorted()
        guard !positive.isEmpty else { return nil }
        let pool: [Double]
        if positive.count >= 5 {
            let lo = percentile(sorted: positive, p: 0.10)
            let hi = percentile(sorted: positive, p: 0.90)
            let cut = positive.filter { $0 >= lo && $0 <= hi }
            pool = cut.isEmpty ? positive : cut
        } else {
            pool = positive
        }
        let med = median(sorted: pool)
        let q25 = percentile(sorted: pool, p: 0.25)
        let q75 = percentile(sorted: pool, p: 0.75)
        return Summary(median: med, low: q25, high: q75, count: positive.count)
    }

    static func median(sorted xs: [Double]) -> Double {
        guard !xs.isEmpty else { return 0 }
        let mid = xs.count / 2
        return xs.count % 2 == 1 ? xs[mid] : (xs[mid - 1] + xs[mid]) / 2.0
    }

    static func percentile(sorted xs: [Double], p: Double) -> Double {
        guard !xs.isEmpty else { return 0 }
        let idx = min(xs.count - 1, max(0, Int((p * Double(xs.count - 1)).rounded())))
        return xs[idx]
    }
}

// MARK: - Programmatic Smarter Verdict (Part C)

enum VerdictCall: String, Codable, Hashable, Sendable {
    case grabIt = "GRAB IT"
    case maybe = "MAYBE"
    case skip = "SKIP"

    var spoken: String {
        switch self {
        case .grabIt: return "Grab it."
        case .maybe: return "Maybe."
        case .skip: return "Skip it."
        }
    }
}

struct PriceVerdict: Sendable {
    struct Input: Sendable {
        var brand: String = ""
        var item: String = ""
        var color: String = ""
        var quality: String = ""
        var conditionWarning: String = ""
        /// Condition grade A–F from quick scan or guided inspection (Upgrade 11)
        var conditionGrade: String = ""
        var isGoodFadeWorkwear: Bool = false
        var compsAlreadyConditionMatched: Bool = false
        var isRarePiece: Bool = false
        var soldEvidence: PriceEvidence?
        var askingEvidence: PriceEvidence?
        var claudeLow: Double?
        var claudeHigh: Double?
        var thriftTagPrice: Double?
        var minResale: Int = 25
        var budgetPerItem: Int = 0
        var fitsUser: Bool?
        var profileScore: Double?
        var likedHint: String?
        var currency: String = "CAD"
    }

    struct Result: Sendable {
        let call: VerdictCall
        let reason: String
        let evidence: PriceEvidence

        /// Concise spoken verdict (<= ~20 words), always naming sold / asking / estimate.
        func spokenLine(prefix: String = "", brand: String, item: String, color: String = "",
                        location: String? = nil, passed: Bool = false, likedHint: String? = nil) -> String {
            let subjectParts = [brand, item].filter { !$0.isEmpty }
            let subject = subjectParts.isEmpty ? "item" : subjectParts.joined(separator: " ")
            let colorTail = color.isEmpty ? "" : ", \(color)"
            let whereTail: String
            if let loc = location, !loc.isEmpty {
                let low = loc.lowercased()
                whereTail = (low.hasPrefix("on ") || low.hasPrefix("in ")) ? " \(loc)" : " on the \(loc)"
            } else {
                whereTail = ""
            }
            let headBody: String
            if passed {
                headBody = "you passed \(subject)\(colorTail)\(whereTail)."
            } else {
                headBody = "\(subject)\(colorTail)\(whereTail)."
            }
            let head: String
            if prefix.isEmpty {
                head = headBody.prefix(1).uppercased() + headBody.dropFirst()
            } else {
                head = "\(prefix)\(headBody)"
            }

            let pricePart = evidence.spokenPrice.prefix(1).uppercased() + evidence.spokenPrice.dropFirst()
            let speed = evidence.speedPhrase.map { ", \($0)" } ?? ""
            let middle = "\(pricePart)\(speed)."
            if let likedHint, !likedHint.isEmpty {
                return "\(head) \(likedHint) \(middle) \(call.spoken)"
            }
            return "\(head) \(middle) \(call.spoken)"
        }
    }

    private static let fatalWarnings = ["fake", "counterfeit", "repro", "replica", "crumbling", "hole", "rip", "torn", "broken zipper", "heavy stain"]
    private static let minorWarnings = ["stain", "pilling", "wear", "youth", "kids", "heel drag", "sweatband", "scuff", "faded"]

    /// Combines sold comps, active asks, sell-through, condition, profile fit, budget and thrift tag price
    /// into a consistent GRAB IT / MAYBE / SKIP verdict in code.
    static func evaluate(_ input: Input) -> Result {
        // 1. Merge evidence (prefer sold > asking > Claude estimate) and compute sell-through rate.
        let soldCount = input.soldEvidence?.soldCount90d ?? (input.soldEvidence?.sampleCount)
        let activeCount = input.askingEvidence?.activeCount ?? input.soldEvidence?.activeCount
        let str: Double?
        if let s = soldCount, let a = activeCount, (s + a) > 0 {
            str = Double(s) / Double(s + a)
        } else {
            str = input.soldEvidence?.sellThroughRate
        }

        let mergedLinks = deduplicateLinks((input.soldEvidence?.links ?? []) + (input.askingEvidence?.links ?? []))
        var evidence: PriceEvidence
        var anchorValue: Double

        if var sold = input.soldEvidence, sold.sampleCount >= 1, sold.median > 0 {
            sold.activeCount = activeCount
            sold.soldCount90d = soldCount
            sold.sellThroughRate = str
            sold.links = mergedLinks
            evidence = sold
            anchorValue = sold.median
        } else if var asking = input.askingEvidence, asking.sampleCount >= 1, asking.median > 0 {
            asking.activeCount = activeCount
            asking.sellThroughRate = str
            asking.links = mergedLinks
            evidence = asking
            // Active asking prices run above realized sales – 15% haircut (resell-agent)
            anchorValue = asking.median * 0.85
        } else {
            let lo = input.claudeLow ?? input.claudeHigh ?? 0
            let hi = input.claudeHigh ?? input.claudeLow ?? lo
            let mid = (lo + hi) / 2.0
            evidence = PriceEvidence(
                kind: .estimate,
                source: "Claude estimate",
                currency: input.currency,
                median: mid,
                low: lo,
                high: hi,
                sampleCount: 0,
                activeCount: activeCount,
                soldCount90d: nil,
                medianDaysSinceSale: nil,
                sellThroughRate: str,
                date: Date(),
                links: mergedLinks
            )
            anchorValue = mid
        }

        // Upgrade 11 Part D: apply editable condition multiplier (no double-discount if comps already match or good workwear fade)
        let parsedGrade = ConditionGrade.parse(input.conditionGrade)
        if parsedGrade != .unknown && !input.compsAlreadyConditionMatched && !input.isGoodFadeWorkwear {
            let factor = ConditionMultipliers.load().factor(for: parsedGrade)
            if factor < 0.99 {
                anchorValue *= factor
                evidence.median *= factor
                evidence.low *= factor
                evidence.high *= factor
                if !evidence.source.contains("Grade") {
                    evidence.source += " · Grade \(parsedGrade.rawValue) adjusted"
                }
            }
        }

        // 2. Check condition / fake risk and personal budget
        let warningLower = input.conditionWarning.lowercased()
        let hasFatalFlaw = Self.fatalWarnings.contains { warningLower.contains($0) }
        let hasMinorFlaw = Self.minorWarnings.contains { warningLower.contains($0) }
        if warningLower.contains("fake") || warningLower.contains("counterfeit") || warningLower.contains("replica") {
            return Result(call: .skip, reason: "possible counterfeit risk", evidence: evidence)
        }

        if let tag = input.thriftTagPrice, tag > 0, input.budgetPerItem > 0, tag > Double(input.budgetPerItem) {
            return Result(call: .maybe, reason: "over your \(evidence.currencySymbol)\(input.budgetPerItem) budget", evidence: evidence)
        }

        let minResale = Double(max(input.minResale, 1))
        let slowSeller: Bool = {
            if let str { return str < 0.30 }
            if let days = evidence.medianDaysSinceSale, let s = soldCount { return s <= 2 && days > 45 }
            if evidence.kind == .asking, let a = activeCount { return a >= 50 }
            return false
        }()
        let goodSellThrough: Bool = {
            if let str { return str >= 0.50 }
            if let days = evidence.medianDaysSinceSale, let s = soldCount { return s >= 5 && days <= 30 }
            return !slowSeller
        }()

        var call: VerdictCall
        var reason: String

        if let tag = input.thriftTagPrice, tag > 0 {
            // Tagged price rules (Nerdwright tiered multiple + sell-through)
            let multiple = anchorValue / tag
            let margin = anchorValue - tag
            let strongMultiple = (tag < 20 && multiple >= 3.0 && margin >= 15)
                || (tag >= 20 && multiple >= 2.0 && margin >= 25)

            switch evidence.kind {
            case .sold:
                if strongMultiple && anchorValue >= minResale {
                    if slowSeller {
                        if margin >= minResale * 2.0 {
                            call = .grabIt
                            reason = "high margin offsets slow sell-through"
                        } else {
                            call = .maybe
                            reason = "good margin but slow sell-through"
                        }
                    } else {
                        call = .grabIt
                        reason = goodSellThrough ? "3x+ sold comps and good sell-through" : "solid sold comps vs tag price"
                    }
                } else if multiple >= 2.0 && anchorValue >= minResale * 0.85 {
                    call = .maybe
                    reason = "modest margin on sold comps"
                } else {
                    call = .skip
                    reason = "too close to sold price"
                }
            case .asking:
                if strongMultiple && !slowSeller && multiple >= 4.0 && anchorValue >= minResale * 1.25 {
                    call = .grabIt
                    reason = "strong asking comps and low competition"
                } else if multiple >= 2.2 && anchorValue >= minResale {
                    call = .maybe
                    reason = slowSeller ? "asking prices only and slow demand" : "asking prices only, verify solds"
                } else {
                    call = .skip
                    reason = "asking prices too low for tag price"
                }
            case .estimate:
                if strongMultiple && anchorValue >= minResale {
                    call = .maybe
                    reason = "estimate only, looks promising"
                } else {
                    call = .skip
                    reason = "estimated resale too low"
                }
            }
        } else {
            // No thrift tag price visible (rack scan / bins)
            if anchorValue <= 0 {
                return Result(call: .skip, reason: "no price signal", evidence: evidence)
            }
            if anchorValue < minResale {
                // In Stylist mode, a great personal fit or liked match can still be a MAYBE
                if input.fitsUser == true && ((input.profileScore ?? 0) >= 0.8 || input.likedHint != nil) {
                    return Result(call: .maybe, reason: "below resale floor but strong personal match", evidence: evidence)
                }
                return Result(call: .skip, reason: "below your \(evidence.currencySymbol)\(input.minResale) minimum", evidence: evidence)
            }

            switch evidence.kind {
            case .sold:
                if slowSeller {
                    if anchorValue >= minResale * 2.0 {
                        call = .grabIt
                        reason = "high sold value despite slower demand"
                    } else {
                        call = .maybe
                        reason = "meets minimum but slow sell-through"
                    }
                } else {
                    call = .grabIt
                    reason = goodSellThrough ? "strong sold comps and healthy demand" : "solid sold comps"
                }
            case .asking:
                if slowSeller || anchorValue < minResale * 1.35 {
                    call = .maybe
                    reason = slowSeller ? "asking prices only and high competition" : "asking prices only"
                } else {
                    call = .grabIt
                    reason = "strong asking range and manageable competition"
                }
            case .estimate:
                if anchorValue >= minResale * 1.25 || input.likedHint != nil {
                    call = .grabIt
                    reason = "estimated above minimum resale"
                } else {
                    call = .maybe
                    reason = "estimate near your minimum"
                }
            }
        }

        // 3. Apply condition flaw & grade downgrades (Upgrade 11 Part D)
        if parsedGrade == .D || parsedGrade == .F {
            if !input.isRarePiece {
                call = .skip
                reason = "grade \(parsedGrade.rawValue) condition — skip unless rare"
            } else if call == .grabIt {
                call = .maybe
                reason = "grade \(parsedGrade.rawValue) rare piece — verify repairability"
            }
        } else if parsedGrade == .C && call == .grabIt {
            let tagStillClears = input.thriftTagPrice.map { $0 > 0 && (anchorValue / $0) >= 3.0 && (anchorValue - $0) >= 20 } ?? false
            if !tagStillClears {
                call = .maybe
                reason = "grade C condition — margin reduced"
            }
        }
        if hasFatalFlaw {
            call = call == .grabIt ? .maybe : .skip
            reason = "check condition: \(input.conditionWarning)"
        } else if hasMinorFlaw && call == .grabIt && evidence.kind != .sold {
            call = .maybe
            reason = "check condition: \(input.conditionWarning)"
        }

        return Result(call: call, reason: reason, evidence: evidence)
    }

    /// Parses a numeric range like "about $40-60" or "CA$55–70" into (low, high).
    static func parseRange(_ text: String) -> (low: Double, high: Double)? {
        let numbers = text.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted)
            .compactMap { Double($0) }
            .filter { $0 > 0 && $0 < 100_000 }
        guard let first = numbers.first else { return nil }
        let second = numbers.dropFirst().first ?? first
        return (min(first, second), max(first, second))
    }

    private static func deduplicateLinks(_ links: [PriceLink]) -> [PriceLink] {
        var seen = Set<String>()
        var out: [PriceLink] = []
        for link in links where !link.url.isEmpty && seen.insert(link.url).inserted {
            out.append(link)
            if out.count >= 6 { break }
        }
        return out
    }
}
