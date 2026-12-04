import Foundation

/// Tracks session and daily API usage, prompt-cache efficiency, price lookups, web searches,
/// and estimated cost in CAD (plus cost per hour of live scanning) for Settings → Usage.
@MainActor
final class UsageTracker: ObservableObject {
    struct Bucket: Codable, Equatable {
        var scans = 0
        var onDeviceSkipped = 0
        var claudeCalls = 0
        var priceLookups = 0
        var priceCacheHits = 0
        var webSearches = 0
        var inputTokens = 0
        var cacheReadTokens = 0
        var cacheWriteTokens = 0
        var outputTokens = 0
        var costUSD: Double = 0
        var scanCostUSD: Double = 0
        var scanSeconds: TimeInterval = 0

        /// Reference USD → CAD conversion rate for display estimates
        static let usdToCAD = 1.38

        var costCAD: Double { costUSD * Self.usdToCAD }
        var scanCostCAD: Double { scanCostUSD * Self.usdToCAD }

        var totalInputTokens: Int { inputTokens + cacheReadTokens + cacheWriteTokens }

        /// Fraction of input tokens served from Anthropic's prompt cache (0...1), nil if no calls yet
        var cacheHitRate: Double? {
            let total = totalInputTokens
            guard total > 0 else { return nil }
            return Double(cacheReadTokens) / Double(total)
        }

        /// Projected CAD cost per hour of active scanning (needs at least 15 s of scanning to be meaningful)
        var scanCostPerHourCAD: Double? {
            guard scanSeconds >= 15 else { return nil }
            return scanCostCAD / (scanSeconds / 3600.0)
        }

        mutating func recordClaude(usage: DirectClaudeClient.Usage, model: String, isScan: Bool) {
            claudeCalls += 1
            if isScan { scans += 1 }
            inputTokens += usage.inputTokens
            cacheReadTokens += usage.cacheReadTokens
            cacheWriteTokens += usage.cacheWriteTokens
            outputTokens += usage.outputTokens
            webSearches += usage.webSearches
            let cost = usage.estimatedCost(model: model) ?? 0
            costUSD += cost
            if isScan { scanCostUSD += cost }
        }
    }

    private struct StoredDay: Codable {
        var dayKey: String
        var bucket: Bucket
    }

    @Published private(set) var session = Bucket()
    @Published private(set) var today = Bucket()

    private static let storageKey = "RayBanClaudeUsageTodayV1"
    private var dayKey: String
    private var activeScanStart: Date?

    init() {
        let currentDay = Self.todayKey()
        self.dayKey = currentDay
        if let data = UserDefaults.standard.data(forKey: Self.storageKey),
           let stored = try? JSONDecoder().decode(StoredDay.self, from: data),
           stored.dayKey == currentDay {
            self.today = stored.bucket
        }
    }

    // MARK: - Recording

    func recordClaude(_ usage: DirectClaudeClient.Usage, model: String, isScan: Bool = false) {
        rollDayIfNeeded()
        session.recordClaude(usage: usage, model: model, isScan: isScan)
        today.recordClaude(usage: usage, model: model, isScan: isScan)
        saveToday()
    }

    func recordOnDeviceSkip() {
        rollDayIfNeeded()
        session.onDeviceSkipped += 1
        today.onDeviceSkipped += 1
        saveToday()
    }

    func recordPriceLookup(fromCache: Bool) {
        rollDayIfNeeded()
        if fromCache {
            session.priceCacheHits += 1
            today.priceCacheHits += 1
        } else {
            session.priceLookups += 1
            today.priceLookups += 1
        }
        saveToday()
    }

    func scanStarted() {
        if activeScanStart == nil { activeScanStart = Date() }
    }

    func scanStopped() {
        flushActiveScanTime()
        activeScanStart = nil
    }

    /// Snapshots active scan elapsed time without stopping the scan (used when opening Settings → Usage)
    func refreshActiveScanTime() {
        guard activeScanStart != nil else { return }
        flushActiveScanTime()
        activeScanStart = Date()
    }

    func resetSession() {
        flushActiveScanTime()
        if activeScanStart != nil { activeScanStart = Date() }
        session = Bucket()
    }

    func resetToday() {
        flushActiveScanTime()
        if activeScanStart != nil { activeScanStart = Date() }
        today = Bucket()
        dayKey = Self.todayKey()
        saveToday()
    }

    // MARK: - Helpers

    private func flushActiveScanTime() {
        guard let start = activeScanStart else { return }
        let elapsed = max(0, Date().timeIntervalSince(start))
        guard elapsed > 0 else { return }
        rollDayIfNeeded()
        session.scanSeconds += elapsed
        today.scanSeconds += elapsed
        saveToday()
    }

    private func rollDayIfNeeded() {
        let current = Self.todayKey()
        guard current != dayKey else { return }
        dayKey = current
        today = Bucket()
    }

    private func saveToday() {
        let payload = StoredDay(dayKey: dayKey, bucket: today)
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: Self.storageKey)
        }
    }

    private static func todayKey() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar.current
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }
}
