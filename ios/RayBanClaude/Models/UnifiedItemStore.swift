import Foundation
import UIKit
import Vision

// MARK: - Unified Item Record (Upgrade 9 Part A: One source of truth across seen, finds, shortlist, basket, bought, closet, liked)

enum ItemStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case seen, flagged, shortlisted, inBasket, bought, putBack, inCloset

    var id: String { rawValue }

    var label: String {
        switch self {
        case .seen: return "Seen"
        case .flagged: return "Flagged"
        case .shortlisted: return "Shortlisted"
        case .inBasket: return "In basket"
        case .bought: return "Bought"
        case .putBack: return "Put back"
        case .inCloset: return "In closet"
        }
    }
}

/// One detected flaw from a scan or guided condition inspection (Upgrade 11).
struct ConditionFlaw: Codable, Equatable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var type: String
    var location: String
    var severity: String        // "minor", "moderate", "major"
    var fixable: Bool
    var note: String = ""
}

struct UnifiedItem: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var createdAt = Date()
    var updatedAt = Date()
    var tripId: UUID?
    var storeName: String = ""
    var brand: String = ""
    var itemType: String = ""
    var colors: [String] = []
    var material: String = ""
    var size: String = ""
    var category: String = "top"
    var formality: Int = 3
    var conditionNotes: String = ""
    /// Condition grade A–F (Upgrade 11)
    var conditionGrade: String = ""
    var conditionScore: Int?
    var conditionConfidence: String = ""   // "high", "medium", "low"
    var flaws: [ConditionFlaw] = []
    var inspectedViews: [String] = []
    var tagPrice: Double?
    var priceEvidence: PriceEvidence?
    var resaleText: String = ""
    var verdict: String = ""
    var verdictReason: String = ""
    var userComments: [String] = []
    var location: String = ""
    var seenYaw: Double?
    var photoFiles: [String] = []
    var inspectionPhotoFiles: [String] = []
    var featurePrintFile: String?
    var status: ItemStatus = .seen
    var liked: Bool = false
    var rejected: Bool = false
    var rejectionReason: String = ""
    var listingDraft: ListingDraft?

    var title: String {
        let primaryColor = colors.first ?? ""
        let text = [primaryColor, brand, itemType].filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? "Item" : text
    }

    var estimatedValue: Double {
        if let median = priceEvidence?.median, median > 0 { return median }
        if let range = PriceVerdict.parseRange(resaleText) { return (range.low + range.high) / 2.0 }
        return 0
    }

    var dedupKey: String {
        let primaryColor = colors.first ?? ""
        return BrandMatcher.normalize("\(brand)|\(itemType)|\(primaryColor)")
    }
}

/// Unified single source of truth for all items across trips, basket, shortlist, finds, liked library, and closet.
/// Migrates legacy stores on first launch while backing up old files first so zero data is ever lost.
@MainActor
final class UnifiedItemStore: ObservableObject {
    @Published private(set) var items: [UnifiedItem] = []
    @Published var weeklyAutoBackupEnabled: Bool {
        didSet { UserDefaults.standard.set(weeklyAutoBackupEnabled, forKey: Self.weeklyBackupKey) }
    }

    private static let migrationKey = "RayBanClaudeUnifiedMigratedV1"
    private static let weeklyBackupKey = "RayBanClaudeWeeklyAutoBackup"
    private static let lastBackupKey = "RayBanClaudeLastWeeklyBackupAt"
    private static let maxItems = 600
    private static let thumbnailEdge: CGFloat = 512

    init() {
        weeklyAutoBackupEnabled = UserDefaults.standard.bool(forKey: Self.weeklyBackupKey)
        load()
    }

    // MARK: - Filtered views of the single source of truth

    var finds: [UnifiedItem] { items.filter { $0.status != .seen && $0.status != .inCloset } }
    var shortlist: [UnifiedItem] { items.filter { $0.status == .shortlisted } }
    var basket: [UnifiedItem] { items.filter { $0.status == .inBasket } }
    var bought: [UnifiedItem] { items.filter { $0.status == .bought } }
    var putBack: [UnifiedItem] { items.filter { $0.status == .putBack } }
    var closet: [UnifiedItem] { items.filter { $0.status == .inCloset } }
    var likedItems: [UnifiedItem] { items.filter { $0.liked || $0.status == .bought } }

    func items(inTrip tripId: UUID) -> [UnifiedItem] {
        items.filter { $0.tripId == tripId }
    }

