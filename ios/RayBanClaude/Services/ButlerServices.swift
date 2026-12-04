import Foundation
import UIKit
import Network

// MARK: - Trips, Basket, Fitting Room Try-Ons & My Stores (Upgrade 9 Parts B, D, F)

struct TryOnRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var date = Date()
    var label: String
    var verdict: String
    var photoFile: String?
}

struct TripRecord: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var storeName: String
    var startedAt = Date()
    var endedAt: Date?
    var budget: Double = 0
    var warnedOverBudget = false
    var tryOns: [TryOnRecord] = []

    var isActive: Bool { endedAt == nil }
}

struct MyStoreNote: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id = UUID()
    var storeName: String
    var notes: String
    var updatedAt = Date()
}

@MainActor
final class TripStore: ObservableObject {
    @Published private(set) var trips: [TripRecord] = []
    @Published private(set) var stores: [MyStoreNote] = []
    @Published var fittingRoomActive = false
    /// Closet gaps identified by "What's missing from my closet?" – boosts scanner scores for matching items
    @Published var closetGaps: [String] = []

    private static let tripsKey = "RayBanClaudeTripsV1"
    private static let storesKey = "RayBanClaudeMyStoresV1"
    private static let gapsKey = "RayBanClaudeClosetGapsV1"

    init() { load() }

    var activeTrip: TripRecord? { trips.first(where: \.isActive) }

    /// Starts a new store trip (closing any previous active trip) and returns any saved My Stores note.
    @discardableResult
    func startTrip(storeName: String) -> (trip: TripRecord, storeNote: String?) {
        endActiveTrip()
        let clean = storeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = clean.isEmpty ? "Thrift stop" : clean
        let trip = TripRecord(storeName: name)
        trips.insert(trip, at: 0)
        save()
        let existing = stores.first { $0.storeName.lowercased() == name.lowercased() }?.notes
        return (trip, existing)
    }

    @discardableResult
    func endActiveTrip() -> TripRecord? {
        guard let idx = trips.firstIndex(where: \.isActive) else { return nil }
        trips[idx].endedAt = Date()
        fittingRoomActive = false
        let ended = trips[idx]
        save()
        return ended
    }

    func setBudget(_ amount: Double) {
        if let idx = trips.firstIndex(where: \.isActive) {
            trips[idx].budget = amount
            trips[idx].warnedOverBudget = false
            save()
        } else {
            var trip = TripRecord(storeName: "Current trip", budget: amount)
            trip.warnedOverBudget = false
            trips.insert(trip, at: 0)
            save()
        }
    }

    func markBudgetWarned() {
        guard let idx = trips.firstIndex(where: \.isActive) else { return }
        trips[idx].warnedOverBudget = true
        save()
    }

    func addTryOn(label: String, verdict: String, photoFile: String? = nil) {
        if activeTrip == nil { _ = startTrip(storeName: "Fitting room") }
        guard let idx = trips.firstIndex(where: \.isActive) else { return }
        trips[idx].tryOns.insert(TryOnRecord(label: label, verdict: verdict, photoFile: photoFile), at: 0)
        save()
    }

    func upsertStoreNote(storeName: String, note: String) {
        let cleanName = storeName.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, !cleanNote.isEmpty else { return }
        if let idx = stores.firstIndex(where: { $0.storeName.lowercased() == cleanName.lowercased() }) {
            stores[idx].notes = stores[idx].notes.isEmpty ? cleanNote : "\(stores[idx].notes); \(cleanNote)"
            stores[idx].updatedAt = Date()
        } else {
            stores.insert(MyStoreNote(storeName: cleanName, notes: cleanNote), at: 0)
        }
        save()
    }

    func deleteStore(at offsets: IndexSet) {
        stores.remove(atOffsets: offsets)
        save()
    }

    func merge(trips importedTrips: [TripRecord], stores importedStores: [MyStoreNote]) {
        let knownTrips = Set(trips.map(\.id))
        for t in importedTrips where !knownTrips.contains(t.id) { trips.append(t) }
        trips.sort { $0.startedAt > $1.startedAt }
        let knownStores = Set(stores.map { $0.storeName.lowercased() })
        for s in importedStores where !knownStores.contains(s.storeName.lowercased()) { stores.append(s) }
        save()
    }

    func updateClosetGaps(_ gaps: [String]) {
        closetGaps = gaps
        UserDefaults.standard.set(gaps, forKey: Self.gapsKey)
    }

