import SwiftUI
import UIKit

// MARK: - Settings → Price data section (Part B)

struct PriceDataSettingsSection: View {
    @ObservedObject var store: PriceDataStore
    @ObservedObject var likedStore: LikedItemsStore
    @ObservedObject var calendar: CalendarContextProvider

    @State private var ebayStatus: (ok: Bool, text: String)?
    @State private var soldFetchStatus: (ok: Bool, text: String)?
    @State private var visionStatus: (ok: Bool, text: String)?
    @State private var testingEbay = false
    @State private var testingSoldFetch = false
    @State private var testingVision = false
    @State private var cacheClearedNote = false

    var body: some View {
        Section {
            Picker("Marketplace", selection: $store.settings.marketplace) {
                ForEach(PriceMarketplace.allCases) { Text($0.label).tag($0) }
            }

            // 1. eBay Browse API
            Toggle("eBay Browse API (asking prices)", isOn: $store.settings.ebayEnabled)
            if store.settings.ebayEnabled {
                LabeledContent("eBay Client ID") {
                    TextField("App ID (Production)", text: $store.settings.ebayClientId)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                LabeledContent("eBay Client Secret") {
                    SecureField("Cert ID (Production)", text: $store.settings.ebayClientSecret)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Stepper(value: $store.settings.ebayCap, in: PriceDataSettings.ebayCapRange, step: 5) {
                    LabeledContent("eBay calls per scan", value: "max \(store.settings.ebayCap)")
                }
                testRow(label: "Test eBay", testing: testingEbay, result: ebayStatus) {
                    testingEbay = true
                    ebayStatus = nil
                    Task {
                        let res = await store.testEbay()
                        ebayStatus = (res.ok, res.message)
                        testingEbay = false
                    }
                }
            }

            // 2. SoldFetch
            Toggle("SoldFetch (real eBay sold prices)", isOn: $store.settings.soldFetchEnabled)
            if store.settings.soldFetchEnabled {
                LabeledContent("SoldFetch API key") {
                    SecureField("sf_…", text: $store.settings.soldFetchAPIKey)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Stepper(value: $store.settings.soldFetchCap, in: PriceDataSettings.soldFetchCapRange, step: 2) {
                    LabeledContent("SoldFetch lookups per scan", value: "max \(store.settings.soldFetchCap)")
                }
                testRow(label: "Test SoldFetch", testing: testingSoldFetch, result: soldFetchStatus) {
                    testingSoldFetch = true
                    soldFetchStatus = nil
                    Task {
                        let res = await store.testSoldFetch()
                        soldFetchStatus = (res.ok, res.message)
                        testingSoldFetch = false
                    }
                }
            }

            // 3. Google Cloud Vision Web Detection (optional, off by default)
            Toggle("Google Cloud Vision (brand fallback)", isOn: $store.settings.googleVisionEnabled)
            if store.settings.googleVisionEnabled {
                LabeledContent("Google Vision key") {
                    SecureField("AIza…", text: $store.settings.googleVisionAPIKey)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Stepper(value: $store.settings.visionCap, in: PriceDataSettings.visionCapRange, step: 2) {
                    LabeledContent("Vision calls per scan", value: "max \(store.settings.visionCap)")
                }
                testRow(label: "Test Google Vision", testing: testingVision, result: visionStatus) {
                    testingVision = true
                    visionStatus = nil
                    Task {
                        let res = await store.testGoogleVision()
                        visionStatus = (res.ok, res.message)
                        testingVision = false
                    }
                }
                Text("Google Cloud Vision has a free monthly tier (first 1,000 units/month) and is paid beyond that. Used only when Claude isn't sure of the brand.")
                    .font(.caption)
                    .foregroundStyle(Color.hudMuted)
            }

            LabeledContent("This scan lookups",
                           value: "eBay \(store.ebayCalls)/\(store.settings.ebayCap) · Sold \(store.soldFetchCalls)/\(store.settings.soldFetchCap) · Vision \(store.visionCalls)/\(store.settings.visionCap)")

            Button("Clear 7-day price cache", systemImage: "trash") {
                Task {
                    await store.clearCache()
                    cacheClearedNote = true
                }
            }
            if cacheClearedNote {
                Text("Price cache cleared.").font(.caption).foregroundStyle(Color.hudOK)
            }

            NavigationLink {
                LikedItemsView(store: likedStore)
            } label: {
                LabeledContent("Liked items library (on-device)", value: "\(likedStore.items.count)")
            }

            Toggle("Calendar awareness (today & tomorrow)", isOn: Binding(
                get: { calendar.isEnabled },
                set: { wantOn in Task { await calendar.setEnabled(wantOn) } }
            ))
            if let note = calendar.statusNote {
                Text(note).font(.caption).foregroundStyle(Color.hudWarn)
            }
        } header: {
            HUDLabel("Price data & awareness")
        } footer: {
            Text("""
            Real market lookups run only for flagged items or "price check", cached 7 days on this iPhone with a 4-second timeout. \
            With no keys entered, the app falls back to Claude estimates labeled "estimate". \
            All keys are stored only in this iPhone's Keychain. The eBay Client Secret lives on this phone only; fine for a personal sideloaded app, not for an App Store app. \
            Profile, contacts, calendar and location are never sent to price APIs.
            """)
        }
    }

    private func testRow(label: String, testing: Bool, result: (ok: Bool, text: String)?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(label, systemImage: "bolt.horizontal.circle")
                Spacer()
                if testing {
                    ProgressView()
                } else if let result {
                    Text(result.text)
                        .font(.caption)
                        .foregroundStyle(result.ok ? Color.hudOK : Color.hudBad)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
    }
}

// MARK: - Liked items visual library (Part D)

struct LikedItemsView: View {
    @ObservedObject var store: LikedItemsStore
    @State private var confirmClear = false

    var body: some View {
        List {
            if store.items.isEmpty {
                Text("No reference items yet. Say \"good call\", \"save it\", or \"I bought it\" while shopping — the iPhone stores a visual fingerprint on-device (free, no API) and highlights similar pieces on future trips.")
                    .font(.callout)
                    .foregroundStyle(Color.hudMuted)
            }
            ForEach(store.items) { item in
                HStack(spacing: 12) {
                    LikedThumbnail(url: store.photoURL(for: item))
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.headline)
                        Text("\(item.action.label) · \(item.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(item.action == .bought ? Color.hudGold : Color.hudOK)
                    }
                }
            }
            .onDelete { store.delete(at: $0) }

            if !store.items.isEmpty {
                Section {
                    Button("Clear all liked items", role: .destructive) { confirmClear = true }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hudKeyboardDismissible()
        .navigationTitle("Liked items (\(store.items.count))")
        .hudList()
        .confirmationDialog("Delete all \(store.items.count) liked reference items?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear all", role: .destructive) { store.clearAll() }
        }
    }
}

private struct LikedThumbnail: View {
    let url: URL?
    private let side: CGFloat = 52

    var body: some View {
        Group {
            if let url, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "heart.fill").foregroundStyle(Color.hudGold)
            }
        }
        .frame(width: side, height: side)
        .background(Color.hudPanel)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: - Price evidence detail view (for Finds log & Shortlist)

struct PriceEvidenceDetailView: View {
    let title: String
    let resale: String
    let verdictReason: String?
    let evidence: PriceEvidence?
    let photoURL: URL?
    var listingDraft: ListingDraft? = nil

    @State private var copiedDraft = false

    var body: some View {
        List {
            if let photoURL, let image = UIImage(contentsOfFile: photoURL.path) {
                Section {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 240)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
            if let draft = listingDraft {
                Section(hud: "Listing draft") {
                    Text(draft.title).font(.headline)
                    if !draft.suggestedPrice.isEmpty {
                        LabeledContent("Suggested price", value: draft.suggestedPrice)
                    }
                    if !draft.size.isEmpty {
                        LabeledContent("Size", value: draft.size)
                    }
                    if !draft.conditionNotes.isEmpty {
                        LabeledContent("Condition", value: draft.conditionNotes)
                    }
                    if !draft.description.isEmpty {
                        Text(draft.description).font(.callout).foregroundStyle(Color.hudMuted)
                    }
                    Button {
                        UIPasteboard.general.string = draft.clipboardText
                        copiedDraft = true
                    } label: {
                        Label(copiedDraft ? "Copied to clipboard" : "Copy listing",
                              systemImage: copiedDraft ? "checkmark.circle.fill" : "doc.on.doc")
                    }
                }
            }
            Section(hud: "Price evidence") {
                if let evidence {
                    LabeledContent("Range", value: evidence.displayRange)
                    LabeledContent("Median", value: "\(evidence.currencySymbol)\(Int(evidence.median.rounded()))")
                    LabeledContent("Source", value: evidence.source)
                    if let sold = evidence.soldCount90d {
                        LabeledContent("Sold (90 days)", value: "\(sold)")
                    }
                    if let active = evidence.activeCount {
                        LabeledContent("Active listings", value: "\(active)")
                    }
                    if let str = evidence.sellThroughRate {
                        LabeledContent("Sell-through", value: "\(Int((str * 100).rounded()))%")
                    }
                    if let days = evidence.medianDaysSinceSale {
                        LabeledContent("Median age", value: "\(Int(days.rounded())) days")
                    }
                    LabeledContent("Checked", value: evidence.date.formatted(date: .abbreviated, time: .shortened))
                } else if !resale.isEmpty {
                    LabeledContent("Estimate", value: resale)
                } else {
                    Text("No price evidence saved for this item.").foregroundStyle(Color.hudMuted)
                }
                if let reason = verdictReason, !reason.isEmpty {
                    LabeledContent("Verdict note", value: reason)
                }
            }
            if let links = evidence?.links, !links.isEmpty {
                Section(hud: "eBay listings") {
                    ForEach(links) { link in
                        if let url = link.validURL {
                            Link(destination: url) {
                                HStack {
                                    Text(link.title).lineLimit(2)
                                    Spacer()
                                    if let price = link.priceLabel {
                                        Text(price).foregroundStyle(Color.hudGold).font(.caption.monospacedDigit())
                                    }
                                    Image(systemName: "arrow.up.right.square").foregroundStyle(Color.hudCyan)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hudKeyboardDismissible()
        .navigationTitle(title)
        .hudList()
    }
}