    func basket(inTrip tripId: UUID?) -> [UnifiedItem] {
        items.filter { $0.status == .inBasket && (tripId == nil || $0.tripId == tripId) }
    }

    func bought(inTrip tripId: UUID?) -> [UnifiedItem] {
        items.filter { $0.status == .bought && (tripId == nil || $0.tripId == tripId) }
    }

    func latestItem(inTrip tripId: UUID? = nil) -> UnifiedItem? {
        if let tripId, let found = items.first(where: { $0.tripId == tripId }) { return found }
        return items.first
    }

    /// Sample items for screenshots (`-demo`), not saved
    func loadDemo(_ samples: [UnifiedItem]) { items = samples }

    // MARK: - Upsert & De-duplicate

    /// Inserts or merges a physical item so seeing the same jacket multiple times in a trip stays ONE record.
    @discardableResult
    func upsert(_ incoming: UnifiedItem, photo: UIImage? = nil) -> UnifiedItem {
        let now = Date()
        if let idx = findDuplicateIndex(for: incoming) {
            var existing = items[idx]
            existing.updatedAt = now
            if !incoming.brand.isEmpty { existing.brand = incoming.brand }
            if !incoming.itemType.isEmpty { existing.itemType = incoming.itemType }
            if !incoming.colors.isEmpty { existing.colors = incoming.colors }
            if !incoming.material.isEmpty { existing.material = incoming.material }
            if !incoming.size.isEmpty { existing.size = incoming.size }
            if let tag = incoming.tagPrice, tag > 0 { existing.tagPrice = tag }
            if let ev = incoming.priceEvidence { existing.priceEvidence = ev }
            if !incoming.resaleText.isEmpty { existing.resaleText = incoming.resaleText }
            if !incoming.verdict.isEmpty { existing.verdict = incoming.verdict }
            if !incoming.verdictReason.isEmpty { existing.verdictReason = incoming.verdictReason }
            if !incoming.conditionNotes.isEmpty { existing.conditionNotes = incoming.conditionNotes }
            if !incoming.conditionGrade.isEmpty { existing.conditionGrade = incoming.conditionGrade }
            if let s = incoming.conditionScore { existing.conditionScore = s }
            if !incoming.conditionConfidence.isEmpty { existing.conditionConfidence = incoming.conditionConfidence }
            if !incoming.flaws.isEmpty { existing.flaws = incoming.flaws }
            if !incoming.inspectedViews.isEmpty { existing.inspectedViews = Array(Set(existing.inspectedViews + incoming.inspectedViews)) }
            if !incoming.location.isEmpty { existing.location = incoming.location }
            if let yaw = incoming.seenYaw { existing.seenYaw = yaw }
            // Spotting something again must not take it out of the basket or closet
            let alreadyChosen: Set<ItemStatus> = [.shortlisted, .inBasket, .bought, .inCloset]
            if incoming.status != .seen, !(incoming.status == .flagged && alreadyChosen.contains(existing.status)) {
                existing.status = incoming.status
            }
            if incoming.liked { existing.liked = true }
            if incoming.rejected { existing.rejected = true; existing.rejectionReason = incoming.rejectionReason }
            if let draft = incoming.listingDraft { existing.listingDraft = draft }
            if let photo, existing.photoFiles.isEmpty, let file = savePhoto(photo, prefix: existing.id.uuidString) {
                existing.photoFiles.append(file)
            }
            items.remove(at: idx)
            items.insert(existing, at: 0)
            save()
            return existing
        }

        var item = incoming
        item.updatedAt = now
        if let photo, let file = savePhoto(photo, prefix: item.id.uuidString) {
            item.photoFiles.append(file)
        }
        items.insert(item, at: 0)
        if items.count > Self.maxItems {
            let overflow = items.suffix(from: Self.maxItems)
            overflow.forEach { removePhotos(for: $0) }
            items = Array(items.prefix(Self.maxItems))
        }
        save()
        return item
    }

