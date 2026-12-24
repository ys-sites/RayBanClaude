import SwiftUI
import UIKit

enum ThriftFormat {
    @MainActor
    static func scanLine(_ scanner: ThriftScanner, lookups: Int = 0) -> String {
        "Scans \(scanner.scanCount) · lookups \(lookups) · about $\(String(format: "%.2f", scanner.costSoFar))"
    }
}

// MARK: - Settings section

struct ThriftSettingsSection: View {
    @ObservedObject var store: ThriftStore
    @ObservedObject var scanner: ThriftScanner
    @ObservedObject var priceStore: PriceDataStore

    var body: some View {
        Section {
            Stepper(value: $store.settings.minResale, in: ThriftSettings.minResaleRange, step: 5) {
                LabeledContent("Minimum resale", value: "\(priceStore.settings.marketplace.currencySymbol)\(store.settings.minResale)")
            }
            // Sizes are edited in the style profile (one place for both modes)
            LabeledContent("Your sizes", value: store.settings.sizesText ?? "Set in Style profile")
            Picker("Resale platform", selection: $store.settings.platform) {
                ForEach(ResalePlatform.allCases) { Text($0.label).tag($0) }
            }
            Stepper(value: $store.settings.costLimit, in: ThriftSettings.costLimitRange, step: 0.10) {
                LabeledContent("Session cost limit", value: String(format: "$%.2f", store.settings.costLimit))
            }
            LabeledContent("This scan", value: ThriftFormat.scanLine(scanner, lookups: priceStore.totalLookups))
            Toggle("Tick when a frame is sent", isOn: $store.settings.tickSound)
            NavigationLink {
                ThriftCheatSheetView(store: store)
            } label: {
                LabeledContent("Brand cheat sheet",
                               value: "\(store.settings.flagBrands.count) flag · \(store.settings.skipBrands.count) skip")
            }
            NavigationLink {
                ThriftFindsView(store: store)
            } label: {
                LabeledContent("Finds log", value: "\(store.finds.count)")
            }
        } header: {
            HUDLabel("Thrift")
        } footer: {
            Text("""
            While you thrift, the glasses camera takes two pictures a second. When you pause on a piece, one picture goes to \
            Claude. Jarvis speaks up for pieces that look great or are worth at least your minimum. Scanning stops after \
            30 minutes, when you take off or fold the glasses, or at the cost limit. Prices are rough estimates.
            """)
        }
    }
}

// MARK: - Cheat sheet editor

struct ThriftCheatSheetView: View {
    @ObservedObject var store: ThriftStore
    @State private var newName = ""
    @State private var newNote = ""
    @State private var newKind: ThriftBrand.Kind = .flag
    @State private var confirmReset = false

