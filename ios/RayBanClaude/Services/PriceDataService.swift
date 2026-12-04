import Foundation
import UIKit

// MARK: - Visual identification hints (Google Cloud Vision Web Detection)

struct VisionWebHints: Sendable {
    let bestGuessLabels: [String]
    let entities: [String]
    let pageTitles: [String]

    var isEmpty: Bool { bestGuessLabels.isEmpty && entities.isEmpty && pageTitles.isEmpty }

    /// Untrusted hint block passed to Claude only when Claude couldn't identify the brand confidently.
    var promptHint: String {
        var lines: [String] = []
        if !bestGuessLabels.isEmpty { lines.append("Best guesses: " + bestGuessLabels.prefix(3).joined(separator: ", ")) }
        if !entities.isEmpty { lines.append("Visual entities: " + entities.prefix(5).joined(separator: ", ")) }
        if !pageTitles.isEmpty { lines.append("Matching page titles: " + pageTitles.prefix(4).joined(separator: " | ")) }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Combined lookup output

struct PriceLookupBundle: Codable, Sendable {
    var sold: PriceEvidence?
    var asking: PriceEvidence?
    var cachedAt: Date = Date()
}

// MARK: - Observable Store (settings + per-session caps/counts)

@MainActor
final class PriceDataStore: ObservableObject {
    @Published var settings: PriceDataSettings {
        didSet { if settings != oldValue { settings.save() } }
    }
    @Published private(set) var ebayCalls = 0
    @Published private(set) var soldFetchCalls = 0
    @Published private(set) var visionCalls = 0

    let service = PriceDataService()
    /// Fired after a lookup resolves: true = served free from 7-day cache, false = live API call
    var onLookupRecorded: ((Bool) -> Void)?

    init() {
        settings = PriceDataSettings.load()
    }

    var totalLookups: Int { ebayCalls + soldFetchCalls + visionCalls }

    func resetSessionCounts() {
        ebayCalls = 0
        soldFetchCalls = 0
        visionCalls = 0
    }

    /// Runs a real price lookup for an already-flagged item or "price check" request.
    /// Uses session + 7-day disk cache first; respects per-session caps and 4-second timeout.
    /// Privacy: only brand, item, size and photo are sent – never profile, contacts, calendar or location.
    /// `alreadyCroppedImage`: the photo is already an eye-level crop (live-scan hit photo),
    /// so it must not be gaze-cropped a second time.
    func lookupPrice(brand: String, item: String, size: String = "", image: UIImage? = nil, alreadyCroppedImage: Bool = false) async -> PriceLookupBundle {
        let current = settings
        guard current.hasAnyPriceSource else { return PriceLookupBundle() }

        let key = PriceDataService.cacheKey(marketplace: current.marketplace, brand: brand, item: item, size: size)
        guard !key.isEmpty else { return PriceLookupBundle() }

        if let cached = await service.cached(for: key) {
            onLookupRecorded?(true)
            return cached
        }

        let allowSoldFetch = current.canUseSoldFetch && soldFetchCalls < current.soldFetchCap
        let allowEbay = current.canUseEbay && ebayCalls < current.ebayCap
        guard allowSoldFetch || allowEbay else { return PriceLookupBundle() }

        if allowSoldFetch { soldFetchCalls += 1 }
        if allowEbay { ebayCalls += 1 }
        onLookupRecorded?(false)

        let croppedJPEG: Data?
        if allowEbay, let image, let faceSafe = PrivacyImageProcessor.sanitizeForExternalAPI(image) {
            croppedJPEG = PriceDataService.gazeCroppedJPEG(faceSafe, alreadyCropped: alreadyCroppedImage)
        } else {
            croppedJPEG = nil
        }
        let bundle = await service.fetchBundle(
            brand: brand,
            item: item,
            size: size,
            imageJPEG: croppedJPEG,
            settings: current,
            runSoldFetch: allowSoldFetch,
            runEbay: allowEbay
        )
        if bundle.sold != nil || bundle.asking != nil {
            await service.store(bundle, for: key)
        }
        return bundle
    }

    /// Optional Google Cloud Vision Web Detection – called only when enabled and brand confidence is low.
    /// Skips frames with clearly visible faces that cannot be cropped cleanly to the garment.
    /// `alreadyCropped`: the photo is already an eye-level crop, so it must not be
    /// gaze-cropped a second time.
    func identifyWithVision(image: UIImage, alreadyCropped: Bool = false) async -> VisionWebHints? {
        let current = settings
        guard current.canUseGoogleVision, visionCalls < current.visionCap else { return nil }
        guard let faceSafe = PrivacyImageProcessor.sanitizeForExternalAPI(image),
              let jpeg = PriceDataService.gazeCroppedJPEG(faceSafe, maxEdge: 640, quality: 0.7, alreadyCropped: alreadyCropped) else { return nil }
        visionCalls += 1
        return await service.webDetection(imageJPEG: jpeg, apiKey: current.googleVisionAPIKey)
    }

    // MARK: Settings test buttons

    func testEbay() async -> (ok: Bool, message: String) {
        await service.testEbay(settings: settings)
    }

    func testSoldFetch() async -> (ok: Bool, message: String) {
        await service.testSoldFetch(settings: settings)
    }

    func testGoogleVision() async -> (ok: Bool, message: String) {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let tiny = renderer.image { ctx in
            UIColor.gray.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        guard let jpeg = tiny.jpegData(compressionQuality: 0.5) else {
            return (false, "Could not encode test image")
        }
        return await service.testGoogleVision(apiKey: settings.googleVisionAPIKey, testJPEG: jpeg)
    }

    func clearCache() async {
        await service.clearCache()
    }
}

// MARK: - Network Actor (token cache, 7-day disk cache, 4s timeout, API clients)

actor PriceDataService {
    private struct OAuthToken {
        let accessToken: String
        let clientId: String
        let expiresAt: Date
    }

    private static let timeout: TimeInterval = 4.0
    private static let cacheTTL: TimeInterval = 7 * 24 * 60 * 60
    private static let maxCacheEntries = 500
    private static let clothingCategoryId = "11450"

    private let session: URLSession
    private var ebayToken: OAuthToken?
    private var cache: [String: PriceLookupBundle] = [:]
    private var cacheLoaded = false

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = Self.timeout
        config.timeoutIntervalForResource = Self.timeout
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    // MARK: Cache (session + 7 days on disk)

    nonisolated static func cacheKey(marketplace: PriceMarketplace, brand: String, item: String, size: String) -> String {
        let cleanBrand = cleanKeyword(brand).lowercased()
        let cleanItem = cleanKeyword(item).lowercased()
        let cleanSize = cleanKeyword(size).lowercased()
        guard !cleanBrand.isEmpty || !cleanItem.isEmpty else { return "" }
        return "\(marketplace.rawValue)|\(cleanBrand)|\(cleanItem)|\(cleanSize)"
    }

    func cached(for key: String) -> PriceLookupBundle? {
        loadCacheIfNeeded()
        guard let entry = cache[key] else { return nil }
        if Date().timeIntervalSince(entry.cachedAt) > Self.cacheTTL {
            cache[key] = nil
            return nil
        }
        return entry
    }

    func store(_ bundle: PriceLookupBundle, for key: String) {
        loadCacheIfNeeded()
        var stamped = bundle
        stamped.cachedAt = Date()
        cache[key] = stamped
        pruneAndSaveCache()
    }

    func clearCache() {
        cache = [:]
        cacheLoaded = true
        if let url = cacheURL { try? FileManager.default.removeItem(at: url) }
    }

    private var cacheURL: URL? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let dir = support.appendingPathComponent("PriceCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cache.json")
    }

    private func loadCacheIfNeeded() {
        guard !cacheLoaded else { return }
        cacheLoaded = true
        guard let url = cacheURL, let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([String: PriceLookupBundle].self, from: data) {
            let cutoff = Date().addingTimeInterval(-Self.cacheTTL)
            cache = decoded.filter { $0.value.cachedAt >= cutoff }
        }
    }

    private func pruneAndSaveCache() {
        let cutoff = Date().addingTimeInterval(-Self.cacheTTL)
        cache = cache.filter { $0.value.cachedAt >= cutoff }
        if cache.count > Self.maxCacheEntries {
            let oldest = cache.sorted { $0.value.cachedAt < $1.value.cachedAt }.prefix(cache.count - Self.maxCacheEntries)
            oldest.forEach { cache[$0.key] = nil }
        }
        guard let url = cacheURL else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(cache) {
            try? data.write(to: url, options: .atomic)
        }
    }

    // MARK: Parallel fetch

    func fetchBundle(brand: String, item: String, size: String, imageJPEG: Data?,
                     settings: PriceDataSettings, runSoldFetch: Bool, runEbay: Bool) async -> PriceLookupBundle {
        let query = buildQuery(brand: brand, item: item, size: size)
        async let soldTask: PriceEvidence? = runSoldFetch && !query.isEmpty
            ? fetchSoldFetch(query: query, marketplace: settings.marketplace, apiKey: settings.soldFetchAPIKey)
            : nil
        async let ebayTask: PriceEvidence? = runEbay
            ? fetchEbayAsking(query: query, imageJPEG: imageJPEG, settings: settings)
            : nil
        return PriceLookupBundle(sold: await soldTask, asking: await ebayTask, cachedAt: Date())
    }

    // MARK: 1. eBay Browse API

    private func getEbayToken(clientId: String, clientSecret: String) async throws -> String {
        let id = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        if let cached = ebayToken, cached.clientId == id, Date() < cached.expiresAt {
            return cached.accessToken
        }
        guard let url = URL(string: "https://api.ebay.com/identity/v1/oauth2/token") else {
            throw PriceError.invalidURL
        }
        let creds = Data("\(id):\(secret)".utf8).base64EncodedString()
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = Self.timeout
        req.setValue("Basic \(creds)", forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("grant_type=client_credentials&scope=https%3A%2F%2Fapi.ebay.com%2Foauth%2Fapi_scope".utf8)

        let (data, response) = try await session.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else {
            throw PriceError.http(status, "eBay OAuth failed")
        }
        let expiresIn = (json["expires_in"] as? NSNumber)?.doubleValue ?? 7200
        ebayToken = OAuthToken(accessToken: token, clientId: id,
                               expiresAt: Date().addingTimeInterval(max(expiresIn - 60, 60)))
        return token
    }

    private func fetchEbayAsking(query: String, imageJPEG: Data?, settings: PriceDataSettings) async -> PriceEvidence? {
        guard let token = try? await getEbayToken(clientId: settings.ebayClientId, clientSecret: settings.ebayClientSecret) else {
            return nil
        }
        let marketplace = settings.marketplace
        async let keywordRes = query.isEmpty ? nil : ebayKeywordSearch(query: query, marketplace: marketplace, token: token)
        async let imageRes = imageJPEG == nil ? nil : ebayImageSearch(imageJPEG: imageJPEG!, marketplace: marketplace, token: token)

        let kw = await keywordRes
        let img = await imageRes

        let combined = mergeEbayResponses(keyword: kw, visual: img, marketplace: marketplace)
        return combined
    }

    private struct EbayRawResult {
        let total: Int
        let prices: [Double]
        let currency: String
        let links: [PriceLink]
    }

    private func ebayKeywordSearch(query: String, marketplace: PriceMarketplace, token: String) async -> EbayRawResult? {
        var comps = URLComponents(string: "https://api.ebay.com/buy/browse/v1/item_summary/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "category_ids", value: Self.clothingCategoryId),
            URLQueryItem(name: "filter", value: "conditionIds:{3000}"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = Self.timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(marketplace.rawValue, forHTTPHeaderField: "X-EBAY-C-MARKETPLACE-ID")

        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parseEbaySummaries(data, defaultCurrency: marketplace.currencyCode)
    }

    private func ebayImageSearch(imageJPEG: Data, marketplace: PriceMarketplace, token: String) async -> EbayRawResult? {
        var comps = URLComponents(string: "https://api.ebay.com/buy/browse/v1/item_summary/search_by_image")
        comps?.queryItems = [
            URLQueryItem(name: "category_ids", value: Self.clothingCategoryId),
            URLQueryItem(name: "filter", value: "conditionIds:{3000}"),
            URLQueryItem(name: "limit", value: "20"),
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = Self.timeout
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(marketplace.rawValue, forHTTPHeaderField: "X-EBAY-C-MARKETPLACE-ID")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["image": imageJPEG.base64EncodedString()])

        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return parseEbaySummaries(data, defaultCurrency: marketplace.currencyCode)
    }

    private func parseEbaySummaries(_ data: Data, defaultCurrency: String) -> EbayRawResult? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let total = (json["total"] as? NSNumber)?.intValue ?? 0
        let summaries = json["itemSummaries"] as? [[String: Any]] ?? []
        var prices: [Double] = []
        var links: [PriceLink] = []
        var detectedCurrency = defaultCurrency
        for item in summaries {
            guard let priceObj = item["price"] as? [String: Any],
                  let value = Self.parseNumber(priceObj["value"]), value > 0 else { continue }
            let currency = (priceObj["currency"] as? String) ?? defaultCurrency
            if prices.isEmpty { detectedCurrency = currency }
            prices.append(value)
            if links.count < 5, let webUrl = item["itemWebUrl"] as? String, !webUrl.isEmpty {
                let title = Self.sanitizeText(item["title"] as? String ?? "eBay listing", max: 90)
                links.append(PriceLink(title: title, url: webUrl, price: value, currency: currency))
            }
        }
        return EbayRawResult(total: max(total, prices.count), prices: prices, currency: detectedCurrency, links: links)
    }

    private func mergeEbayResponses(keyword: EbayRawResult?, visual: EbayRawResult?, marketplace: PriceMarketplace) -> PriceEvidence? {
        let prices: [Double]
        let links: [PriceLink]
        let currency: String
        let activeTotal: Int
        let source: String

        if let kw = keyword, !kw.prices.isEmpty {
            // Keyword active count reflects true market competition; blend in visual comps when available
            prices = kw.prices + (visual?.prices.prefix(8).map { $0 } ?? [])
            links = kw.links + (visual?.links.prefix(2).map { $0 } ?? [])
            currency = kw.currency
            activeTotal = kw.total
            source = (visual?.prices.isEmpty == false)
                ? "eBay Browse + Image (\(marketplace.rawValue))"
                : "eBay Browse (\(marketplace.rawValue))"
        } else if let vis = visual, !vis.prices.isEmpty {
            prices = vis.prices
            links = vis.links
            currency = vis.currency
            activeTotal = vis.total
            source = "eBay Image Search (\(marketplace.rawValue))"
        } else {
            return nil
        }

        guard let stats = PriceStats.trimmed(prices) else { return nil }
        return PriceEvidence(
            kind: .asking,
            source: source,
            currency: currency,
            median: stats.median,
            low: stats.low,
            high: stats.high,
            sampleCount: stats.count,
            activeCount: activeTotal,
            soldCount90d: nil,
            medianDaysSinceSale: nil,
            sellThroughRate: nil,
            date: Date(),
            links: Array(links.prefix(5))
        )
    }

    // MARK: 2. SoldFetch REST API

    private func fetchSoldFetch(query: String, marketplace: PriceMarketplace, apiKey: String) async -> PriceEvidence? {
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else { return nil }
        if let result = await soldFetchRequest(query: query, site: marketplace.soldFetchSite,
                                               defaultCurrency: marketplace.currencyCode, apiKey: trimmedKey) {
            return result
        }
        // Fallback: if regional site (e.g. ebay.ca) returned 400/unsupported, retry on ebay.com
        if marketplace != .ebayUS {
            return await soldFetchRequest(query: query, site: "ebay.com", defaultCurrency: "USD", apiKey: trimmedKey)
        }
        return nil
    }

    private func soldFetchRequest(query: String, site: String, defaultCurrency: String, apiKey: String) async -> PriceEvidence? {
        var comps = URLComponents(string: "https://soldfetch.com/v1/scrape")
        comps?.queryItems = [
            URLQueryItem(name: "keyword", value: query),
            URLQueryItem(name: "ebaySite", value: site),
            URLQueryItem(name: "sold", value: "true"),
            URLQueryItem(name: "count", value: "60"),
        ]
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = Self.timeout
        req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }

        let rawItems = (json["items"] as? [[String: Any]]) ?? (json["results"] as? [[String: Any]]) ?? []
        guard !rawItems.isEmpty else { return nil }

        let now = Date()
        let maxAgeDays = 90.0
        var prices: [Double] = []
        var agesDays: [Double] = []
        var links: [PriceLink] = []
        var currency = defaultCurrency

        for item in rawItems {
            let price = Self.parseNumber(item["soldPrice"]) ?? Self.parseNumber(item["price"])
            guard let price, price > 0 else { continue }
            let dateRaw = (item["endedAt"] as? String) ?? (item["sold_date"] as? String) ?? (item["soldDate"] as? String)
            if let date = Self.parseSoldDate(dateRaw) {
                let days = max(0, now.timeIntervalSince(date) / 86_400.0)
                if days > maxAgeDays { continue }
                agesDays.append(days)
            }
            if prices.isEmpty, let c = (item["soldCurrency"] as? String) ?? (item["currency"] as? String), !c.isEmpty {
                currency = c
            }
            prices.append(price)
            if links.count < 5, let itemUrl = (item["url"] as? String) ?? (item["itemWebUrl"] as? String), !itemUrl.isEmpty {
                let title = Self.sanitizeText(item["title"] as? String ?? "Sold listing", max: 90)
                links.append(PriceLink(title: title, url: itemUrl, price: price, currency: currency))
            }
        }

        guard let stats = PriceStats.trimmed(prices) else { return nil }
        let medianDays = agesDays.isEmpty ? nil : PriceStats.median(sorted: agesDays.sorted())
        return PriceEvidence(
            kind: .sold,
            source: "SoldFetch (\(site))",
            currency: currency,
            median: stats.median,
            low: stats.low,
            high: stats.high,
            sampleCount: stats.count,
            activeCount: nil,
            soldCount90d: stats.count,
            medianDaysSinceSale: medianDays,
            sellThroughRate: nil,
            date: now,
            links: links
        )
    }

    // MARK: 3. Google Cloud Vision Web Detection

    func webDetection(imageJPEG: Data, apiKey: String) async -> VisionWebHints? {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, let url = URL(string: "https://vision.googleapis.com/v1/images:annotate") else { return nil }
        let payload: [String: Any] = [
            "requests": [[
                "image": ["content": imageJPEG.base64EncodedString()],
                "features": [["type": "WEB_DETECTION", "maxResults": 8]],
            ]],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = Self.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)

        guard let (data, response) = try? await session.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let responses = json["responses"] as? [[String: Any]],
              let web = responses.first?["webDetection"] as? [String: Any] else { return nil }

        let guesses = (web["bestGuessLabels"] as? [[String: Any]] ?? [])
            .compactMap { ($0["label"] as? String).map { Self.sanitizeText($0, max: 60) } }
            .filter { !$0.isEmpty }
        let entities = (web["webEntities"] as? [[String: Any]] ?? [])
            .filter { (($0["score"] as? NSNumber)?.doubleValue ?? 0) >= 0.5 }
            .compactMap { ($0["description"] as? String).map { Self.sanitizeText($0, max: 60) } }
            .filter { !$0.isEmpty }
        let titles = (web["pagesWithMatchingImages"] as? [[String: Any]] ?? [])
            .compactMap { ($0["pageTitle"] as? String).map { Self.sanitizeText($0, max: 80) } }
            .filter { !$0.isEmpty }

        let hints = VisionWebHints(bestGuessLabels: guesses, entities: entities, pageTitles: titles)
        return hints.isEmpty ? nil : hints
    }

    // MARK: Settings Test Methods

    func testEbay(settings: PriceDataSettings) async -> (ok: Bool, message: String) {
        guard settings.hasEbayKeys else { return (false, "Enter Client ID and Client Secret first") }
        ebayToken = nil
        do {
            let token = try await getEbayToken(clientId: settings.ebayClientId, clientSecret: settings.ebayClientSecret)
            if let res = await ebayKeywordSearch(query: "Patagonia Synchilla", marketplace: settings.marketplace, token: token) {
                return (true, "OK – \(res.total) active listings on \(settings.marketplace.rawValue)")
            }
            return (true, "OK – token valid (no results on test query)")
        } catch let err as PriceError {
            return (false, err.localizedDescription)
        } catch {
            return (false, "eBay unreachable or timed out")
        }
    }

    func testSoldFetch(settings: PriceDataSettings) async -> (ok: Bool, message: String) {
        let key = settings.soldFetchAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return (false, "Enter your SoldFetch API key first") }
        var comps = URLComponents(string: "https://soldfetch.com/v1/scrape")
        comps?.queryItems = [
            URLQueryItem(name: "keyword", value: "Patagonia Synchilla"),
            URLQueryItem(name: "ebaySite", value: settings.marketplace.soldFetchSite),
            URLQueryItem(name: "sold", value: "true"),
            URLQueryItem(name: "count", value: "10"),
        ]
        guard let url = comps?.url else { return (false, "Invalid URL") }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = Self.timeout
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 400 && settings.marketplace != .ebayUS {
                // Retry with ebay.com to check whether only the regional site was rejected
                if let fallback = await soldFetchRequest(query: "Patagonia Synchilla", site: "ebay.com", defaultCurrency: "USD", apiKey: key) {
                    return (true, "OK – \(fallback.sampleCount) sold comps (via ebay.com)")
                }
            }
            guard status == 200 else {
                return (false, status == 401 || status == 403 ? "Invalid API key (HTTP \(status))" : "HTTP \(status)")
            }
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let count = ((json?["items"] as? [[String: Any]]) ?? (json?["results"] as? [[String: Any]]) ?? []).count
            return (true, "OK – \(count) sold items returned")
        } catch {
            return (false, "SoldFetch unreachable or timed out")
        }
    }

    func testGoogleVision(apiKey: String, testJPEG: Data) async -> (ok: Bool, message: String) {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return (false, "Enter your Google Cloud API key first") }
        guard let url = URL(string: "https://vision.googleapis.com/v1/images:annotate") else { return (false, "Invalid URL") }
        let payload: [String: Any] = [
            "requests": [[
                "image": ["content": testJPEG.base64EncodedString()],
                "features": [["type": "WEB_DETECTION", "maxResults": 1]],
            ]],
        ]
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = Self.timeout
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(key, forHTTPHeaderField: "X-Goog-Api-Key")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        do {
            let (data, response) = try await session.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return (true, "OK – Vision API active") }
            let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
            let msg = (body?["error"] as? [String: Any])?["message"] as? String
            return (false, msg.map { "HTTP \(status): \(Self.sanitizeText($0, max: 60))" } ?? "HTTP \(status)")
        } catch {
            return (false, "Vision API unreachable or timed out")
        }
    }

    // MARK: Helpers & Sanitization

    enum PriceError: LocalizedError {
        case invalidURL
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .invalidURL: return "Invalid API address"
            case .http(let code, let note): return "\(note) (HTTP \(code))"
            }
        }
    }

    private func buildQuery(brand: String, item: String, size: String) -> String {
        [brand, item, size].map(Self.cleanKeyword).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Keeps only safe search characters so nothing unexpected ever reaches external price APIs.
    nonisolated static func cleanKeyword(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " '&.-"))
        let kept = String(text.unicodeScalars.filter { allowed.contains($0) }.map(Character.init))
        return String(kept.prefix(40)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Strips control characters and HTML tags from untrusted external API text.
    nonisolated static func sanitizeText(_ text: String, max: Int) -> String {
        let noTags = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        let flat = noTags.components(separatedBy: .controlCharacters).joined(separator: " ")
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String(flat.prefix(max))
    }

    /// Crops around the calibrated eye-level rack gaze point (respecting orientation) and scales for fast upload.
    /// `alreadyCropped` skips the gaze crop (just scales/encodes) for photos that are
    /// already an eye-level crop — cropping one again would throw away most of the frame.
    nonisolated static func gazeCroppedJPEG(_ image: UIImage, maxEdge: CGFloat = 512, quality: CGFloat = 0.65, alreadyCropped: Bool = false) -> Data? {
        guard !alreadyCropped else { return ImageTools.jpeg(image, maxEdge: maxEdge, quality: quality) }
        let cal = CameraCalibration.currentSnapshot()
        let cropped = ImageTools.cropGaze(image, gaze: cal.rackGaze, fraction: max(cal.cropFraction, 0.70))
        return ImageTools.jpeg(cropped, maxEdge: maxEdge, quality: quality)
    }

    private static func parseNumber(_ any: Any?) -> Double? {
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String {
            let cleaned = s.replacingOccurrences(of: "[^0-9.]", with: "", options: .regularExpression)
            return Double(cleaned)
        }
        return nil
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoBasic: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    private static let ymdFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let usDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d, yyyy"
        return f
    }()

    private static func parseSoldDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return isoFractional.date(from: trimmed)
            ?? isoBasic.date(from: trimmed)
            ?? ymdFormatter.date(from: String(trimmed.prefix(10)))
            ?? usDateFormatter.date(from: trimmed)
    }
}