    func update(id: UUID, _ mutate: (inout UnifiedItem) -> Void) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        mutate(&items[idx])
        items[idx].updatedAt = Date()
        save()
    }

    func setStatus(id: UUID, status: ItemStatus, comment: String? = nil) {
        update(id: id) { item in
            item.status = status
            if status == .bought || status == .shortlisted || status == .inBasket { item.liked = true }
            if status == .putBack {
                item.rejected = true
                if let comment, !comment.isEmpty { item.rejectionReason = comment }
            }
            if let comment, !comment.isEmpty { item.userComments.append(comment) }
        }
    }

    func addInspectionPhoto(_ photo: UIImage, to id: UUID, viewLabel: String) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        if let file = savePhoto(photo, prefix: "\(id.uuidString)-cond-\(items[idx].inspectionPhotoFiles.count)") {
            items[idx].inspectionPhotoFiles.append(file)
        }
        if !items[idx].inspectedViews.contains(viewLabel) {
            items[idx].inspectedViews.append(viewLabel)
        }
        items[idx].updatedAt = Date()
        save()
    }

    func moveBoughtToCloset(tripId: UUID?) -> Int {
        var count = 0
        for idx in items.indices {
            if items[idx].status == .bought && (tripId == nil || items[idx].tripId == tripId) {
                items[idx].status = .inCloset
                items[idx].updatedAt = Date()
                count += 1
            }
        }
        if count > 0 { save() }
        return count
    }

    func delete(at offsets: IndexSet, from subset: [UnifiedItem]) {
        let ids = Set(offsets.compactMap { subset.indices.contains($0) ? subset[$0].id : nil })
        for item in items where ids.contains(item.id) { removePhotos(for: item) }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    func photoURL(file: String) -> URL? {
        directory?.appendingPathComponent(file)
    }

    private func findDuplicateIndex(for incoming: UnifiedItem) -> Int? {
        let key = incoming.dedupKey
        guard !key.isEmpty else { return nil }
        return items.firstIndex { existing in
            existing.dedupKey == key && (
                (incoming.tripId != nil && existing.tripId == incoming.tripId)
                || abs(existing.updatedAt.timeIntervalSince(incoming.updatedAt)) < 3_600
            )
        }
    }

    // MARK: - One-time safe migration from legacy stores (with backup before migrating)

    func migrateLegacyIfNeeded(thrift: ThriftStore, stylist: StylistStore, liked: LikedItemsStore, closet: ClosetStore) {
        guard !UserDefaults.standard.bool(forKey: Self.migrationKey) else { return }
        backupLegacyFiles()

        for piece in closet.items {
            var u = UnifiedItem(
                id: piece.id, createdAt: piece.date, updatedAt: piece.date,
                brand: "", itemType: piece.name, colors: piece.colors,
                material: piece.material, category: piece.category.rawValue,
                formality: piece.formality, status: .inCloset, liked: true
            )
            if let file = piece.photoFile, let src = closet.photoURL(for: piece), let data = try? Data(contentsOf: src),
               let copied = copyPhotoData(data, name: file) {
                u.photoFiles = [copied]
            }
            _ = upsert(u)
        }
        for entry in stylist.shortlist {
            var u = UnifiedItem(
                id: entry.id, createdAt: entry.date, updatedAt: entry.date,
                tripId: entry.tripId, brand: entry.brand, itemType: entry.item,
                colors: entry.color.isEmpty ? [] : [entry.color],
                priceEvidence: entry.priceEvidence, resaleText: entry.resale,
                verdictReason: entry.verdictReason ?? "", location: entry.location,
                status: .shortlisted, liked: true
            )
            if let file = entry.photoFile, let src = stylist.photoURL(for: entry), let data = try? Data(contentsOf: src),
               let copied = copyPhotoData(data, name: file) {
                u.photoFiles = [copied]
            }
            _ = upsert(u)
        }
        for find in thrift.finds {
            let mappedStatus: ItemStatus = (find.verdict == .bought) ? .bought : (find.verdict == .bad ? .putBack : .flagged)
            var u = UnifiedItem(
                id: find.id, createdAt: find.date, updatedAt: find.date,
                brand: find.brand, itemType: find.item,
                priceEvidence: find.priceEvidence, resaleText: find.resale,
                verdict: find.verdict.label, verdictReason: find.verdictReason ?? "",
                status: mappedStatus, liked: find.verdict == .good || find.verdict == .bought,
                rejected: find.verdict == .bad, listingDraft: find.listingDraft
            )
            if let file = find.photoFile, let src = thrift.photoURL(for: find), let data = try? Data(contentsOf: src),
               let copied = copyPhotoData(data, name: file) {
                u.photoFiles = [copied]
            }
            _ = upsert(u)
        }
        for lk in liked.items {
            let u = UnifiedItem(
                id: lk.id, createdAt: lk.date, updatedAt: lk.date,
                brand: lk.brand, itemType: lk.item,
                colors: lk.color.isEmpty ? [] : [lk.color],
                status: lk.action == .bought ? .bought : .flagged, liked: true
            )
            _ = upsert(u)
        }

        UserDefaults.standard.set(true, forKey: Self.migrationKey)
    }

    private func backupLegacyFiles() {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let dir = directory else { return }
        let backupDir = dir.appendingPathComponent("legacy-backup", isDirectory: true)
        try? FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
        for folder in ["ThriftFinds", "Stylist", "LikedItems", "MyCloset"] {
            let src = support.appendingPathComponent(folder, isDirectory: true)
            let dst = backupDir.appendingPathComponent(folder, isDirectory: true)
            if FileManager.default.fileExists(atPath: src.path), !FileManager.default.fileExists(atPath: dst.path) {
                try? FileManager.default.copyItem(at: src, to: dst)
            }
        }
    }

    // MARK: - Unified Export / Import & Weekly Auto-Backup to Files/iCloud Drive

    struct UnifiedArchive: Codable {
        var format = "RayBanClaude unified archive"
        var version = 1
        var exportedAt = Date()
        var items: [UnifiedItem]
        var trips: [TripRecord]
        var stores: [MyStoreNote]
        var profile: StyleProfile
        var photos: [String: Data]
    }

    func exportArchive(trips: [TripRecord], stores: [MyStoreNote], profile: StyleProfile) throws -> URL {
        let archive = buildArchive(trips: trips, stores: stores, profile: profile)
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(10)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Jarvis-backup-\(stamp).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(archive)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }

    func runWeeklyAutoBackupIfDue(trips: [TripRecord], stores: [MyStoreNote], profile: StyleProfile) {
        guard weeklyAutoBackupEnabled else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastBackupKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= 7 * 24 * 3600 else { return }
        guard let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let dir = docs.appendingPathComponent("JarvisBackups", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(10)
        let target = dir.appendingPathComponent("Jarvis-auto-backup-\(stamp).json")
        let archive = buildArchive(trips: trips, stores: stores, profile: profile)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(archive), (try? data.write(to: target, options: [.atomic, .completeFileProtection])) != nil {
            UserDefaults.standard.set(Date(), forKey: Self.lastBackupKey)
        }
    }

    func importArchive(from url: URL) throws -> UnifiedArchive {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let archive = try decoder.decode(UnifiedArchive.self, from: data)
        for (name, blob) in archive.photos where StyleBackup.isPhotoName(name) && UIImage(data: blob) != nil {
            _ = copyPhotoData(blob, name: name)
        }
        for item in archive.items { _ = upsert(item) }
        return archive
    }

    private func buildArchive(trips: [TripRecord], stores: [MyStoreNote], profile: StyleProfile) -> UnifiedArchive {
        var photos: [String: Data] = [:]
        for item in items {
            for file in item.photoFiles + item.inspectionPhotoFiles {
                if let url = photoURL(file: file), let data = try? Data(contentsOf: url) {
                    photos[file] = data
                }
            }
        }
        return UnifiedArchive(items: items, trips: trips, stores: stores, profile: profile, photos: photos)
    }

    // MARK: - Persistence & Face-Blurred Photo Storage

    private var directory: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("UnifiedItems", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexURL: URL? { directory?.appendingPathComponent("items.json") }

    private func savePhoto(_ image: UIImage, prefix: String) -> String? {
        guard let dir = directory else { return nil }
        let safe = PrivacyImageProcessor.sanitizeForStorage(image)
        guard let jpeg = ImageTools.jpeg(safe, maxEdge: Self.thumbnailEdge, quality: 0.72) else { return nil }
        let name = "\(prefix).jpg"
        guard (try? jpeg.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtection])) != nil else { return nil }
        return name
    }

    private func copyPhotoData(_ data: Data, name: String) -> String? {
        guard let dir = directory else { return nil }
        let dst = dir.appendingPathComponent(name)
        guard (try? data.write(to: dst, options: [.atomic, .completeFileProtection])) != nil else { return nil }
        return name
    }

    private func removePhotos(for item: UnifiedItem) {
        for file in item.photoFiles + item.inspectionPhotoFiles {
            if let url = photoURL(file: file) { try? FileManager.default.removeItem(at: url) }
        }
    }

    private func load() {
        guard let url = indexURL, let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([UnifiedItem].self, from: data) { items = decoded }
    }

    private func save() {
        guard let url = indexURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(items) {
            try? data.write(to: url, options: [.atomic, .completeFileProtection])
        }
    }
}