    var body: some View {
        List {
            Section {
                TextField("Brand", text: $newName)
                    .autocorrectionDisabled()
                TextField("Note (optional, e.g. \"Made in Canada only\")", text: $newNote)
                Picker("List", selection: $newKind) {
                    Text("Flag").tag(ThriftBrand.Kind.flag)
                    Text("Skip").tag(ThriftBrand.Kind.skip)
                }
                .pickerStyle(.segmented)
                Button("Add brand", systemImage: "plus.circle", action: add)
                    .disabled(trimmedName.isEmpty)
            } header: {
                HUDLabel("Add")
            }
            brandSection(.flag, title: "Flag – worth a look",
                         footer: "Claude pays extra attention to these and calls them out when the resale is high enough.")
            brandSection(.skip, title: "Skip – never announce",
                         footer: "Mall and fast-fashion brands. A scan never speaks up for these.")
            Section {
                Button("Restore the starter list", role: .destructive) { confirmReset = true }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Cheat sheet")
        .hudList()
        .confirmationDialog("Replace your list with the starter list?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Restore starter list", role: .destructive) { store.settings.brands = ThriftSettings.starterBrands }
        }
    }

    private var trimmedName: String { newName.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func add() {
        guard !trimmedName.isEmpty else { return }
        let note = newNote.trimmingCharacters(in: .whitespacesAndNewlines)
        store.settings.brands.append(ThriftBrand(name: trimmedName, note: note, kind: newKind))
        newName = ""
        newNote = ""
    }

    private func brandSection(_ kind: ThriftBrand.Kind, title: String, footer: String) -> some View {
        let brands = store.settings.brands.filter { $0.kind == kind }
        return Section {
            ForEach(brands) { brand in
                VStack(alignment: .leading, spacing: 2) {
                    Text(brand.name)
                    if !brand.note.isEmpty {
                        Text(brand.note).font(.caption).foregroundStyle(Color.hudMuted)
                    }
                }
            }
            .onDelete { offsets in
                let ids = Set(offsets.map { brands[$0].id })
                store.settings.brands.removeAll { ids.contains($0.id) }
            }
        } header: {
            HUDLabel(title)
        } footer: {
            Text(footer)
        }
    }
}

// MARK: - Finds log

struct ThriftFindsView: View {
    @ObservedObject var store: ThriftStore
    @State private var exportItems: [URL]?

    var body: some View {
        List {
            if store.finds.isEmpty {
                Text("No finds yet. While scanning, say \"good call\" or \"bad call\" after a find, or \"save that\" for the item in front of you.")
                    .font(.callout)
                    .foregroundStyle(Color.hudMuted)
            }
            ForEach(store.finds) { find in
                NavigationLink {
                    PriceEvidenceDetailView(
                        title: title(for: find),
                        resale: find.resale,
                        verdictReason: find.verdictReason,
                        evidence: find.priceEvidence,
                        photoURL: store.photoURL(for: find),
                        listingDraft: find.listingDraft
                    )
                } label: {
                    HStack(spacing: 12) {
                        FindThumbnail(url: store.photoURL(for: find))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(title(for: find)).font(.headline)
                            if let ev = find.priceEvidence {
                                Text(ev.displayRange).font(.subheadline).foregroundStyle(Color.hudGold)
                                Text(ev.detailLine).font(.caption2).foregroundStyle(Color.hudMuted).lineLimit(1)
                            } else if !find.resale.isEmpty {
                                Text(find.resale).font(.subheadline).foregroundStyle(Color.hudGold)
                            }
                            Text("\(find.verdict.label) · \(find.date.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(verdictColor(find.verdict))
                        }
                    }
                }
            }
            .onDelete { store.deleteFinds(at: $0) }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Finds")
        .hudList()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Export", systemImage: "square.and.arrow.up") {
                    let urls = store.exportFiles()
                    if !urls.isEmpty { exportItems = urls }
                }
                .disabled(store.finds.isEmpty)
            }
        }
        .sheet(isPresented: Binding(get: { exportItems != nil }, set: { if !$0 { exportItems = nil } })) {
            if let exportItems { ActivityView(items: exportItems) }
        }
    }

    private func title(for find: ThriftFind) -> String {
        let text = [find.brand, find.item].filter { !$0.isEmpty }.joined(separator: " – ")
        return text.isEmpty ? "Saved item" : text
    }

    private func verdictColor(_ verdict: ThriftFind.Verdict) -> Color {
        switch verdict {
        case .good: return .hudOK
        case .bad: return .hudBad
        case .bought: return .hudGold
        case .none: return .hudMuted
        }
    }
}

private struct FindThumbnail: View {
    let url: URL?
    private let side: CGFloat = 56

    var body: some View {
        Group {
            if let url, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "tag").foregroundStyle(Color.hudMuted)
            }
        }
        .frame(width: side, height: side)
        .background(Color.hudPanel)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// The iOS share sheet (Files, AirDrop, Mail …) for the exported CSV and photos
struct ActivityView: UIViewControllerRepresentable {
    let items: [URL]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
