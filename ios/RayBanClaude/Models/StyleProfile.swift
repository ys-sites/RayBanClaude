import Foundation
import UIKit
import CoreImage

// MARK: - Style profile (learns as you go, stays on this iPhone)

enum FitPreference: String, Codable, CaseIterable, Identifiable {
    case unset, slim, regular, relaxed, oversized

    var id: String { rawValue }
    var label: String { self == .unset ? "Not set" : rawValue.capitalized }
}

enum Undertone: String, Codable, CaseIterable, Identifiable {
    case unset, warm, cool, neutral

    var id: String { rawValue }
    var label: String { self == .unset ? "Not set" : rawValue.capitalized }
}

/// A learned preference. One comment nudges it, a repeated comment (or "never" / "always",
/// or typing it in Settings) makes it stick.
struct LearnedTerm: Codable, Identifiable, Hashable {
    var id = UUID()
    var term: String
    var count: Int = 1
    var firm: Bool = false

    init(id: UUID = UUID(), term: String, count: Int = 1, firm: Bool = false) {
        self.id = id
        self.term = term
        self.count = count
        self.firm = firm
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decodeIfPresent(UUID.self, forKey: .id)) ?? UUID()
        term = try c.decode(String.self, forKey: .term)
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 1
        firm = try c.decodeIfPresent(Bool.self, forKey: .firm) ?? false
    }

    var isSettled: Bool { firm || count >= StyleProfile.settleCount }

    /// Plain English for Settings
    var strengthLabel: String {
        if firm { return "for sure" }
        return count >= StyleProfile.settleCount ? "said \(count) times" : "mentioned once"
    }
}

struct ColorSwatch: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var hex: String

    enum CodingKeys: String, CodingKey { case name, hex }

    init(name: String, hex: String) {
        self.name = name
        self.hex = hex
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = UUID()
        name = try c.decode(String.self, forKey: .name)
        hex = try c.decodeIfPresent(String.self, forKey: .hex) ?? ""
    }
}

struct StyleProfile: Codable, Equatable {
    /// Mentions after which a learned preference counts fully
    static let settleCount = 2
    /// Longest list kept per preference kind
    static let maxTerms = 30
    /// Terms per list that go into the prompt summary
    private static let summaryTerms = 8
    /// The summary stays concise for cached prompts
    private static let maxSummaryLength = 1_650

    var sizeTops = "M (fitted) / L (relaxed)"
    var sizeJacket = ""
    var pantsWaist = "32"
    var pantsInseam = ""
    /// Pants size starts uncertain ("still learning your pants size") until confirmed twice by feedback
    var pantsSizeConfirmedCount = 0
    var sizeShoes = ""
    var isPantsSizeConfirmed: Bool { pantsSizeConfirmedCount >= Self.settleCount }
    /// Flaw tolerances learned from user comments ("I don't mind pilling", "stain comes out easy")
    var flawTolerances: [LearnedTerm] = []
    var fitTops: FitPreference = .unset
    var fitPants: FitPreference = .unset
    var fitJackets: FitPreference = .unset
    var bodyNotes = ""
    var undertone: Undertone = .unset
    var colorSeason = ""
    var contrastLevel = ""
    var bestNeutrals: [String] = []
    var bestColorSwatches: [ColorSwatch] = []
    var colorsSuit: [LearnedTerm] = []
    var colorsAvoid: [LearnedTerm] = []
    var brandsLove: [LearnedTerm] = []
    var brandsMeh: [LearnedTerm] = []
    /// e.g. "Uniqlo runs small for me"
    var brandNotes: [LearnedTerm] = []
    var stylesLike: [LearnedTerm] = []
    var stylesDislike: [LearnedTerm] = []
    /// US/CAD dollars per item, 0 = no limit
    var budgetPerItem = 0
    /// Plain-English summary of current wardrobe + target directions + main occasions
    var currentStyleSummary = ""
    var styleDirections: [String] = []
    var occasions: [String] = []

    var pantsSize: String {
        switch (pantsWaist.isEmpty, pantsInseam.isEmpty) {
        case (false, false): return "\(pantsWaist)x\(pantsInseam)"
        case (false, true): return pantsWaist
        case (true, false): return "inseam \(pantsInseam)"
        case (true, true): return ""
        }
    }

    var isEmpty: Bool { summary.isEmpty }

    // MARK: Learning

    enum TermList: String, CaseIterable {
        case colorsSuit, colorsAvoid, brandsLove, brandsMeh, brandNotes, stylesLike, stylesDislike

        var keyPath: WritableKeyPath<StyleProfile, [LearnedTerm]> {
            switch self {
            case .colorsSuit: return \.colorsSuit
            case .colorsAvoid: return \.colorsAvoid
            case .brandsLove: return \.brandsLove
            case .brandsMeh: return \.brandsMeh
            case .brandNotes: return \.brandNotes
            case .stylesLike: return \.stylesLike
            case .stylesDislike: return \.stylesDislike
            }
        }

