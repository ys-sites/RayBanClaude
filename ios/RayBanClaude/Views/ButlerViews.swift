import SwiftUI
import UIKit

// MARK: - Trip Journal View (Upgrade 9 Part B + Upgrade 10 Tailor Shop Aesthetic)

struct TripJournalView: View {
    @ObservedObject var tripStore: TripStore
    @ObservedObject var itemStore: UnifiedItemStore

    var body: some View {
        List {
            if let active = tripStore.activeTrip {
                Section {
                    tripSummaryCard(active)
                } header: {
                    Text("Active trip")
                }
            }
            Section {
                let past = tripStore.trips.filter { !$0.isActive }
                if past.isEmpty && tripStore.activeTrip == nil {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No trips recorded yet, sir.")
                            .font(.hudDisplay(17))
                        Text("Say \"Jarvis, we're at Renaissance\" when you walk into a shop to track your basket, budget, and finds.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                } else {
                    ForEach(past) { trip in
                        NavigationLink {
                            TripDetailView(trip: trip, itemStore: itemStore)
                        } label: {
                            tripRow(trip)
                        }
                    }
                }
            } header: {
                Text("Past trips")
            }
        }
        .listStyle(.insetGrouped)
        .hudKeyboardDismissible()
        .navigationTitle("Trip journal")
    }

    private func tripSummaryCard(_ trip: TripRecord) -> some View {
        let tripItems = itemStore.items(inTrip: trip.id)
        let basket = tripItems.filter { $0.status == .inBasket || $0.status == .bought }
        let tagSum = basket.compactMap(\.tagPrice).reduce(0, +)
        let valueSum = basket.map(\.estimatedValue).reduce(0, +)
        return NavigationLink {
            TripDetailView(trip: trip, itemStore: itemStore)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(trip.storeName)
                        .font(.hudDisplay(20))
                    Spacer()
                    Text("Active")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Text("\(basket.count) in basket · Tag CA$\(Int(tagSum.rounded())) vs Est. CA$\(Int(valueSum.rounded()))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                if trip.budget > 0 {
                    let left = max(0, trip.budget - tagSum)
                    Text("Budget remaining: CA$\(Int(left.rounded())) of CA$\(Int(trip.budget.rounded()))")
                        .font(.caption)
                        .foregroundStyle(tagSum > trip.budget ? .red : .secondary)
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func tripRow(_ trip: TripRecord) -> some View {
        let boughtCount = itemStore.bought(inTrip: trip.id).count
        let totalSeen = itemStore.items(inTrip: trip.id).count
        return VStack(alignment: .leading, spacing: 4) {
            Text(trip.storeName)
                .font(.hudDisplay(17))
            Text("\(trip.startedAt.formatted(date: .abbreviated, time: .shortened)) · \(boughtCount) bought · \(totalSeen) logged")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

struct TripDetailView: View {
    let trip: TripRecord
    @ObservedObject var itemStore: UnifiedItemStore

    var body: some View {
        let tripItems = itemStore.items(inTrip: trip.id)
        List {
            Section("Overview") {
                LabeledContent("Store", value: trip.storeName)
                LabeledContent("Started", value: trip.startedAt.formatted(date: .abbreviated, time: .shortened))
                if trip.budget > 0 {
                    LabeledContent("Budget", value: "CA$\(Int(trip.budget.rounded()))")
                }
                let tagSum = tripItems.filter { $0.status == .inBasket || $0.status == .bought }.compactMap(\.tagPrice).reduce(0, +)
                let valSum = tripItems.filter { $0.status == .inBasket || $0.status == .bought }.map(\.estimatedValue).reduce(0, +)
                LabeledContent("Tagged total", value: "CA$\(Int(tagSum.rounded()))")
                LabeledContent("Estimated value", value: "CA$\(Int(valSum.rounded()))")
            }

            if !trip.tryOns.isEmpty {
                Section("Fitting room try-ons") {
                    ForEach(trip.tryOns) { t in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(t.label).font(.hudDisplay(15))
                            Text(t.verdict).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Section("Items (\(tripItems.count))") {
                if tripItems.isEmpty {
                    Text("No items logged on this trip yet, sir.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tripItems) { item in
                        NavigationLink {
                            UnifiedItemDetailView(item: item, itemStore: itemStore)
                        } label: {
                            UnifiedItemRow(item: item, itemStore: itemStore)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hudKeyboardDismissible()
        .navigationTitle(trip.storeName)
    }
}

// MARK: - Unified Item Row & Photo-First Detail View (Upgrades 9, 10 & 11)

struct UnifiedItemRow: View {
    let item: UnifiedItem
    @ObservedObject var itemStore: UnifiedItemStore

    var body: some View {
        HStack(spacing: 12) {
            itemThumb
            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.hudDisplay(17))
                    .lineLimit(1)
                HStack(spacing: 8) {
                    Text(item.status.label)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    if !item.conditionGrade.isEmpty {
                        Text("Grade \(item.conditionGrade)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(gradeColor(item.conditionGrade))
                    }
                    if let ev = item.priceEvidence, ev.median > 0 {
                        Text(ev.displayRange)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !item.resaleText.isEmpty {
                        Text(item.resaleText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var itemThumb: some View {
        if let file = item.photoFiles.first, let url = itemStore.photoURL(file: file),
           let ui = UIImage(contentsOfFile: url.path) {
            Image(uiImage: ui)
                .resizable()
                .scaledToFill()
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.12))
                .frame(width: 48, height: 48)
                .overlay(Image(systemName: "tshirt").foregroundStyle(.secondary))
        }
    }

    private func gradeColor(_ grade: String) -> Color {
        switch grade.uppercased() {
        case "A", "B": return .green
        case "C": return .orange
        default: return .red
        }
    }
}

struct UnifiedItemDetailView: View {
    private let opened: UnifiedItem
    @ObservedObject private var itemStore: UnifiedItemStore
    /// The current state, so that a new status shows at once
    private var item: UnifiedItem { itemStore.items.first { $0.id == opened.id } ?? opened }

    init(item: UnifiedItem, itemStore: UnifiedItemStore) {
        self.opened = item
        self.itemStore = itemStore
    }

    var body: some View {
        List {
            if let file = item.photoFiles.first, let url = itemStore.photoURL(file: file),
               let ui = UIImage(contentsOfFile: url.path) {
                Section {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 280)
                        .frame(maxWidth: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            }

            Section("Details") {
                Text(item.title.capitalizedFirst)
                    .font(.hudDisplay(22))
                LabeledContent("Status", value: item.status.label)
                if !item.size.isEmpty { LabeledContent("Size", value: item.size) }
                if !item.material.isEmpty { LabeledContent("Material", value: item.material) }
                if let tag = item.tagPrice, tag > 0 {
                    LabeledContent("Store tag", value: "CA$\(Int(tag.rounded()))")
                }
                if let ev = item.priceEvidence, ev.median > 0 {
                    LabeledContent("Value", value: ev.displayRange)
                    Text(ev.detailLine).font(.caption).foregroundStyle(.secondary)
                } else if !item.resaleText.isEmpty {
                    LabeledContent("Estimate", value: item.resaleText)
                }
                if !item.verdict.isEmpty { LabeledContent("Verdict", value: item.verdict) }
                if !item.storeName.isEmpty { LabeledContent("Store", value: item.storeName) }
            }

            if !item.conditionGrade.isEmpty || !item.flaws.isEmpty || !item.conditionNotes.isEmpty {
                Section("Condition") {
                    if !item.conditionGrade.isEmpty {
                        let scoreText = item.conditionScore.map { " (\($0)/10)" } ?? ""
                        let confText = item.conditionConfidence.isEmpty ? "" : " · \(item.conditionConfidence) confidence"
                        LabeledContent("Grade", value: "\(item.conditionGrade)\(scoreText)\(confText)")
                    }
                    if !item.inspectedViews.isEmpty {
                        LabeledContent("Views checked", value: item.inspectedViews.joined(separator: ", "))
                    }
                    if !item.conditionNotes.isEmpty {
                        Text(item.conditionNotes).font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(item.flaws) { flaw in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(flaw.type.capitalized) — \(flaw.location)")
                                .font(.subheadline.weight(.medium))
                            Text("\(flaw.severity.capitalized) · \(flaw.fixable ? "Likely fixable" : "Likely permanent")")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    if !item.inspectionPhotoFiles.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(item.inspectionPhotoFiles, id: \.self) { file in
                                    if let url = itemStore.photoURL(file: file), let ui = UIImage(contentsOfFile: url.path) {
                                        Image(uiImage: ui)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 72, height: 72)
                                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }

            if let draft = item.listingDraft {
                Section("Listing draft") {
                    Text(draft.title).font(.subheadline.weight(.medium))
                    Text(draft.description).font(.caption).foregroundStyle(.secondary)
                    Button("Copy listing draft") {
                        UIPasteboard.general.string = draft.clipboardText
                    }
                }
            }

            Section("Move to") {
                ForEach([ItemStatus.shortlisted, .inBasket, .bought, .putBack, .inCloset], id: \.self) { next in
                    if next != item.status {
                        Button(next.label) {
                            itemStore.setStatus(id: item.id, status: next)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .hudKeyboardDismissible()
        .navigationTitle("Item")
    }
}

// MARK: - My Stores View (Upgrade 9 Part F: Montreal store notes)

struct MyStoresView: View {
    @ObservedObject var tripStore: TripStore
    @State private var name = ""
    @State private var notes = ""

    var body: some View {
        List {
            Section("Add store note") {
                TextField("Store name (e.g. Renaissance, Eva B)", text: $name)
                TextField("Notes (restock days, best racks)", text: $notes)
                Button("Save store") {
                    tripStore.upsertStoreNote(storeName: name, note: notes)
                    name = ""
                    notes = ""
                }
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section("Saved stores") {
                if tripStore.stores.isEmpty {
                    Text("No store notes yet, sir. Dictate \"Note about this store…\" during a trip or add one above.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(tripStore.stores) { store in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(store.storeName).font(.hudDisplay(17))
                            Text(store.notes).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .onDelete(perform: tripStore.deleteStore)
                }
            }
        }
        .listStyle(.insetGrouped)
        .hudKeyboardDismissible()
        .navigationTitle("My stores")
    }
}


// MARK: - Editable Condition Multipliers (Upgrade 11)

struct ConditionMultipliersView: View {
    @State private var multipliers = ConditionMultipliers.load()

    var body: some View {
        Form {
            Section {
                multiplierRow(label: "Grade A (9–10, like new)", value: $multipliers.gradeA)
                multiplierRow(label: "Grade B (7–8, very good)", value: $multipliers.gradeB)
                multiplierRow(label: "Grade C (5–6, visible flaw)", value: $multipliers.gradeC)
                multiplierRow(label: "Grade D (3–4, fair / notable)", value: $multipliers.gradeD)
                multiplierRow(label: "Grade F (0–2, damaged)", value: $multipliers.gradeF)
            } header: {
                HUDLabel("Resale value multipliers")
            } footer: {
                Text("Applied to estimated resale value when grading flaws. Condition-matched comps are never double-discounted, and natural denim/workwear fade is protected.")
            }

            Section {
                Button("Reset to defaults") {
                    multipliers = ConditionMultipliers()
                    multipliers.save()
                }
            }
        }
        .hudKeyboardDismissible()
        .navigationTitle("Condition multipliers")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: multipliers) { _, updated in
            updated.save()
        }
    }

    private func multiplierRow(label: String, value: Binding<Double>) -> some View {
        Stepper(value: value, in: 0.05...1.20, step: 0.05) {
            HStack {
                Text(label)
                    .font(.subheadline)
                    .foregroundStyle(Color.hudInk)
                Spacer()
                Text("\(Int((value.wrappedValue * 100).rounded()))%")
                    .font(.hudMono(14))
                    .foregroundStyle(Color.hudGold)
            }
        }
    }
}
