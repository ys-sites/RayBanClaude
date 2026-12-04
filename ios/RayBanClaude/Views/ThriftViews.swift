import SwiftUI
import UIKit

// MARK: - Start/stop bar on the main screen (only in Thrift mode)

struct ThriftScanBar: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var scanner: ThriftScanner
    @ObservedObject var modeManager: ModeManager
    @ObservedObject var priceStore: PriceDataStore

    private let green = Color(rgb: 0x16A34A)

    var body: some View {
        if modeManager.activeMode.id == VisionMode.thrift.id {
            HStack(spacing: 10) {
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    if scanner.isScanning { viewModel.stopThriftScan() } else { viewModel.startThriftScan() }
                } label: {
                    Label(scanner.isScanning ? "Stop scan" : "Start scan",
                          systemImage: scanner.isScanning ? "stop.fill" : "viewfinder")
                        .font(.hudMono(12, weight: .semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(scanner.isScanning ? Color.hudBad : green)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .hudPanel(border: (scanner.isScanning ? Color.hudBad : green).opacity(0.7),
                                  tint: scanner.isScanning ? .hudBad : green)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(scanner.isScanning ? "Stop thrift scanning" : "Start thrift scanning")

                if scanner.isScanning {
                    ScanningIndicator(color: green)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Scanning")
                            .font(.hudMono(11, weight: .semibold))
                            .textCase(.uppercase)
                            .foregroundStyle(green)
                        Text(ThriftFormat.scanLine(scanner, lookups: priceStore.totalLookups))
                            .font(.hudMono(10))
                            .foregroundStyle(Color.hudMuted)
                            .monospacedDigit()
                    }
                } else {
                    Text("Say \"start thrift mode\" or tap to scan the rack")
                        .font(.hudMono(10))
                        .foregroundStyle(Color.hudMuted)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
        }
    }
}

/// Pulsing dot while the live scan runs (static with "Reduce Motion")
private struct ScanningIndicator: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .shadow(color: color, radius: pulse ? 7 : 2)
            .opacity(pulse ? 1 : 0.55)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { pulse = true }
            }
            .accessibilityHidden(true)
    }
}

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
            // Sizes are edited in Settings → Stylist → Style profile (one place for both modes)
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
            Live scan (Thrift mode, glasses only, needs your Claude API key under No PC): the glasses camera stays on at a low frame rate. \
            When you stop on an item, one frame goes to Claude Haiku – it speaks only for a flagged brand worth at least the minimum resale. \
            Sizes add "your size" / "not your size". Scanning stops after 30 minutes, when you fold or take off the glasses, or at the cost limit. \
            Prices are rough US-dollar estimates, not appraisals.
            """)
        }
    }

    private func sizeField(_ label: String, text: Binding<String>, placeholder: String) -> some View {
        LabeledContent("Your size: \(label)") {
            TextField(placeholder, text: text)
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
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