        /// Saying the opposite weakens the other list
        var opposite: TermList? {
            switch self {
            case .colorsSuit: return .colorsAvoid
            case .colorsAvoid: return .colorsSuit
            case .brandsLove: return .brandsMeh
            case .brandsMeh: return .brandsLove
            case .stylesLike: return .stylesDislike
            case .stylesDislike: return .stylesLike
            case .brandNotes: return nil
            }
        }

        var title: String {
            switch self {
            case .colorsSuit: return "Colors that suit me"
            case .colorsAvoid: return "Colors to avoid"
            case .brandsLove: return "Brands I love"
            case .brandsMeh: return "Brands I don't care about"
            case .brandNotes: return "Brand fit notes"
            case .stylesLike: return "Styles I like"
            case .stylesDislike: return "Styles I dislike"
            }
        }
    }

    /// One mention: count +1 (or firm at once); the same term on the opposite list loses weight.
    mutating func learn(_ rawTerm: String, in list: TermList, firm: Bool) {
        let term = rawTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return }
        let key = term.lowercased()
        if let opposite = list.opposite {
            var other = self[keyPath: opposite.keyPath]
            if let index = other.firstIndex(where: { $0.term.lowercased() == key }) {
                if firm || !other[index].firm { other[index].count -= 1 }
                if firm || other[index].count <= 0 { other.remove(at: index) }
            }
            self[keyPath: opposite.keyPath] = other
        }
        var terms = self[keyPath: list.keyPath]
        if let index = terms.firstIndex(where: { $0.term.lowercased() == key }) {
            terms[index].count += 1
            terms[index].firm = terms[index].firm || firm
        } else {
            terms.append(LearnedTerm(term: term, firm: firm))
        }
        if terms.count > Self.maxTerms {
            // Drop the weakest, oldest entry
            if let weakest = terms.indices.min(by: { (terms[$0].firm ? 1 : 0, terms[$0].count) < (terms[$1].firm ? 1 : 0, terms[$1].count) }) {
                terms.remove(at: weakest)
            }
        }
        self[keyPath: list.keyPath] = terms
    }

    // MARK: Prompt summary (compact, no image or web content – only what the user said or typed)

    var summary: String {
        var lines: [String] = []
        var sizes: [String] = []
        if !sizeTops.isEmpty { sizes.append("tops \(sizeTops)") }
        if !sizeJacket.isEmpty { sizes.append("jacket \(sizeJacket)") }
        if !pantsSize.isEmpty {
            sizes.append("pants \(pantsSize)" + (isPantsSizeConfirmed ? "" : " (tentative, still learning)"))
        }
        if !sizeShoes.isEmpty { sizes.append("shoes \(sizeShoes)") }
        if !sizes.isEmpty { lines.append("Sizes: " + sizes.joined(separator: ", ") + ".") }
        var fits: [String] = []
        if fitTops != .unset { fits.append("\(fitTops.rawValue) tops") }
        if fitPants != .unset { fits.append("\(fitPants.rawValue) pants") }
        if fitJackets != .unset { fits.append("\(fitJackets.rawValue) jackets") }
        if !fits.isEmpty { lines.append("Preferred fit: " + fits.joined(separator: ", ") + ".") }
        let body = bodyNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { lines.append("Build: " + String(body.prefix(140)) + ".") }
        if undertone != .unset { lines.append("Skin undertone: \(undertone.rawValue).") }
        if !colorSeason.isEmpty || !contrastLevel.isEmpty {
            let parts = [colorSeason, contrastLevel.isEmpty ? "" : "\(contrastLevel) contrast"].filter { !$0.isEmpty }
            lines.append("Color analysis: " + parts.joined(separator: ", ") + ".")
        }
        if !bestNeutrals.isEmpty { lines.append("Best neutrals: " + bestNeutrals.prefix(6).joined(separator: ", ") + ".") }
        lines.append(contentsOf: [
            Self.line("Colors that suit them", colorsSuit),
            Self.line("Colors to avoid", colorsAvoid),
            Self.line("Brands they love", brandsLove),
            Self.line("Brands they don't care about", brandsMeh),
            Self.line("Brand fit notes", brandNotes),
            Self.line("Styles they like", stylesLike),
            Self.line("Styles they dislike (never recommend)", stylesDislike),
        ].compactMap { $0 })
        if !currentStyleSummary.isEmpty { lines.append("Current wardrobe: " + String(currentStyleSummary.prefix(240))) }
        if !styleDirections.isEmpty {
            lines.append("Target style directions: " + styleDirections.prefix(3).joined(separator: " | "))
        }
        if !occasions.isEmpty { lines.append("Main occasions: " + occasions.prefix(3).joined(separator: "; ") + ".") }
        if budgetPerItem > 0 { lines.append("Budget: up to $\(budgetPerItem) per item.") }
        return String(lines.joined(separator: "\n").prefix(Self.maxSummaryLength))
    }

    /// Spoken read-back for "Read my style back to me."
    var spokenReadBack: String {
        var parts: [String] = []
        if !colorSeason.isEmpty {
            parts.append("Your palette leans \(colorSeason)")
        } else if undertone != .unset {
            parts.append("Your undertone is \(undertone.rawValue)")
        }
        let goodColors = colorsSuit.prefix(4).map(\.term)
        if !goodColors.isEmpty {
            parts.append("best colors near your face include \(goodColors.joined(separator: ", "))")
        }
        let likes = stylesLike.prefix(4).map(\.term)
        if !likes.isEmpty {
            parts.append("you're building toward \(likes.joined(separator: ", "))")
        }
        let dislikes = stylesDislike.prefix(2).map(\.term)
        if !dislikes.isEmpty {
            parts.append("while steering clear of \(dislikes.joined(separator: " and "))")
        }
        if parts.isEmpty {
            return "We haven't set up your style profile yet, sir. You can import your profile in Settings or say set up my style profile."
        }
        return "Certainly, sir. " + parts.joined(separator: "; ") + "."
    }

    private static func line(_ title: String, _ terms: [LearnedTerm]) -> String? {
        let sorted = terms.sorted { ($0.isSettled ? 1 : 0, $0.count) > ($1.isSettled ? 1 : 0, $1.count) }
        let settled = sorted.filter(\.isSettled).prefix(summaryTerms).map(\.term)
        let slight = sorted.filter { !$0.isSettled }.prefix(summaryTerms / 2).map(\.term)
        guard !settled.isEmpty || !slight.isEmpty else { return nil }
        var text = "\(title): " + (settled.isEmpty ? "" : settled.joined(separator: ", "))
        if !slight.isEmpty {
            text += (settled.isEmpty ? "" : "; ") + "slight: " + slight.joined(separator: ", ")
        }
        return text + "."
    }
}

