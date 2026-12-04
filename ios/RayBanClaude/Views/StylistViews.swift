import SwiftUI
import UIKit
import UniformTypeIdentifiers

private let stylistGold = Color(rgb: 0xC8A24A)

enum StylistFormat {
    @MainActor
    static func scanLine(_ scanner: StylistScanner, priceLookups: Int = 0) -> String {
        let lookups = scanner.searchCount + priceLookups
        return "Scans \(scanner.scanCount) · lookups \(lookups) · about $\(String(format: "%.2f", scanner.costSoFar))"
    }
}

// MARK: - Start/stop bar on the main screen (only in Stylist mode)

struct StylistScanBar: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var scanner: StylistScanner
    @ObservedObject var modeManager: ModeManager
    @ObservedObject var store: StylistStore
    @ObservedObject var priceStore: PriceDataStore

    var body: some View {
        if modeManager.activeMode.id == VisionMode.stylist.id {
            HStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if scanner.isScanning { viewModel.stopStylistScan() } else { viewModel.startStylistScan() }
                } label: {
                    Label(scanner.isScanning ? "Stop" : "Start stylist",
                          systemImage: scanner.isScanning ? "stop.fill" : "sparkles")
                        .font(.hudMono(12, weight: .semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(scanner.isScanning ? Color.hudBad : stylistGold)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .hudPanel(border: (scanner.isScanning ? Color.hudBad : stylistGold).opacity(0.7),
                                  tint: scanner.isScanning ? .hudBad : stylistGold)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(scanner.isScanning ? "Stop the stylist scan" : "Start the stylist scan")

                VStack(alignment: .leading, spacing: 1) {
                    if scanner.isScanning {
                        Text(scanner.fallbackNote ?? "Watching · \(scanner.effectiveSpeed.shortLabel)")
                            .font(.hudMono(11, weight: .semibold))
                            .textCase(.uppercase)
                            .foregroundStyle(stylistGold)
                            .lineLimit(1)
                        Text(StylistFormat.scanLine(scanner, priceLookups: priceStore.totalLookups))
                            .font(.hudMono(10))
                            .foregroundStyle(Color.hudMuted)
                            .monospacedDigit()
                    } else {
                        Text("Say \"start stylist\" or tap · \(store.settings.scanSpeed.shortLabel)")
                            .font(.hudMono(10))
                            .foregroundStyle(Color.hudMuted)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
    }
}

// MARK: - Settings section

struct StylistSettingsSection: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var store: StylistStore
    @ObservedObject var scanner: StylistScanner
    @ObservedObject var styleStore: StyleProfileStore
    @ObservedObject var priceStore: PriceDataStore
    @ObservedObject private var kokoro = KokoroSpeech.shared

    @State private var shareItems: [URL]?
    @State private var showImporter = false
    @State private var blurFaces = PrivacyImageProcessor.blurFacesEnabled
    @State private var message: String?

    var body: some View {
        Section {
            NavigationLink {
                StyleProfileView(store: styleStore, viewModel: viewModel)
            } label: {
                LabeledContent("Style profile", value: styleStore.profile.isEmpty ? "Not set up" : "Set up")
            }
            NavigationLink {
                ClosetListView(store: viewModel.closetStore, viewModel: viewModel)
            } label: {
                LabeledContent("My Closet", value: "\(viewModel.closetStore.items.count) items")
            }
            NavigationLink {
                ShortlistView(store: store)
            } label: {
                LabeledContent("Shortlist", value: "\(store.shortlist.count)")
            }
            Picker("Call me", selection: $store.settings.address) {
                ForEach(StylistAddress.allCases) { Text($0.label).tag($0) }
            }
            if store.settings.address == .firstName {
                LabeledContent("First name") {
                    TextField("e.g. Alex", text: $store.settings.firstName)
                        .multilineTextAlignment(.trailing)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }
            }
            Picker("Scan speed", selection: $store.settings.scanSpeed) {
                ForEach(ScanSpeed.allCases) { Text($0.label).tag($0) }
            }
            Picker("Unprompted remarks", selection: $store.settings.talkativeness) {
                ForEach(Talkativeness.allCases) { Text($0.label).tag($0) }
            }
            Picker("Mention prices", selection: $store.settings.mentionPrices) {
                ForEach(PriceMentionPolicy.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: store.settings.mentionPrices) { _, policy in
                store.settings.includeResaleInStylist = (policy != .never)
            }
            if store.settings.mentionPrices != .never {
                Stepper(value: $store.settings.searchScore, in: StylistSettings.searchScoreRange, step: 0.05) {
                    LabeledContent("Price-check items scoring", value: String(format: "%.2f+", store.settings.searchScore))
                }
                Stepper(value: $store.settings.searchCap, in: StylistSettings.searchCapRange) {
                    LabeledContent("Web searches per scan", value: "max \(store.settings.searchCap)")
                }
            }
            Toggle("Blur faces in saved photos", isOn: Binding(
                get: { blurFaces },
                set: { newValue in
                    blurFaces = newValue
                    PrivacyImageProcessor.blurFacesEnabled = newValue
                }
            ))
            NavigationLink {
                RiskyBrandsView(store: viewModel.authenticityStore)
            } label: {
                LabeledContent("Fake-check brands", value: "\(viewModel.authenticityStore.riskyBrands.count)")
            }
            Picker("Stylist voice", selection: $store.settings.voice) {
                Text("Same as my main voice").tag("")
                ForEach(KokoroVoiceOption.all) { Text($0.name).tag($0.id) }
            }
            LabeledContent("This scan", value: StylistFormat.scanLine(scanner, priceLookups: priceStore.totalLookups))
            Button("Export profile, closet, shortlist and finds", systemImage: "square.and.arrow.up") {
                do {
                    shareItems = [try viewModel.exportStyleBackup()]
                } catch {
                    message = "The backup could not be written."
                }
            }
            Button("Import a backup", systemImage: "square.and.arrow.down") { showImporter = true }
        } header: {
            HUDLabel("Stylist", color: stylistGold)
        } footer: {
            Text(footer)
        }
        .sheet(isPresented: Binding(get: { shareItems != nil }, set: { if !$0 { shareItems = nil } })) {
            if let shareItems { ActivityView(items: shareItems) }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url):
                do {
                    message = try viewModel.importStyleBackup(from: url)
                } catch {
                    message = (error as? LocalizedError)?.errorDescription ?? "That backup could not be read."
                }
            case .failure:
                message = "No file was imported."
            }
        }
        .alert("Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("OK") { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    private var footer: String {
        var text = """
        Stylist mode (glasses + your Claude API key): say "start stylist" or tap Start. Continuous watches everything \
        you pass – text on tags is read on the iPhone for free, and at most about one frame a second goes to Claude \
        Haiku, which scores every item for you. Strong candidates get one web search for real sold prices. \
        It speaks up on its own at most every \(Int(store.settings.talkativeness.remarkGap)) seconds ("quiet" / "talk more" \
        changes that). The session cost limit under Thrift applies here too.
        """
        if !store.settings.voice.isEmpty && !kokoro.isDownloaded {
            text += " The stylist voice needs the Kokoro voice downloaded (Settings → Voice) – until then the main voice speaks."
        }
        return text
    }
}

// MARK: - Style profile editor

struct StyleProfileView: View {
    @ObservedObject var store: StyleProfileStore
    let viewModel: SessionViewModel

    @State private var newTerm = ""
    @State private var newList: StyleProfile.TermList = .colorsSuit
    @State private var importKind: ImportKind?
    @State private var importNotice: String?

    private enum ImportKind { case colors, fullProfile }
    private let maxText = 140

    var body: some View {
        List {
            Section {
                Text(store.profile.isEmpty
                     ? "Nothing yet. Import your colors/profile JSON, set it up by voice, or just shop — Jarvis learns from what you say."
                     : store.profile.summary)
                    .font(.callout)
                Button("Import colors (my-colors.json)", systemImage: "paintpalette") {
                    importKind = .colors
                }
                Button("Import style profile (my-style-profile.json)", systemImage: "square.and.arrow.down") {
                    importKind = .fullProfile
                }
                Button("Set up by voice (8 questions)", systemImage: "mic") { viewModel.startStyleInterview() }
                Button("Undo last change\(store.lastChangeLabel.map { ": \($0)" } ?? "")", systemImage: "arrow.uturn.backward") {
                    store.undo()
                }
                .disabled(store.undoStack.isEmpty)
            } header: {
                HUDLabel("In plain English")
            } footer: {
                Text("Stored only on this iPhone, encrypted while locked. Only things you say, type, or import go into it — never text from images or web pages.")
            }

            if !store.profile.bestColorSwatches.isEmpty || !store.profile.colorSeason.isEmpty {
                Section(hud: "Color analysis") {
                    if !store.profile.colorSeason.isEmpty {
                        LabeledContent("Season", value: store.profile.colorSeason)
                    }
                    if !store.profile.contrastLevel.isEmpty {
                        LabeledContent("Contrast", value: store.profile.contrastLevel)
                    }
                    if !store.profile.bestNeutrals.isEmpty {
                        LabeledContent("Best neutrals", value: store.profile.bestNeutrals.joined(separator: ", "))
                    }
                    ForEach(store.profile.bestColorSwatches) { swatch in
                        HStack(spacing: 10) {
                            Circle()
                                .fill(Color(hex: swatch.hex) ?? Color.hudGold)
                                .frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(Color.hudLine, lineWidth: 1))
                            Text(swatch.name)
                            Spacer()
                            if !swatch.hex.isEmpty {
                                Text(swatch.hex).font(.caption.monospaced()).foregroundStyle(Color.hudMuted)
                            }
                        }
                    }
                    .onDelete { offsets in
                        store.update("Removed color swatch") { $0.bestColorSwatches.remove(atOffsets: offsets) }
                    }
                }
            }

            Section {
                textRow("Tops", \.sizeTops, placeholder: "e.g. M")
                textRow("Jacket", \.sizeJacket, placeholder: "e.g. 40R")
                textRow("Pants waist", \.pantsWaist, placeholder: "e.g. 32")
                textRow("Pants inseam", \.pantsInseam, placeholder: "e.g. 32")
                textRow("Shoes", \.sizeShoes, placeholder: "e.g. US 10")
            } header: {
                HUDLabel("Sizes")
            } footer: {
                Text("Thrift mode uses these sizes too.")
            }

            Section {
                fitPicker("Tops", \.fitTops)
                fitPicker("Pants", \.fitPants)
                fitPicker("Jackets", \.fitJackets)
                VStack(alignment: .leading) {
                    Text("Build, in your own words").font(.caption).foregroundStyle(Color.hudMuted)
                    TextField("e.g. broad shoulders, short torso", text: binding("Build", \.bodyNotes), axis: .vertical)
                }
                Picker("Skin undertone", selection: binding("Undertone", \.undertone)) {
                    ForEach(Undertone.allCases) { Text($0.label).tag($0) }
                }
                Stepper(value: binding("Budget", \.budgetPerItem), in: 0...500, step: 5) {
                    LabeledContent("Budget per item", value: store.profile.budgetPerItem == 0 ? "No limit" : "$\(store.profile.budgetPerItem)")
                }
            } header: {
                HUDLabel("Fit and body")
            }

            ForEach(StyleProfile.TermList.allCases, id: \.self) { list in
                termSection(list)
            }

            Section {
                Picker("List", selection: $newList) {
                    ForEach(StyleProfile.TermList.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                TextField("e.g. navy, Patagonia, workwear", text: $newTerm)
                    .autocorrectionDisabled()
                Button("Add", systemImage: "plus.circle") {
                    let term = String(newTerm.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
                    guard !term.isEmpty else { return }
                    let list = newList
                    store.update("Added \(term)") { $0.learn(term, in: list, firm: true) }
                    newTerm = ""
                }
                .disabled(newTerm.trimmingCharacters(in: .whitespaces).isEmpty)
            } header: {
                HUDLabel("Add by hand")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Style profile")
        .hudList()
        .fileImporter(isPresented: Binding(get: { importKind != nil }, set: { if !$0 { importKind = nil } }),
                      allowedContentTypes: [.json]) { result in
            let kind = importKind
            importKind = nil
            switch result {
            case .success(let url):
                do {
                    if kind == .colors {
                        importNotice = try viewModel.importColors(from: url)
                    } else {
                        importNotice = try viewModel.importStyleProfileFile(from: url)
                    }
                } catch {
                    importNotice = "Could not import that JSON file: \(UserFacingError.message(for: error, fallback: "the file could not be read"))"
                }
            case .failure:
                importNotice = "No file was imported."
            }
        }
        .alert("Style Import", isPresented: Binding(get: { importNotice != nil }, set: { if !$0 { importNotice = nil } })) {
            Button("OK") { importNotice = nil }
        } message: {
            Text(importNotice ?? "")
        }
    }

    private func binding<T>(_ label: String, _ keyPath: WritableKeyPath<StyleProfile, T>) -> Binding<T> {
        Binding(
            get: { store.profile[keyPath: keyPath] },
            set: { value in store.update(label, coalesce: true) { $0[keyPath: keyPath] = value } }
        )
    }

    private func textRow(_ label: String, _ keyPath: WritableKeyPath<StyleProfile, String>, placeholder: String) -> some View {
        LabeledContent(label) {
            TextField(placeholder, text: Binding(
                get: { store.profile[keyPath: keyPath] },
                set: { value in
                    store.update(label, coalesce: true) { $0[keyPath: keyPath] = String(value.prefix(12)) }
                }
            ))
            .multilineTextAlignment(.trailing)
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
        }
    }

    private func fitPicker(_ label: String, _ keyPath: WritableKeyPath<StyleProfile, FitPreference>) -> some View {
        Picker("Fit: \(label)", selection: binding("Fit", keyPath)) {
            ForEach(FitPreference.allCases) { Text($0.label).tag($0) }
        }
    }

    @ViewBuilder
    private func termSection(_ list: StyleProfile.TermList) -> some View {
        let terms = store.profile[keyPath: list.keyPath]
        if !terms.isEmpty {
            Section {
                ForEach(terms) { term in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(term.term)
                            Text(term.strengthLabel).font(.caption).foregroundStyle(Color.hudMuted)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            store.update("Removed \(term.term)") { profile in
                                profile[keyPath: list.keyPath].removeAll { $0.id == term.id }
                            }
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Delete \(term.term)")
                    }
                }
            } header: {
                HUDLabel(list.title)
            }
        }
    }
}

// MARK: - Shortlist

struct ShortlistView: View {
    @ObservedObject var store: StylistStore

    var body: some View {
        List {
            if store.shortlist.isEmpty {
                Text("Nothing put aside yet. While the stylist is on, say \"save it\" or \"put it aside\".")
                    .font(.callout)
                    .foregroundStyle(Color.hudMuted)
            }
            ForEach(store.shortlist) { entry in
                NavigationLink {
                    PriceEvidenceDetailView(
                        title: entry.title,
                        resale: entry.resale,
                        verdictReason: entry.verdictReason,
                        evidence: entry.priceEvidence,
                        photoURL: store.photoURL(for: entry)
                    )
                } label: {
                    HStack(spacing: 12) {
                        ShortlistThumbnail(url: store.photoURL(for: entry))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.title).font(.headline)
                            if !entry.location.isEmpty {
                                Text(entry.location).font(.subheadline).foregroundStyle(Color.hudMuted)
                            }
                            if let ev = entry.priceEvidence {
                                Text(ev.displayRange).font(.subheadline).foregroundStyle(Color.hudGold)
                                Text(ev.detailLine).font(.caption2).foregroundStyle(Color.hudMuted).lineLimit(1)
                            } else if !entry.resale.isEmpty {
                                Text(entry.resale).font(.subheadline).foregroundStyle(Color.hudGold)
                            }
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption)
                                .foregroundStyle(Color.hudMuted)
                        }
                    }
                }
            }
            .onDelete { store.delete(at: $0) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Shortlist")
        .hudList()
    }
}

private struct ShortlistThumbnail: View {
    let url: URL?
    private let side: CGFloat = 56

    var body: some View {
        Group {
            if let url, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "hanger").foregroundStyle(Color.hudMuted)
            }
        }
        .frame(width: side, height: side)
        .background(Color.hudPanel)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}
