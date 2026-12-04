import SwiftUI

/// Settings → Usage screen: per-session, per-day and all-time scan counts, Claude calls, price lookups,
/// web searches, prompt cache hit rate, estimated cost in CAD, and cost per hour of scanning.
struct UsageView: View {
    @ObservedObject var tracker: UsageTracker

    var body: some View {
        List {
            bucketSection(title: "This session", bucket: tracker.session, resetLabel: "Reset session") {
                tracker.resetSession()
            }
            bucketSection(title: "Today", bucket: tracker.today, resetLabel: "Reset today") {
                tracker.resetToday()
            }
            bucketSection(title: "All time", bucket: tracker.allTime, resetLabel: "Reset all time") {
                tracker.resetAllTime()
            }
            Section {
                Text("Costs are estimated from Anthropic's reported token counts using USD → CAD \(String(format: "%.2f", UsageTracker.Bucket.usdToCAD)). On-device Apple Vision skips, 20 s frame deduplication, and 7-day price cache hits are free. PC / Claude-subscription use is NOT counted here — only direct API (No PC) calls made on this iPhone are counted.")
                    .font(.caption)
                    .foregroundStyle(Color.hudMuted)
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Usage")
        .hudList()
        .onAppear { tracker.refreshActiveScanTime() }
    }

    @ViewBuilder
    private func bucketSection(title: String, bucket: UsageTracker.Bucket, resetLabel: String, onReset: @escaping () -> Void) -> some View {
        Section {
            LabeledContent("Estimated cost (CAD)", value: formatCAD(bucket.costCAD))
            LabeledContent("Cost per hour of scanning", value: bucket.scanCostPerHourCAD.map { "\(formatCAD($0))/hr" } ?? "—")
            LabeledContent("Scan frames sent", value: "\(bucket.scans)")
            LabeledContent("Skipped free on phone", value: "\(bucket.onDeviceSkipped)")
            LabeledContent("Claude API calls", value: "\(bucket.claudeCalls)")
            LabeledContent("Price API lookups", value: bucket.priceCacheHits > 0
                           ? "\(bucket.priceLookups) (\(bucket.priceCacheHits) cached)"
                           : "\(bucket.priceLookups)")
            LabeledContent("Claude web searches", value: "\(bucket.webSearches)")
            LabeledContent("Prompt cache hit rate", value: cacheRateText(bucket))
            LabeledContent("Cached vs uncached tokens", value: "\(formatTokens(bucket.cacheReadTokens)) / \(formatTokens(bucket.inputTokens))")
            LabeledContent("Active scan time", value: formatDuration(bucket.scanSeconds))
            Button(resetLabel, role: .destructive, action: onReset)
        } header: {
            HUDLabel(title)
        }
    }

    private func formatCAD(_ amount: Double) -> String {
        if amount > 0 && amount < 0.01 { return "CA$<\(String(format: "%.2f", 0.01))" }
        return String(format: "CA$%.2f", amount)
    }

    private func cacheRateText(_ bucket: UsageTracker.Bucket) -> String {
        guard let rate = bucket.cacheHitRate else { return "—" }
        return "\(Int((rate * 100).rounded()))%"
    }

    private func formatTokens(_ count: Int) -> String {
        if count >= 1_000_000 { return String(format: "%.1fM", Double(count) / 1_000_000) }
        if count >= 1_000 { return String(format: "%.1fk", Double(count) / 1_000) }
        return "\(count)"
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(total)s" }
        let mins = total / 60
        let secs = total % 60
        if mins < 60 { return "\(mins)m \(secs)s" }
        return "\(mins / 60)h \(mins % 60)m"
    }
}
