import EventKit
import Foundation

// MARK: - Opt-in Calendar Awareness (Part E – read-only, off by default)

struct CalendarSnippet: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let startDate: Date
    let endDate: Date
    let location: String
    let isAllDay: Bool
}

/// Read-only EventKit reader for today and tomorrow's events (titles, times and locations only).
/// Off by default; asks permission only when the user turns it on in Settings.
/// Calendar data is NEVER sent to price APIs or web search.
@MainActor
final class CalendarContextProvider: ObservableObject {
    @Published private(set) var isEnabled: Bool
    @Published private(set) var statusNote: String?

    private let store = EKEventStore()
    private var warnedEventIds = Set<String>()
    private static let enabledKey = "RayBanClaudeCalendarAwareness"
    private static let maxEvents = 8

    init() {
        let saved = UserDefaults.standard.bool(forKey: Self.enabledKey)
        isEnabled = saved && Self.isAuthorized
    }

    static var isAuthorized: Bool {
        let status = EKEventStore.authorizationStatus(for: .event)
        return status == .fullAccess
    }

    /// Toggles calendar awareness. Requests EventKit read permission only when turning ON.
    func setEnabled(_ wantOn: Bool) async {
        statusNote = nil
        if !wantOn {
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            return
        }
        do {
            let granted = try await store.requestFullAccessToEvents()
            if granted {
                isEnabled = true
                UserDefaults.standard.set(true, forKey: Self.enabledKey)
            } else {
                isEnabled = false
                UserDefaults.standard.set(false, forKey: Self.enabledKey)
                statusNote = "Calendar permission was denied. Enable it in iPhone Settings → RayBan Claude → Calendars."
            }
        } catch {
            isEnabled = false
            UserDefaults.standard.set(false, forKey: Self.enabledKey)
            statusNote = "Could not request calendar permission."
        }
    }

    func resetSessionWarnings() {
        warnedEventIds.removeAll()
    }

    /// Only today and tomorrow; only title, start/end time, and location. Never notes or attendees.
    func upcomingEvents(now: Date = Date()) -> [CalendarSnippet] {
        guard isEnabled, Self.isAuthorized else { return [] }
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        guard let end = cal.date(byAdding: .day, value: 2, to: start) else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let raw = store.events(matching: predicate)
            .filter { $0.endDate >= now }
            .sorted { $0.startDate < $1.startDate }
        return raw.prefix(Self.maxEvents).compactMap { event in
            let title = Self.clean(event.title ?? "", max: 60)
            guard !title.isEmpty else { return nil }
            let location = Self.clean(event.location ?? "", max: 50)
            let id = "\(event.eventIdentifier ?? title)|\(Int(event.startDate.timeIntervalSince1970))"
            return CalendarSnippet(
                id: id,
                title: title,
                startDate: event.startDate,
                endDate: event.endDate,
                location: location,
                isAllDay: event.isAllDay
            )
        }
    }

    /// Time warning while scanning: fires once per event when 15–45 minutes remain before start.
    func nextTimeWarning(addressPrefix: String, now: Date = Date()) -> String? {
        guard isEnabled else { return nil }
        for event in upcomingEvents(now: now) where !event.isAllDay {
            let mins = Int((event.startDate.timeIntervalSince(now) / 60.0).rounded())
            guard (15...45).contains(mins), !warnedEventIds.contains(event.id) else { continue }
            warnedEventIds.insert(event.id)
            let at = Self.shortTime.string(from: event.startDate)
            let rounded = max(15, Int((Double(mins) / 5.0).rounded()) * 5)
            if addressPrefix.isEmpty {
                return "Heads up, you have \(event.title) at \(at), about \(rounded) minutes left here."
            }
            return "\(addressPrefix)you have \(event.title) at \(at), about \(rounded) minutes left here."
        }
        return nil
    }

    /// Compact 1-line hint for the Stylist scan prompt (today & tomorrow only; never sent to price APIs or web search).
    func scanHint(now: Date = Date()) -> String? {
        guard isEnabled else { return nil }
        let events = upcomingEvents(now: now).prefix(3)
        guard !events.isEmpty else { return nil }
        let list = events.map { Self.formatShort($0) }.joined(separator: "; ")
        return "Upcoming local calendar (today/tomorrow – mention only if an item suits an event, never search the web for it): \(list)."
    }

    /// Outfit context block injected into direct chat when the user asks about an event/outfit (today & tomorrow only).
    func chatContextBlock(for question: String, now: Date = Date()) -> String? {
        guard isEnabled else { return nil }
        let events = upcomingEvents(now: now)
        guard !events.isEmpty else { return nil }
        let relevant = Self.looksEventRelated(question)
        guard relevant else { return nil }
        let lines = events.map { "- " + Self.formatDetailed($0) }.joined(separator: "\n")
        return "[Local calendar (today & tomorrow only – private context for outfit/timing advice, never send to web search or price lookups):\n\(lines)]\n"
    }

    static func looksEventRelated(_ text: String) -> Bool {
        let lower = text.lowercased()
        let cues = [
            "calendar", "schedule", "event", "dinner", "lunch", "party", "wedding", "meeting",
            "interview", "date", "tonight", "tomorrow", "today", "evening", "weekend",
            "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
            "what should i wear", "what should i look for", "outfit for", "time left", "free until",
        ]
        return cues.contains { lower.contains($0) }
    }

    private static func formatShort(_ event: CalendarSnippet) -> String {
        let day = Calendar.current.isDateInToday(event.startDate) ? "today" : "tomorrow"
        let time = event.isAllDay ? "all day" : shortTime.string(from: event.startDate)
        return "\(event.title) (\(day) \(time))"
    }

    private static func formatDetailed(_ event: CalendarSnippet) -> String {
        let day = Calendar.current.isDateInToday(event.startDate) ? "Today" : "Tomorrow"
        let time = event.isAllDay ? "all day" : shortTime.string(from: event.startDate)
        let loc = event.location.isEmpty ? "" : " at \(event.location)"
        return "\(day) \(time): \(event.title)\(loc)"
    }

    private static func clean(_ text: String, max: Int) -> String {
        let flat = text.components(separatedBy: .controlCharacters).joined(separator: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(max))
    }

    private static let shortTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "h:mm a"
        return f
    }()
}