extension StyleProfile {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StyleProfile()
        sizeTops = try c.decodeIfPresent(String.self, forKey: .sizeTops) ?? d.sizeTops
        sizeJacket = try c.decodeIfPresent(String.self, forKey: .sizeJacket) ?? d.sizeJacket
        pantsWaist = try c.decodeIfPresent(String.self, forKey: .pantsWaist) ?? d.pantsWaist
        pantsInseam = try c.decodeIfPresent(String.self, forKey: .pantsInseam) ?? d.pantsInseam
        pantsSizeConfirmedCount = try c.decodeIfPresent(Int.self, forKey: .pantsSizeConfirmedCount) ?? d.pantsSizeConfirmedCount
        sizeShoes = try c.decodeIfPresent(String.self, forKey: .sizeShoes) ?? d.sizeShoes
        flawTolerances = try c.decodeIfPresent([LearnedTerm].self, forKey: .flawTolerances) ?? []
        fitTops = (try? c.decodeIfPresent(FitPreference.self, forKey: .fitTops)) ?? d.fitTops
        fitPants = (try? c.decodeIfPresent(FitPreference.self, forKey: .fitPants)) ?? d.fitPants
        fitJackets = (try? c.decodeIfPresent(FitPreference.self, forKey: .fitJackets)) ?? d.fitJackets
        bodyNotes = try c.decodeIfPresent(String.self, forKey: .bodyNotes) ?? d.bodyNotes
        undertone = (try? c.decodeIfPresent(Undertone.self, forKey: .undertone)) ?? d.undertone
        colorSeason = try c.decodeIfPresent(String.self, forKey: .colorSeason) ?? d.colorSeason
        contrastLevel = try c.decodeIfPresent(String.self, forKey: .contrastLevel) ?? d.contrastLevel
        bestNeutrals = try c.decodeIfPresent([String].self, forKey: .bestNeutrals) ?? []
        bestColorSwatches = try c.decodeIfPresent([ColorSwatch].self, forKey: .bestColorSwatches) ?? []
        colorsSuit = try c.decodeIfPresent([LearnedTerm].self, forKey: .colorsSuit) ?? []
        colorsAvoid = try c.decodeIfPresent([LearnedTerm].self, forKey: .colorsAvoid) ?? []
        brandsLove = try c.decodeIfPresent([LearnedTerm].self, forKey: .brandsLove) ?? []
        brandsMeh = try c.decodeIfPresent([LearnedTerm].self, forKey: .brandsMeh) ?? []
        brandNotes = try c.decodeIfPresent([LearnedTerm].self, forKey: .brandNotes) ?? []
        stylesLike = try c.decodeIfPresent([LearnedTerm].self, forKey: .stylesLike) ?? []
        stylesDislike = try c.decodeIfPresent([LearnedTerm].self, forKey: .stylesDislike) ?? []
        budgetPerItem = try c.decodeIfPresent(Int.self, forKey: .budgetPerItem) ?? d.budgetPerItem
        currentStyleSummary = try c.decodeIfPresent(String.self, forKey: .currentStyleSummary) ?? d.currentStyleSummary
        styleDirections = try c.decodeIfPresent([String].self, forKey: .styleDirections) ?? []
        occasions = try c.decodeIfPresent([String].self, forKey: .occasions) ?? []
    }
}