    /// True if a scanned item fills a known closet gap (small score boost in StylistScanner)
    func matchesClosetGap(item: String, category: String) -> Bool {
        guard !closetGaps.isEmpty else { return false }
        let hay = "\(item) \(category)".lowercased()
        return closetGaps.contains { gap in
            let words = gap.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count >= 4 }
            return words.contains { hay.contains($0) }
        }
    }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let d = UserDefaults.standard.data(forKey: Self.tripsKey),
           let decoded = try? decoder.decode([TripRecord].self, from: d) { trips = decoded }
        if let d = UserDefaults.standard.data(forKey: Self.storesKey),
           let decoded = try? decoder.decode([MyStoreNote].self, from: d) { stores = decoded }
        closetGaps = UserDefaults.standard.stringArray(forKey: Self.gapsKey) ?? []
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let d = try? encoder.encode(trips) { UserDefaults.standard.set(d, forKey: Self.tripsKey) }
        if let d = try? encoder.encode(stores) { UserDefaults.standard.set(d, forKey: Self.storesKey) }
    }
}

// MARK: - Priority Remark Queue (Upgrade 9 Part C #7)

/// Queues unprompted remarks by priority: 1 great find (grab it) > 2 walked past > 3 vibe > 4 info.
/// Drops stale remarks after 60 s and combines two waiting remarks into "Two things, sir: …".
struct RemarkPriorityQueue {
    enum Priority: Int, Comparable {
        case grabIt = 1, walkedPast = 2, vibe = 3, info = 4
        static func < (lhs: Priority, rhs: Priority) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct QueuedRemark {
        let priority: Priority
        let spoken: String
        let transcript: String
        let createdAt: Date
    }

    private var queue: [QueuedRemark] = []
    private let staleSeconds: TimeInterval = 60

    mutating func enqueue(priority: Priority, spoken: String, transcript: String, now: Date = Date()) {
        prune(now: now)
        queue.append(QueuedRemark(priority: priority, spoken: spoken, transcript: transcript, createdAt: now))
        queue.sort { ($0.priority.rawValue, $0.createdAt) < ($1.priority.rawValue, $1.createdAt) }
        if queue.count > 6 { queue = Array(queue.prefix(6)) }
    }

    mutating func popReady(now: Date = Date(), addressPrefix: String = "Sir, ") -> (spoken: String, transcript: String)? {
        prune(now: now)
        guard !queue.isEmpty else { return nil }
        if queue.count >= 2 {
            let first = queue.removeFirst()
            let second = queue.removeFirst()
            let a = stripLeadingAddress(first.spoken)
            let b = stripLeadingAddress(second.spoken)
            let lead = addressPrefix.isEmpty ? "Two things: " : "Two things, \(addressPrefix.trimmingCharacters(in: CharacterSet(charactersIn: ", ")).lowercased()): "
            return ("\(lead)\(a) Also, \(b)", "\(first.transcript)\n\(second.transcript)")
        }
        let one = queue.removeFirst()
        return (one.spoken, one.transcript)
    }

    mutating func clear() { queue.removeAll() }

    private mutating func prune(now: Date) {
        queue.removeAll { now.timeIntervalSince($0.createdAt) > staleSeconds }
    }

    private func stripLeadingAddress(_ text: String) -> String {
        for p in ["Sir, ", "sir, "] where text.hasPrefix(p) { return String(text.dropFirst(p.count)) }
        return text
    }
}

// MARK: - Butler Voice Commands (short & noisy-store forgiving, works with "Hey Jarvis" or "Hey Claude")

enum ButlerCommand: Equatable {
    case startTrip(store: String)
    case endTrip
    case addToBasket
    case putBack(reason: String)
    case readBasket
    case howMuchSoFar
    case whatsItWorth
    case setBudget(Double)
    case storeNote(String)
    case repeatThat
    case recallItem(query: String)
    case whatSeenToday
    case compare(query: String)
    case shouldIBuy
    case tellMeMore
    case fittingRoomOn
    case fittingRoomOff
    case compareLastTwo
    case whatToWearToday(occasion: String?)
    case whatsMissingCloset
    case costToday
    case inspectCondition
    case calibrateCamera

    static func parse(_ raw: String) -> ButlerCommand? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let cleaned = lower.replacingOccurrences(of: "?", with: "").replacingOccurrences(of: ".", with: "").trimmingCharacters(in: .whitespaces)

        // Eye-level camera calibration (Prompt 12)
        if cleaned == "calibrate" || cleaned == "recalibrate" || cleaned.contains("calibrate eye level")
            || cleaned.contains("calibrate camera") || cleaned.contains("calibrate glasses")
            || cleaned.contains("eye level calibration") {
            return .calibrateCamera
        }

