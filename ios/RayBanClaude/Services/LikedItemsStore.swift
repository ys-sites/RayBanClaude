import Foundation
import UIKit
import Vision

// MARK: - On-device visual reference library ("Items like the ones I liked", Part D)

struct LikedItem: Codable, Identifiable, Hashable, Sendable {
    enum Action: String, Codable, Hashable, Sendable {
        case goodCall, saved, bought

        var label: String {
            switch self {
            case .goodCall: return "good call"
            case .saved: return "saved"
            case .bought: return "bought"
            }
        }

        var pastVerb: String {
            switch self {
            case .goodCall: return "liked"
            case .saved: return "saved"
            case .bought: return "bought"
            }
        }
    }

    var id = UUID()
    var date = Date()
    var brand: String
    var item: String
    var color: String
    var action: Action
    var photoFile: String?

    var title: String {
        let text = [color, brand, item].filter { !$0.isEmpty }.joined(separator: " ")
        return text.isEmpty ? "Liked item" : text
    }
}

struct LikedMatch: Sendable {
    let item: LikedItem
    let distance: Float

    /// Natural spoken phrase, e.g. "Similar to the Carhartt jacket you bought last week."
    var spokenHint: String {
        let name = [item.brand, item.item].filter { !$0.isEmpty }.joined(separator: " ")
        let label = name.isEmpty ? "item" : name
        return "Similar to the \(label) you \(item.action.pastVerb) \(Self.relativeWhen(item.date))."
    }

    private static func relativeWhen(_ date: Date) -> String {
        let days = Int(max(0, Date().timeIntervalSince(date)) / 86_400)
        switch days {
        case 0: return "earlier today"
        case 1: return "yesterday"
        case 2...5: return "a few days ago"
        case 6...13: return "last week"
        case 14...35: return "last month"
        default: return "earlier"
        }
    }
}

/// Keeps feature prints (`VNGenerateImageFeaturePrintRequest`) and thumbnails of items the user
/// marked "good call", "save it", or "I bought it" – 100% on-device, zero API cost.
@MainActor
final class LikedItemsStore: ObservableObject {
    @Published private(set) var items: [LikedItem] = []

    /// Cached archived feature-print blobs by item ID (avoid hitting disk on every scan frame)
    private var printBlobs: [UUID: Data] = [:]
    private static let maxItems = 250
    private static let thumbnailEdge: CGFloat = 512

    init() {
        load()
    }

    // MARK: Storage paths