// MARK: - Import my-colors.json (Upgrade 6, Part B) & my-style-profile.json

struct ColorsImportFile: Codable {
    struct NamedColor: Codable {
        var name: String
        var hex: String?
        var role: String?
        var reason: String?
    }

    var undertone: String?
    var contrastLevel: String?
    var season: String?
    var bestNeutrals: [NamedColor]?
    var bestColors: [NamedColor]?
    var colorsToAvoid: [NamedColor]?

    static func read(from url: URL) throws -> ColorsImportFile {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ColorsImportFile.self, from: data)
    }

    func apply(to profile: inout StyleProfile) {
        if let raw = undertone?.lowercased(), let parsed = Undertone(rawValue: raw) {
            profile.undertone = parsed
        }
        if let season, !season.isEmpty { profile.colorSeason = String(season.prefix(90)) }
        if let contrastLevel, !contrastLevel.isEmpty { profile.contrastLevel = String(contrastLevel.prefix(40)) }
        if let neutrals = bestNeutrals {
            profile.bestNeutrals = neutrals.map { String($0.name.prefix(40)) }
        }
        if let best = bestColors {
            profile.bestColorSwatches = best.map { ColorSwatch(name: String($0.name.prefix(40)), hex: String(($0.hex ?? "").prefix(12))) }
            for entry in best {
                profile.learn(String(entry.name.prefix(40)), in: .colorsSuit, firm: true)
            }
        }
        if let avoid = colorsToAvoid {
            for entry in avoid {
                profile.learn(String(entry.name.prefix(40)), in: .colorsAvoid, firm: true)
            }
        }
    }
}

struct StyleProfileImportFile: Codable {
    struct WardrobeSeed: Codable {
        var name: String
        var category: String
        var colors: [String]?
        var pattern: String?
        var material: String?
        var styleTags: [String]?
        var formality: Int?
        var season: String?
    }

    var profile: StyleProfile
    var observedWardrobe: [WardrobeSeed]?

    static func read(from url: URL) throws -> StyleProfileImportFile {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(StyleProfileImportFile.self, from: data)
    }

    func closetSeeds() -> [ClosetItem] {
        (observedWardrobe ?? []).map { seed in
            ClosetItem(
                name: String(seed.name.prefix(50)),
                category: ClosetItem.Category(rawValue: seed.category.lowercased()) ?? .top,
                colors: seed.colors ?? ["neutral"],
                pattern: seed.pattern ?? "solid",
                material: seed.material ?? "",
                styleTags: seed.styleTags ?? ["smart casual"],
                formality: min(max(seed.formality ?? 3, 1), 5),
                season: seed.season ?? "all-season"
            )
        }
    }
}

/// Keeps the profile in Application Support with full file protection (`.complete`: unreadable while
/// the iPhone is locked). Changes made while locked are saved as soon as the iPhone is unlocked.
@MainActor
final class StyleProfileStore: ObservableObject {
    struct UndoStep {
        let label: String
        let profile: StyleProfile
        let date: Date
    }

    @Published private(set) var profile = StyleProfile()
    @Published private(set) var undoStack: [UndoStep] = []

    private var loaded = false
    private var pendingSave = false
    private var unlockObserver: NSObjectProtocol?
    private static let maxUndo = 20
    /// Typing in one field counts as one change
    private static let coalesceWindow: TimeInterval = 10

    var lastChangeLabel: String? { undoStack.last?.label }

