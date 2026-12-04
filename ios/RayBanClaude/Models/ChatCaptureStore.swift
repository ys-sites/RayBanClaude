import Foundation
import Combine
import UIKit

// MARK: - On-Device Chat Image Capture Store (Prompt 12 Section 6)

/// One captured glasses/camera view shown side-by-side in the app chat:
/// 1) Face-blurred full frame with the gaze window drawn on it
/// 2) Exact rotated & gaze-cropped image sent to Claude
struct ChatCaptureItem: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let modeLabel: String
    var sourceLabel: String? = nil
    let fullFile: String
    let cropFile: String
    /// Normalized 0–1 top-left rect of the gaze window drawn over `fullFile`
    let gazeBox: CGRect
    let rollAppliedDegrees: Double
    /// True = "eye level ✓", false = "check calibration ⚠️" (edge-clamped, full-frame fallback, or unverified calibration)
    let eyeLevelOK: Bool
    /// True only when calibration was verified at capture time (eye level confirmed)
    var calibrationVerified: Bool = false
    let warningReason: String?

    var statusLabel: String {
        if eyeLevelOK { return "eye level ✓" }
        if !calibrationVerified { return "not calibrated ⚠️" }
        return "check calibration ⚠️"
    }
}

/// Manages up to 50 face-blurred chat capture pairs on disk (JPEG 0.6, max edge 1024)
/// plus the 3 most recent live scan frames for the collapsible "Recent views" strip.
@MainActor
final class ChatCaptureStore: ObservableObject {
    @Published private(set) var items: [ChatCaptureItem] = []
    /// Last 3 live scan frames (collapsible "Recent views" strip at the top of chat — avoids flooding bubbles)
    @Published private(set) var recentScanIds: [UUID] = []

    private static let maxStoredItems = 50
    private static let maxRecentScans = 3
    private static let jpegQuality: CGFloat = 0.6
    private static let maxEdge: CGFloat = 1024

    private var memoryCache: [String: UIImage] = [:]
    private let folder: URL?
    private let indexURL: URL?

