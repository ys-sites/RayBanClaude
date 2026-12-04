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

    var isSettled: Bool { firm || count >= StyleProfile.settleCount }

    /// Plain English for Settings
    var strengthLabel: String {
        if firm { return "for sure" }
        return count >= StyleProfile.settleCount ? "said \(count) times" : "mentioned once"
    }
}

struct StyleProfile: Codable, Equatable {
    /// Mentions after which a learned preference counts fully
    static let settleCount = 2
    /// Longest list kept per preference kind
    static let maxTerms = 30
    /// Terms per list that go into the prompt summary
    private static let summaryTerms = 8
    /// The summary stays well under ~300 tokens
    private static let maxSummaryLength = 1_100

    var sizeTops = ""
    var sizeJacket = ""
    var pantsWaist = ""
    var pantsInseam = ""
    var sizeShoes = ""
    var fitTops: FitPreference = .unset
    var fitPants: FitPreference = .unset
    var fitJackets: FitPreference = .unset
    var bodyNotes = ""
    var undertone: Undertone = .unset
    var colorsSuit: [LearnedTerm] = []
    var colorsAvoid: [LearnedTerm] = []
    var brandsLove: [LearnedTerm] = []
    var brandsMeh: [LearnedTerm] = []
    /// e.g. "Uniqlo runs small for me"
    var brandNotes: [LearnedTerm] = []
    var stylesLike: [LearnedTerm] = []
    var stylesDislike: [LearnedTerm] = []
    /// US dollars per item, 0 = no limit
    var budgetPerItem = 0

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
        if !pantsSize.isEmpty { sizes.append("pants \(pantsSize)") }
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
        lines.append(contentsOf: [
            Self.line("Colors that suit them", colorsSuit),
            Self.line("Colors to avoid", colorsAvoid),
            Self.line("Brands they love", brandsLove),
            Self.line("Brands they don't care about", brandsMeh),
            Self.line("Brand fit notes", brandNotes),
            Self.line("Styles they like", stylesLike),
            Self.line("Styles they dislike (never recommend)", stylesDislike),
        ].compactMap { $0 })
        if budgetPerItem > 0 { lines.append("Budget: up to $\(budgetPerItem) per item.") }
        return String(lines.joined(separator: "\n").prefix(Self.maxSummaryLength))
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
        sizeShoes = try c.decodeIfPresent(String.self, forKey: .sizeShoes) ?? d.sizeShoes
        fitTops = (try? c.decodeIfPresent(FitPreference.self, forKey: .fitTops)) ?? d.fitTops
        fitPants = (try? c.decodeIfPresent(FitPreference.self, forKey: .fitPants)) ?? d.fitPants
        fitJackets = (try? c.decodeIfPresent(FitPreference.self, forKey: .fitJackets)) ?? d.fitJackets
        bodyNotes = try c.decodeIfPresent(String.self, forKey: .bodyNotes) ?? d.bodyNotes
        undertone = (try? c.decodeIfPresent(Undertone.self, forKey: .undertone)) ?? d.undertone
        colorsSuit = try c.decodeIfPresent([LearnedTerm].self, forKey: .colorsSuit) ?? []
        colorsAvoid = try c.decodeIfPresent([LearnedTerm].self, forKey: .colorsAvoid) ?? []
        brandsLove = try c.decodeIfPresent([LearnedTerm].self, forKey: .brandsLove) ?? []
        brandsMeh = try c.decodeIfPresent([LearnedTerm].self, forKey: .brandsMeh) ?? []
        brandNotes = try c.decodeIfPresent([LearnedTerm].self, forKey: .brandNotes) ?? []
        stylesLike = try c.decodeIfPresent([LearnedTerm].self, forKey: .stylesLike) ?? []
        stylesDislike = try c.decodeIfPresent([LearnedTerm].self, forKey: .stylesDislike) ?? []
        budgetPerItem = try c.decodeIfPresent(Int.self, forKey: .budgetPerItem) ?? d.budgetPerItem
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

struct StylistSettings: Codable, Equatable {
    var address: StylistAddress = .sir
    var firstName = ""
    var scanSpeed: ScanSpeed = .continuous
    var talkativeness: Talkativeness = .normal
    /// Items scoring at least this get one web search for real sold prices
    var searchScore = 0.75
    var searchCap = 15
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
        if let photo, let dir = directory, let jpeg = ImageTools.jpeg(photo, maxEdge: Self.thumbnailEdge, quality: 0.7) {
            let file = "\(entry.id.uuidString).jpg"
            if (try? jpeg.write(to: dir.appendingPathComponent(file), options: .atomic)) != nil { entry.photoFile = file }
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