    init() {
        load()
        unlockObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.protectedDataAvailable() }
        }
    }

    /// Change the profile; the previous state can be restored with `undo()`.
    /// - Parameter coalesce: typing in one field – repeated changes within a few seconds are one undo step
    func update(_ label: String, coalesce: Bool = false, _ change: (inout StyleProfile) -> Void) {
        if !loaded { load() }
        // Stored profile not readable yet (iPhone locked since restart) – never overwrite it
        guard loaded else { return }
        var next = profile
        change(&next)
        guard next != profile else { return }
        let now = Date()
        if coalesce, let last = undoStack.last, last.label == label, now.timeIntervalSince(last.date) < Self.coalesceWindow {
            undoStack[undoStack.count - 1] = UndoStep(label: label, profile: last.profile, date: now)
        } else {
            undoStack.append(UndoStep(label: label, profile: profile, date: now))
            if undoStack.count > Self.maxUndo { undoStack.removeFirst() }
        }
        profile = next
        save()
    }

    func undo() {
        guard let step = undoStack.popLast() else { return }
        profile = step.profile
        save()
    }

    func replace(with imported: StyleProfile) {
        update("Import") { $0 = imported }
    }

    // MARK: Storage

    private var fileURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("StyleProfile", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("profile.json")
    }

    private func load() {
        guard let url = fileURL else { return }
        guard FileManager.default.fileExists(atPath: url.path) else {
            loaded = true
            return
        }
        // Locked iPhone (app started in the background): try again after unlocking – never overwrite
        guard let data = try? Data(contentsOf: url) else { return }
        if let decoded = try? JSONDecoder().decode(StyleProfile.self, from: data) { profile = decoded }
        loaded = true
    }

    private func save() {
        guard loaded else {
            pendingSave = true
            return
        }
        guard UIApplication.shared.isProtectedDataAvailable else {
            pendingSave = true
            return
        }
        guard let url = fileURL, let data = try? JSONEncoder().encode(profile) else { return }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            pendingSave = false
        } catch {
            print("[Style] Could not save the profile: \(error.localizedDescription)")
            pendingSave = true
        }
    }

    private func protectedDataAvailable() {
        if !loaded { load() }
        if pendingSave { save() }
    }
}

// MARK: - Stylist settings and shortlist

enum StylistAddress: String, Codable, CaseIterable, Identifiable {
    case sir, firstName, none

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sir: return "\"Sir\""
        case .firstName: return "My first name"
        case .none: return "Nothing"
        }
    }
}

enum ScanSpeed: String, Codable, CaseIterable, Identifiable {
    case onPause, continuous

    var id: String { rawValue }
    var label: String {
        switch self {
        case .onPause: return "On pause"
        case .continuous: return "Continuous (about 1 per second)"
        }
    }
    var shortLabel: String { self == .onPause ? "On pause" : "Continuous" }
}

enum Talkativeness: String, Codable, CaseIterable, Identifiable {
    case quiet, normal, chatty

    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Seconds between unprompted remarks
    var remarkGap: TimeInterval {
        switch self {
        case .quiet: return 40
        case .normal: return 20
        case .chatty: return 12
        }
    }

    /// Lowest score that is worth a remark
    var speakScore: Double {
        switch self {
        case .quiet: return 0.85
        case .normal: return 0.75
        case .chatty: return 0.65
        }
    }

    var quieter: Talkativeness { self == .chatty ? .normal : .quiet }
    var louder: Talkativeness { self == .quiet ? .normal : .chatty }
}

/// When Jarvis mentions resale prices in Stylist & Thrift remarks (Upgrade 8, Part A)
enum PriceMentionPolicy: String, Codable, CaseIterable, Identifiable {
    case always, whenWorthIt, never

    var id: String { rawValue }
    var label: String {
        switch self {
        case .always: return "Always"
        case .whenWorthIt: return "Only when worth it"
        case .never: return "Never"
        }
    }
}

struct StylistSettings: Codable, Equatable {
    var address: StylistAddress = .sir
    var firstName = ""
    var scanSpeed: ScanSpeed = .onPause
    var talkativeness: Talkativeness = .normal
    /// Items scoring at least this get a deeper check
    var searchScore = 0.75
    var searchCap = 15
    /// On by default (Upgrade 8): Jarvis mentions both standout style/quality AND honest labeled price
    var includeResaleInStylist = true
    var mentionPrices: PriceMentionPolicy = .always
    /// Kokoro voice of the persona ("" = the normal voice)
    var voice: String = KokoroVoiceOption.stylistDefaultId

    static let searchScoreRange: ClosedRange<Double> = 0.5...0.95
    static let searchCapRange: ClosedRange<Int> = 0...50

    /// "Sir, " / "Alex, " / "" in front of a remark
    var addressPrefix: String {
        switch address {
        case .sir: return "Sir, "
        case .firstName:
            let name = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "" : "\(name), "
        case .none: return ""
        }
    }

    /// "Noted, sir." / "Noted, Alex." / "Noted."
    func polite(_ text: String) -> String {
        switch address {
        case .sir: return "\(text), sir."
        case .firstName:
            let name = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "\(text)." : "\(text), \(name)."
        case .none: return "\(text)."
        }
    }