        // Condition grading (Upgrade 11)
        if cleaned.contains("inspect it") || cleaned.contains("inspect this") || cleaned.contains("check the condition")
            || cleaned.contains("check condition") || cleaned.contains("any damage") || cleaned.contains("grade this")
            || cleaned.contains("grade it") || cleaned.contains("check it over") {
            return .inspectCondition
        }

        // Trip start: "we're at Renaissance", "at Village des Valeurs", "start trip at Eva B"
        for prefix in ["we're at ", "were at ", "we are at ", "i'm at ", "im at ", "start trip at ", "shopping at "] {
            if let r = cleaned.range(of: prefix) {
                let store = String(trimmed[r.upperBound...]).trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
                if !store.isEmpty { return .startTrip(store: store) }
            }
        }
        if cleaned == "we're done" || cleaned == "were done" || cleaned == "we are done" || cleaned == "end trip" || cleaned == "finish trip" || cleaned == "done shopping" {
            return .endTrip
        }

        // Basket & Budget
        if cleaned.contains("add it to the basket") || cleaned.contains("add to basket") || cleaned.contains("add to my basket") || cleaned.contains("in the basket") || cleaned.contains("put it in the basket") {
            return .addToBasket
        }
        if cleaned.contains("put it back") || cleaned.contains("putting it back") || cleaned.contains("put this back") {
            return .putBack(reason: trimmed)
        }
        if cleaned.contains("what's in my basket") || cleaned.contains("whats in my basket") || cleaned.contains("what is in my basket") || cleaned == "my basket" {
            return .readBasket
        }
        if cleaned.contains("how much so far") || cleaned.contains("basket total") || cleaned.contains("how much am i spending") {
            return .howMuchSoFar
        }
        if cleaned.contains("what's it worth") || cleaned.contains("whats it worth") || cleaned.contains("what is my basket worth") || cleaned.contains("total value") {
            return .whatsItWorth
        }
        if cleaned.contains("set my budget") || cleaned.contains("budget is") || cleaned.contains("budget to") {
            let digits = cleaned.components(separatedBy: CharacterSet(charactersIn: "0123456789.").inverted).compactMap(Double.init).first
            if let amount = digits, amount > 0 { return .setBudget(amount) }
        }
        if cleaned.hasPrefix("note about this store") || cleaned.hasPrefix("remember about this store") || cleaned.hasPrefix("store note") {
            return .storeNote(trimmed)
        }

        // Recall, compare, decision, detail
        if cleaned == "repeat that" || cleaned == "say that again" || cleaned == "pardon" || cleaned == "come again" {
            return .repeatThat
        }
        if cleaned.contains("what have i seen today") || cleaned.contains("what did we see today") || cleaned.contains("what have we seen") {
            return .whatSeenToday
        }
        if cleaned.contains("what did you say about") || cleaned.contains("what about that") {
            return .recallItem(query: cleaned)
        }
        if cleaned.contains("compare the last two") || cleaned.contains("compare those two") || cleaned.contains("which looked better") {
            return .compareLastTwo
        }
        if (cleaned.contains("this one or") || cleaned.contains("which one should i")) && cleaned.split(separator: " ").count <= 12 {
            return .compare(query: cleaned)
        }
        if cleaned == "should i buy it" || cleaned == "should i buy this" || cleaned == "should i get it" || cleaned == "should i grab it" || cleaned == "worth buying" {
            return .shouldIBuy
        }
        if cleaned == "tell me more" || cleaned == "more detail" || cleaned == "more details" || cleaned == "full read" || cleaned == "give me the full read" {
            return .tellMeMore
        }

        // Fitting room
        if cleaned.contains("leave fitting room") || cleaned.contains("exit fitting room") || cleaned.contains("done in the fitting room") {
            return .fittingRoomOff
        }
        if cleaned.contains("fitting room") || cleaned.contains("changing room") {
            return .fittingRoomOn
        }

        // Butler at home
        if cleaned.contains("what's missing from my closet") || cleaned.contains("whats missing from my closet") || cleaned.contains("what is missing from my closet") || cleaned.contains("closet gaps") {
            return .whatsMissingCloset
        }
        if cleaned.contains("what should i wear today") || cleaned.contains("what to wear today") {
            return .whatToWearToday(occasion: nil)
        }
        if cleaned.contains("outfit for ") {
            if let r = cleaned.range(of: "outfit for ") {
                let occ = String(trimmed[r.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return .whatToWearToday(occasion: occ.isEmpty ? nil : occ)
            }
        }

        // API cost today
        if cleaned.contains("how much have you cost me") || cleaned.contains("my api spend") || cleaned.contains("how much did i spend on api") || cleaned.contains("cost today") {
            return .costToday
        }

        return nil
    }
}

// MARK: - Free Open-Meteo Weather Service (Upgrade 9 Part E: Montreal default, rounded city coords, zero API key)

struct CityWeather: Sendable {
    let city: String
    let minC: Double
    let maxC: Double
    let rainChance: Int
    let condition: String