    private var directory: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("LikedItems", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var indexURL: URL? { directory?.appendingPathComponent("liked.json") }

    func photoURL(for item: LikedItem) -> URL? {
        guard let file = item.photoFile else { return nil }
        return directory?.appendingPathComponent(file)
    }

    private func printURL(for id: UUID) -> URL? {
        directory?.appendingPathComponent("\(id.uuidString).fp")
    }

    // MARK: Add / Delete / Clear

    func add(brand: String, item: String, color: String, action: LikedItem.Action, photo: UIImage?) {
        guard let photo else { return }
        let safePhoto = PrivacyImageProcessor.sanitizeForStorage(photo)
        var entry = LikedItem(brand: brand, item: item, color: color, action: action)
        if let dir = directory, let jpeg = ImageTools.jpeg(safePhoto, maxEdge: Self.thumbnailEdge, quality: 0.72) {
            let file = "\(entry.id.uuidString).jpg"
            if (try? jpeg.write(to: dir.appendingPathComponent(file), options: [.atomic, .completeFileProtection])) != nil {
                entry.photoFile = file
            }
        }
        items.insert(entry, at: 0)
        if items.count > Self.maxItems {
            let removed = items.removeLast()
            removeFiles(for: removed)
        }
        saveIndex()

        let id = entry.id
        let scaled = ImageTools.scaled(safePhoto, maxEdge: Self.thumbnailEdge)
        Task.detached(priority: .utility) {
            guard let blob = Self.computePrintBlob(for: scaled) else { return }
            await MainActor.run { [weak self] in
                guard let self, self.items.contains(where: { $0.id == id }) else { return }
                self.printBlobs[id] = blob
                if let url = self.printURL(for: id) {
                    try? blob.write(to: url, options: [.atomic, .completeFileProtection])
                }
            }
        }
    }

    func delete(at offsets: IndexSet) {
        for index in offsets.sorted(by: >) where items.indices.contains(index) {
            let removed = items.remove(at: index)
            removeFiles(for: removed)
        }
        saveIndex()
    }

    func clearAll() {
        for item in items { removeFiles(for: item) }
        items.removeAll()
        printBlobs.removeAll()
        saveIndex()
    }

    private func removeFiles(for item: LikedItem) {
        if let url = photoURL(for: item) { try? FileManager.default.removeItem(at: url) }
        if let url = printURL(for: item.id) { try? FileManager.default.removeItem(at: url) }
        printBlobs[item.id] = nil
    }

    // MARK: On-device matching during scanning

    /// Snapshot of (item, feature-print blob) safe to compare on a background thread.
    func snapshotForMatching() -> [(LikedItem, Data)] {
        items.compactMap { item in
            guard let blob = printBlobs[item.id] else { return nil }
            return (item, blob)
        }
    }

    /// Compares `image` against the snapshot off the main thread. Returns a match when visually close.
    nonisolated static func match(image: UIImage, against snapshot: [(LikedItem, Data)]) -> LikedMatch? {
        guard !snapshot.isEmpty, let query = computeObservation(for: image) else { return nil }
        // iOS 17+ Revision 2 uses cosine-normalized distances in [0, 2]; Revision 1 used unnormalized L2 (~0..40).
        let threshold: Float = (query.requestRevision == VNGenerateImageFeaturePrintRequestRevision2) ? 0.62 : 16.0
        var best: LikedMatch?
        for (item, blob) in snapshot {
            guard let stored = try? NSKeyedUnarchiver.unarchivedObject(ofClass: VNFeaturePrintObservation.self, from: blob),
                  stored.requestRevision == query.requestRevision else { continue }
            var distance: Float = .greatestFiniteMagnitude
            do {
                try query.computeDistance(&distance, to: stored)
            } catch {
                continue
            }
            if distance < threshold, best == nil || distance < best!.distance {
                best = LikedMatch(item: item, distance: distance)
            }
        }
        return best
    }

    // MARK: Backup Export / Import

    func photoData() -> [String: Data] {
        var out: [String: Data] = [:]
        for item in items {
            guard let file = item.photoFile, let url = photoURL(for: item),
                  let data = try? Data(contentsOf: url) else { continue }
            out[file] = data
        }
        return out
    }

    func merge(_ imported: [LikedItem], photos: [String: Data]) {
        let known = Set(items.map(\.id))
        var toEmbed: [(UUID, UIImage)] = []
        for var entry in imported where !known.contains(entry.id) {
            if let file = entry.photoFile, let data = photos[file], let dir = directory,
               let image = UIImage(data: data) {
                if (try? data.write(to: dir.appendingPathComponent(file), options: [.atomic, .completeFileProtection])) != nil {
                    toEmbed.append((entry.id, image))
                } else {
                    entry.photoFile = nil
                }
            } else {
                entry.photoFile = nil
            }
            items.append(entry)
        }
        items.sort { $0.date > $1.date }
        if items.count > Self.maxItems {
            let overflow = items.suffix(from: Self.maxItems)
            overflow.forEach { removeFiles(for: $0) }
            items = Array(items.prefix(Self.maxItems))
        }
        saveIndex()

        // Rebuild Vision feature prints on-device from the imported thumbnails (works across iOS versions)
        if !toEmbed.isEmpty {
            Task.detached(priority: .utility) {
                var built: [(UUID, Data)] = []
                for (id, image) in toEmbed {
                    if let blob = Self.computePrintBlob(for: image) { built.append((id, blob)) }
                }
                let results = built
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    for (id, blob) in results where self.items.contains(where: { $0.id == id }) {
                        self.printBlobs[id] = blob
                        if let url = self.printURL(for: id) {
                            try? blob.write(to: url, options: [.atomic, .completeFileProtection])
                        }
                    }
                }
            }
        }
    }

    // MARK: Persistence & Vision

    private func load() {
        guard let url = indexURL, let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([LikedItem].self, from: data) else { return }
        items = decoded
        for item in items {
            if let pURL = printURL(for: item.id), let blob = try? Data(contentsOf: pURL) {
                printBlobs[item.id] = blob
            }
        }
    }

    private func saveIndex() {
        guard let url = indexURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtection])
    }

    nonisolated private static func computeObservation(for image: UIImage) -> VNFeaturePrintObservation? {
        guard let cg = ImageTools.cgImage(of: image) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cgImage: cg, orientation: .up)
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        return request.results?.first as? VNFeaturePrintObservation
    }

    nonisolated private static func computePrintBlob(for image: UIImage) -> Data? {
        guard let obs = computeObservation(for: image) else { return nil }
        return try? NSKeyedArchiver.archivedData(withRootObject: obs, requiringSecureCoding: true)
    }
}