    var promptAddress: String {
        switch address {
        case .sir: return "Address the user as \"sir\"."
        case .firstName:
            let name = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "Don't use a form of address." : "Address the user by first name, \(name)."
        case .none: return "Don't use a form of address."
        }
    }
}

extension StylistSettings {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StylistSettings()
        address = (try? c.decodeIfPresent(StylistAddress.self, forKey: .address)) ?? d.address
        firstName = try c.decodeIfPresent(String.self, forKey: .firstName) ?? d.firstName
        scanSpeed = (try? c.decodeIfPresent(ScanSpeed.self, forKey: .scanSpeed)) ?? d.scanSpeed
        talkativeness = (try? c.decodeIfPresent(Talkativeness.self, forKey: .talkativeness)) ?? d.talkativeness
        searchScore = try c.decodeIfPresent(Double.self, forKey: .searchScore) ?? d.searchScore
        searchCap = try c.decodeIfPresent(Int.self, forKey: .searchCap) ?? d.searchCap
        includeResaleInStylist = try c.decodeIfPresent(Bool.self, forKey: .includeResaleInStylist) ?? d.includeResaleInStylist
        mentionPrices = (try? c.decodeIfPresent(PriceMentionPolicy.self, forKey: .mentionPrices)) ?? d.mentionPrices
        voice = try c.decodeIfPresent(String.self, forKey: .voice) ?? d.voice
    }
}

struct ShortlistEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    /// One trip = one scan session
    var tripId: UUID
    var brand: String
    var item: String
    var color: String
    var location: String
    var resale: String
    var photoFile: String?
    /// Real or estimated market evidence and eBay links from Upgrade 4
    var priceEvidence: PriceEvidence?
    var verdictReason: String?

    var title: String {
        let text = [color, brand, item].filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? "Saved item" : text
    }
}

@MainActor
final class StylistStore: ObservableObject {
    @Published var settings: StylistSettings {
        didSet { if settings != oldValue { saveSettings() } }
    }
    @Published private(set) var shortlist: [ShortlistEntry] = []
    /// The current trip (set when a stylist scan starts)
    private(set) var tripId = UUID()