    init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("RayBanClaudeChatCaptures", isDirectory: true)
        if let base {
            try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUnlessOpen], ofItemAtPath: base.path)
            self.folder = base
            self.indexURL = base.appendingPathComponent("index.json")
        } else {
            self.folder = nil
            self.indexURL = nil
        }
        loadIndex()
    }

    /// Saves a face-blurred full frame + exact sent crop and returns the capture record.
    /// Never stores un-blurred images: runs `PrivacyImageProcessor.sanitizeForStorage` first.
    /// When `sentJPEG` is provided, the crop file is that exact API payload, not a re-encode.
    @discardableResult
    /// Records a captured pair into chat history. `sourceLabel` is required – a missing
    /// label must never be silently claimed to be the glasses (see TranscriptView fallbacks).
    /// Returns nil when privacy processing fails, so the caller stores nothing unsafe.
    @discardableResult
    func record(
        fullImage: UIImage,
        cropImage: UIImage,
        gazeBox: CGRect,
        rollAppliedDegrees: Double,
        modeLabel: String,
        sourceLabel: String,
        wasClampedHard: Bool,
        usedFullFrameFallback: Bool = false,
        addToRecentStrip: Bool = false,
        calibrationVerified: Bool = false,
        sentJPEG: Data? = nil
    ) -> ChatCaptureItem? {
        let id = UUID()
        // Privacy: fail safely – never persist an unsafe unblurred image as a fallback
        guard let safeFull = PrivacyImageProcessor.sanitizeForStorageOrNil(ImageTools.normalizedUp(fullImage)),
              let safeCrop = PrivacyImageProcessor.sanitizeForStorageOrNil(ImageTools.normalizedUp(cropImage)) else { return nil }

        let fullName = "\(id.uuidString)-full.jpg"
        let cropName = "\(id.uuidString)-crop.jpg"
        saveImage(safeFull, fileName: fullName)
        if let sentJPEG {
            saveJPEGData(sentJPEG, fileName: cropName)
        } else {
            saveImage(safeCrop, fileName: cropName)
        }

        let warning: String?
        if usedFullFrameFallback {
            warning = "Used full-frame fallback — gaze crop missed the item"
        } else if wasClampedHard {
            warning = "Gaze window hit frame edge — check calibration"
        } else if !calibrationVerified {
            warning = "Calibration not verified — eye level not confirmed"
        } else {
            warning = nil
        }

        let entry = ChatCaptureItem(
            id: id,
            timestamp: Date(),
            modeLabel: modeLabel,
            sourceLabel: sourceLabel,
            fullFile: fullName,
            cropFile: cropName,
            gazeBox: gazeBox,
            rollAppliedDegrees: rollAppliedDegrees,
            eyeLevelOK: warning == nil,
            calibrationVerified: calibrationVerified,
            warningReason: warning
        )

        items.append(entry)
        if addToRecentStrip {
            recentScanIds.insert(id, at: 0)
            if recentScanIds.count > Self.maxRecentScans {
                recentScanIds = Array(recentScanIds.prefix(Self.maxRecentScans))
            }
        }
        trimOldIfNeeded()
        saveIndex()
        return entry
    }

    func item(for id: UUID) -> ChatCaptureItem? {
        items.first { $0.id == id }
    }

    var recentScans: [ChatCaptureItem] {
        recentScanIds.compactMap { id in items.first { $0.id == id } }
    }

    func fullImage(for item: ChatCaptureItem) -> UIImage? {
        loadImage(fileName: item.fullFile)
    }

    func cropImage(for item: ChatCaptureItem) -> UIImage? {
        loadImage(fileName: item.cropFile)
    }

    func clearAll() {
        for item in items { removeFiles(for: item) }
        items.removeAll()
        recentScanIds.removeAll()
        memoryCache.removeAll()
        saveIndex()
    }

    // MARK: - Storage helpers

    private func saveImage(_ image: UIImage, fileName: String) {
        let resized = ImageTools.scaled(image, maxEdge: Self.maxEdge)
        memoryCache[fileName] = resized
        if memoryCache.count > Self.maxStoredItems * 2 {
            memoryCache.removeAll()
            memoryCache[fileName] = resized
        }
        guard let url = folder?.appendingPathComponent(fileName),
              let data = resized.jpegData(compressionQuality: Self.jpegQuality) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    /// Writes already-encoded JPEG bytes verbatim (the exact payload sent to the API).
    private func saveJPEGData(_ data: Data, fileName: String) {
        if let image = UIImage(data: data) { memoryCache[fileName] = image }
        guard let url = folder?.appendingPathComponent(fileName) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUnlessOpen])
    }

    private func loadImage(fileName: String) -> UIImage? {
        if let cached = memoryCache[fileName] { return cached }
        guard let url = folder?.appendingPathComponent(fileName),
              let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else { return nil }
        memoryCache[fileName] = image
        return image
    }

    private func trimOldIfNeeded() {
        guard items.count > Self.maxStoredItems else { return }
        let excess = items.count - Self.maxStoredItems
        let removed = items.prefix(excess)
        let removedIds = Set(removed.map(\.id))
        for item in removed { removeFiles(for: item) }
        items.removeFirst(excess)
        recentScanIds.removeAll { removedIds.contains($0) }
    }

    private func removeFiles(for item: ChatCaptureItem) {
        memoryCache[item.fullFile] = nil
        memoryCache[item.cropFile] = nil
        if let folder {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.fullFile))
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(item.cropFile))
        }
    }

    private func loadIndex() {
        guard let indexURL, let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([ChatCaptureItem].self, from: data) else { return }
        items = Array(decoded.suffix(Self.maxStoredItems))
    }

    private func saveIndex() {
        guard let indexURL, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: indexURL, options: [.atomic, .completeFileProtectionUnlessOpen])
    }
}