    var promptSummary: String {
        "Weather in \(city) today: \(Int(minC.rounded()))°C to \(Int(maxC.rounded()))°C, \(condition), \(rainChance)% chance of precipitation."
    }
}

enum WeatherService {
    private static let cityKey = "RayBanClaudeWeatherCity"
    private static let latKey = "RayBanClaudeWeatherLat"
    private static let lonKey = "RayBanClaudeWeatherLon"

    static var cityName: String {
        get { UserDefaults.standard.string(forKey: cityKey) ?? "Montreal" }
        set { UserDefaults.standard.set(newValue, forKey: cityKey) }
    }

    static var latitude: Double {
        get {
            let v = UserDefaults.standard.double(forKey: latKey)
            return v == 0 ? 45.50 : v
        }
        set { UserDefaults.standard.set((newValue * 100).rounded() / 100, forKey: latKey) }
    }

    static var longitude: Double {
        get {
            let v = UserDefaults.standard.double(forKey: lonKey)
            return v == 0 ? -73.57 : v
        }
        set { UserDefaults.standard.set((newValue * 100).rounded() / 100, forKey: lonKey) }
    }

    /// Fetches today's forecast from Open-Meteo (free, no key, rounded city coordinates only).
    static func fetchToday() async -> CityWeather? {
        let city = cityName
        let lat = (latitude * 100).rounded() / 100
        let lon = (longitude * 100).rounded() / 100
        let urlStr = "https://api.open-meteo.com/v1/forecast?latitude=\(lat)&longitude=\(lon)&daily=temperature_2m_max,temperature_2m_min,precipitation_probability_max,weathercode&timezone=auto&forecast_days=2"
        guard let url = URL(string: urlStr) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4.0
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let daily = json["daily"] as? [String: Any],
              let maxArr = daily["temperature_2m_max"] as? [Double], let maxC = maxArr.first,
              let minArr = daily["temperature_2m_min"] as? [Double], let minC = minArr.first else {
            return nil
        }
        let rainArr = daily["precipitation_probability_max"] as? [Int]
        let codeArr = daily["weathercode"] as? [Int]
        return CityWeather(
            city: city,
            minC: minC,
            maxC: maxC,
            rainChance: rainArr?.first ?? 0,
            condition: describeWMO(codeArr?.first ?? 0)
        )
    }

    private static func describeWMO(_ code: Int) -> String {
        switch code {
        case 0: return "clear sky"
        case 1...3: return "partly cloudy"
        case 45, 48: return "foggy"
        case 51...67: return "rainy"
        case 71...77, 85, 86: return "snowy"
        case 80...82: return "rain showers"
        case 95...99: return "thunderstorms"
        default: return "overcast"
        }
    }
}

// MARK: - Offline / Weak-Signal Queue (Upgrade 9 Part G: store basements)

@MainActor
final class OfflineScanQueue: ObservableObject {
    struct PendingItem {
        let id = UUID()
        let image: UIImage
        let ocrSummary: String
        let queuedAt: Date
    }

    @Published private(set) var isOnline = true
    @Published private(set) var pendingCount = 0
    var onBackOnline: (([PendingItem]) -> Void)?

    private var queue: [PendingItem] = []
    private var announcedWeakSignal = false
    private let monitor = NWPathMonitor()
    private let monitorQueue = DispatchQueue(label: "com.raybanclaude.networkmonitor")
    private let maxQueued = 12

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor [weak self] in
                self?.networkChanged(online: online)
            }
        }
        monitor.start(queue: monitorQueue)
    }

    deinit { monitor.cancel() }

    /// Enqueues an item when offline; returns a one-time notice string the first time signal drops.
    func enqueue(image: UIImage, ocrSummary: String) -> String? {
        queue.append(PendingItem(image: image, ocrSummary: ocrSummary, queuedAt: Date()))
        if queue.count > maxQueued { queue.removeFirst() }
        pendingCount = queue.count
        if !announcedWeakSignal {
            announcedWeakSignal = true
            return "Signal's weak, sir. I'll price these when we're back online."
        }
        return nil
    }

    private func networkChanged(online: Bool) {
        let wasOffline = !isOnline
        isOnline = online
        if online {
            announcedWeakSignal = false
            if wasOffline, !queue.isEmpty {
                let items = queue
                queue.removeAll()
                pendingCount = 0
                onBackOnline?(items)
            }
        }
    }
}