    private static let settingsKey = "RayBanClaudeStylistSettings"
    private static let thumbnailEdge: CGFloat = 512

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let decoded = try? JSONDecoder().decode(StylistSettings.self, from: data) {
            settings = decoded
        } else {
            settings = StylistSettings()
        }
        loadShortlist()
    }

    var tripEntries: [ShortlistEntry] { shortlist.filter { $0.tripId == tripId } }

    func startTrip() { tripId = UUID() }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: Self.settingsKey)
        }
    }

    private var directory: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("Shortlist", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexURL: URL? { directory?.appendingPathComponent("shortlist.json") }

    func photoURL(for entry: ShortlistEntry) -> URL? {
        guard let file = entry.photoFile else { return nil }
        return directory?.appendingPathComponent(file)
    }

    @discardableResult
    func add(brand: String, item: String, color: String, location: String, resale: String, photo: UIImage?,
             evidence: PriceEvidence? = nil, verdictReason: String? = nil) -> ShortlistEntry {
        var entry = ShortlistEntry(tripId: tripId, brand: brand, item: item, color: color, location: location,
                                   resale: resale, priceEvidence: evidence, verdictReason: verdictReason)
        if let photo, let dir = directory {
            let safePhoto = PrivacyImageProcessor.sanitizeForStorage(photo)
            if let jpeg = ImageTools.jpeg(safePhoto, maxEdge: Self.thumbnailEdge, quality: 0.7) {
                let file = "\(entry.id.uuidString).jpg"
                if (try? jpeg.write(to: dir.appendingPathComponent(file), options: .atomic)) != nil { entry.photoFile = file }
            }
        }
        shortlist.insert(entry, at: 0)
        saveShortlist()
        return entry
    }

    func clearTrip() {
        let removed = shortlist.filter { $0.tripId == tripId }
        removed.forEach { removePhoto($0) }
        shortlist.removeAll { $0.tripId == tripId }
        saveShortlist()
    }

    func delete(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where shortlist.indices.contains(index) {
            removePhoto(shortlist[index])
            shortlist.remove(at: index)
        }
        saveShortlist()
    }

    private func removePhoto(_ entry: ShortlistEntry) {
        if let url = photoURL(for: entry) { try? FileManager.default.removeItem(at: url) }
    }

    /// Backup import: entries that aren't here yet, with their photos
    func merge(_ entries: [ShortlistEntry], photos: [String: Data]) {
        let known = Set(shortlist.map(\.id))
        for var entry in entries where !known.contains(entry.id) {
            if let file = entry.photoFile, let data = photos[file], let dir = directory {
                if (try? data.write(to: dir.appendingPathComponent(file), options: .atomic)) == nil { entry.photoFile = nil }
            } else {
                entry.photoFile = nil
            }
            shortlist.append(entry)
        }
        shortlist.sort { $0.date > $1.date }
        saveShortlist()
    }

    private func loadShortlist() {
        guard let url = indexURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([ShortlistEntry].self, from: data) else { return }
        shortlist = decoded
    }

    private func saveShortlist() {
        guard let url = indexURL, let data = try? JSONEncoder().encode(shortlist) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - Backup: profile + shortlist + finds in one file

struct StyleBackup: Codable {
    static let formatName = "RayBanClaude style backup"
    var format = StyleBackup.formatName
    var version = 1
    var exported = Date()
    var profile: StyleProfile
    var stylist: StylistSettings
    var shortlist: [ShortlistEntry]
    var finds: [ThriftFind]
    /// On-device liked/bought reference items (optional so v1 backups still import cleanly)
    var likedItems: [LikedItem]?
    /// My Closet items (optional so older backups still import cleanly)
    var closetItems: [ClosetItem]?
    /// Photo file name → JPEG
    var photos: [String: Data]

    /// Larger files are refused
    static let maxImportBytes = 150 * 1_024 * 1_024
    private static let maxText = 200

    enum ImportError: LocalizedError {
        case tooLarge, unreadable, notABackup

        var errorDescription: String? {
            switch self {
            case .tooLarge: return "That file is too large to be a RayBan Claude backup."
            case .unreadable: return "That file could not be read."
            case .notABackup: return "That file is not a RayBan Claude style backup."
            }
        }
    }

    /// Decode and clean an imported file: only known photo names, only real images, short texts.
    static func read(from url: URL) throws -> StyleBackup {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxImportBytes else { throw ImportError.tooLarge }
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable }
        guard data.count <= maxImportBytes else { throw ImportError.tooLarge }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard var backup = try? decoder.decode(StyleBackup.self, from: data),
              backup.format == formatName else { throw ImportError.notABackup }
        backup.photos = backup.photos.filter { name, jpeg in
            isPhotoName(name) && UIImage(data: jpeg) != nil
        }
        backup.shortlist = backup.shortlist.map { entry in
            var clean = entry
            clean.brand = trim(entry.brand)
            clean.item = trim(entry.item)
            clean.color = trim(entry.color)
            clean.location = trim(entry.location)
            clean.resale = trim(entry.resale)
            if let file = entry.photoFile, !isPhotoName(file) { clean.photoFile = nil }
            return clean
        }
        backup.finds = backup.finds.map { find in
            var clean = find
            clean.brand = trim(find.brand)
            clean.item = trim(find.item)
            clean.resale = trim(find.resale)
            if let file = find.photoFile, !isPhotoName(file) { clean.photoFile = nil }
            return clean
        }
        if let liked = backup.likedItems {
            backup.likedItems = liked.map { item in
                var clean = item
                clean.brand = trim(item.brand)
                clean.item = trim(item.item)
                clean.color = trim(item.color)
                if let file = item.photoFile, !isPhotoName(file) { clean.photoFile = nil }
                return clean
            }
        }
        if let closet = backup.closetItems {
            backup.closetItems = closet.map { item in
                var clean = item
                clean.name = trim(item.name)
                clean.material = trim(item.material)
                clean.pattern = trim(item.pattern)
                if let file = item.photoFile, !isPhotoName(file) { clean.photoFile = nil }
                return clean
            }
        }
        return backup
    }

    /// Only "<UUID>.jpg" – no paths, nothing else
    static func isPhotoName(_ name: String) -> Bool {
        guard name.hasSuffix(".jpg") else { return false }
        return UUID(uuidString: String(name.dropLast(".jpg".count))) != nil
    }

    private static func trim(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxText))
    }

    /// Writes the backup to a temporary file for the share sheet (fully protected)
    func write() throws -> URL {
        let stamp = ISO8601DateFormatter().string(from: exported).prefix(10)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("RayBanClaude-style-backup-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
}

// MARK: - Small image helpers

enum ImageTools {
    private static let ciContext = CIContext()

    /// Bitmap of a frame – video frames may be backed by a CIImage instead of a CGImage
    static func cgImage(of image: UIImage) -> CGImage? {
        if let cgImage = image.cgImage { return cgImage }
        guard let ciImage = image.ciImage else { return nil }
        return ciContext.createCGImage(ciImage, from: ciImage.extent)
    }

    /// Downscale to `maxEdge` (long edge) and encode as JPEG
    static func jpeg(_ image: UIImage, maxEdge: CGFloat, quality: CGFloat) -> Data? {
        scaled(image, maxEdge: maxEdge).jpegData(compressionQuality: quality)
    }

    /// Renders `image` into an upright (`.up`) bitmap when `imageOrientation != .up` so pixel coordinates
    /// match visual top-left coordinates reliably across DAT frames, photos, and iPhone captures.
    static func normalizedUp(_ image: UIImage) -> UIImage {
        guard image.imageOrientation != .up, image.size.width > 0, image.size.height > 0 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
    }

    /// Rotates `image` in place by `degrees` (positive = counter-clockwise in CoreImage / clockwise visually)
    /// using Core Image while keeping the original canvas size. Fast and clipped cleanly to extent.
    static func rotateLevel(_ image: UIImage, degrees: Double) -> UIImage {
        let upright = normalizedUp(image)
        guard abs(degrees) > 0.01, let cg = cgImage(of: upright) else { return upright }
        let ci = CIImage(cgImage: cg)
        let extent = ci.extent
        let cx = extent.midX
        let cy = extent.midY
        // Core Image uses bottom-left Y-up coordinates: negate radians so positive degrees rotate clockwise visually
        let radians = CGFloat(-degrees * .pi / 180.0)
        let transform = CGAffineTransform(translationX: cx, y: cy)
            .rotated(by: radians)
            .translatedBy(x: -cx, y: -cy)
        let rotated = ci.transformed(by: transform).cropped(to: extent)
        guard let outCG = ciContext.createCGImage(rotated, from: extent) else { return upright }
        return UIImage(cgImage: outCG, scale: upright.scale, orientation: .up)
    }

    /// Crops to a window centered on normalized top-left `gaze`, sliding (never shrinking)
    /// when near edges, and respecting `imageOrientation`. Pass `fullWidth: true` to stretch
    /// horizontally across the entire glasses lens width while framing vertically at eye level.
    static func cropGaze(_ image: UIImage, gaze: CGPoint, fraction: CGFloat = 0.60, fullWidth: Bool = false) -> UIImage {
        let upright = normalizedUp(image)
        let (window, _) = CameraCalibration.gazeWindowRect(gaze: gaze, fraction: fraction, fullWidth: fullWidth)
        guard (window.width < 0.99 || window.height < 0.99), let cgImage = cgImage(of: upright) else { return upright }
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 64, h > 64 else { return upright }
        let rect = CGRect(
            x: (window.origin.x * w).rounded(),
            y: (window.origin.y * h).rounded(),
            width: min((window.width * w).rounded(), w),
            height: min((window.height * h).rounded(), h)
        )
        let clampedRect = CGRect(
            x: min(max(rect.origin.x, 0), max(0, w - rect.width)),
            y: min(max(rect.origin.y, 0), max(0, h - rect.height)),
            width: rect.width,
            height: rect.height
        )
        guard let cropped = cgImage.cropping(to: clampedRect) else { return upright }
        return UIImage(cgImage: cropped, scale: upright.scale, orientation: .up)
    }

    /// Full eye-level preparation: orient upright → apply IMU horizon roll correction (if fresh & > 3°)
    /// → crop to calibrated wide eye-level gaze window (never zoomed into the bottom of the frame).
    static func prepareEyeLevel(
        _ image: UIImage,
        mode: GazeTargetMode,
        calibration: CameraCalibration = CameraCalibration.currentSnapshot(),
        headRollDegrees: Double? = nil
    ) -> GazeCropResult {
        let upright = normalizedUp(image)
        let rollCorrection = CameraCalibration.effectiveRollCorrectionDegrees(
            headRollDegrees: headRollDegrees,
            rollOffsetDegrees: calibration.rollOffsetDegrees,
            enabled: calibration.rollCorrectionEnabled
        )
        let levelled = abs(rollCorrection) > 0.01 ? rotateLevel(upright, degrees: rollCorrection) : upright
        let gaze = calibration.gazePoint(for: mode)
        // Close-ups are capped at 60% so a tag or stitching detail stays readable
        // even when the wide eye-level crop is set to 78–80%.
        let fraction = mode == .closeUp ? min(calibration.cropFraction, 0.60) : calibration.cropFraction
        let (window, clampedHard) = CameraCalibration.gazeWindowRect(
            gaze: gaze,
            fraction: fraction,
            fullWidth: calibration.wideEyeLevel
        )
        let cropped = cropGaze(levelled, gaze: gaze, fraction: fraction, fullWidth: calibration.wideEyeLevel)
        return GazeCropResult(
            originalOriented: levelled,
            cropped: cropped,
            normalizedBox: window,
            wasClampedHard: clampedHard,
            rollAppliedDegrees: rollCorrection
        )
    }

    static func scaled(_ image: UIImage, maxEdge: CGFloat) -> UIImage {
        let longEdge = max(image.size.width, image.size.height)
        guard longEdge > maxEdge, longEdge > 0 else { return image }
        let scale = maxEdge / longEdge
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
