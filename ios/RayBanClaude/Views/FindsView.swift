import SwiftUI

/// Everything Jarvis has spotted or the user has saved, as picture cards
struct FindsView: View {
    @ObservedObject private var itemStore: UnifiedItemStore
    @ObservedObject private var tripStore: TripStore
    private let startThrifting: () -> Void
    @State private var filter: Filter = .all

    enum Filter: String, CaseIterable {
        case all = "All", saved = "Saved", basket = "Basket", bought = "Bought"

        func matches(_ item: UnifiedItem) -> Bool {
            switch self {
            case .all: return true
            case .saved: return item.status == .shortlisted
            case .basket: return item.status == .inBasket
            case .bought: return item.status == .bought
            }
        }
    }

    init(viewModel: SessionViewModel, startThrifting: @escaping () -> Void) {
        self.itemStore = viewModel.unifiedStore
        self.tripStore = viewModel.tripStore
        self.startThrifting = startThrifting
    }

    private var shown: [UnifiedItem] {
        itemStore.finds.filter(filter.matches).sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    AccentTitle(before: "Your ", word: "finds")
                    if itemStore.finds.isEmpty {
                        empty
                    } else {
                        HStack(alignment: .top) {
                            StatTile(icon: "tag", value: "\(itemStore.finds.count)", label: "Finds")
                            StatTile(icon: "bookmark", value: "\(itemStore.shortlist.count)", label: "Saved")
                            StatTile(icon: "bag", value: "\(itemStore.bought.count)", label: "Bought")
                        }
                        filters
                        grid
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(alignment: .top) {
                HeroWash().frame(height: 300).ignoresSafeArea(edges: .top)
            }
            .background(Color.hudBackground.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink("Trips") { TripJournalView(tripStore: tripStore, itemStore: itemStore) }
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Nothing here yet")
                .font(.hudDisplay(20, weight: .semibold))
                .foregroundStyle(Color.hudInk)
            Text("Pieces Jarvis spots while you thrift land here with a photo and a rough price.")
                .font(.subheadline)
                .foregroundStyle(Color.hudMuted)
            PrimaryPill(title: "Start thrifting", action: startThrifting)
        }
        .card(padding: 20)
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Filter.allCases, id: \.self) { option in
                    ChipButton(title: option.rawValue, isSelected: option == filter) { filter = option }
                }
            }
            .padding(.horizontal, 20)
        }
        .padding(.horizontal, -20)
    }

    @ViewBuilder
    private var grid: some View {
        if shown.isEmpty {
            InfoBox(text: "Nothing under “\(filter.rawValue)”. Say “save it”, “add to basket” or “I bought it” while you look at a piece.")
        }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
            ForEach(shown) { item in
                NavigationLink {
                    UnifiedItemDetailView(item: item, itemStore: itemStore)
                } label: {
                    FindCard(item: item, itemStore: itemStore)
                }
                .buttonStyle(PressedStyle())
                .contextMenu {
                    Button("Save", systemImage: "bookmark") { itemStore.setStatus(id: item.id, status: .shortlisted) }
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        itemStore.delete(at: IndexSet(integer: 0), from: [item])
                    }
                }
            }
        }
    }
}

/// Picture card of one piece
struct FindCard: View {
    let item: UnifiedItem
    let itemStore: UnifiedItemStore

    private var photo: UIImage? {
        item.photoFiles.first.flatMap { itemStore.photoURL(file: $0) }.flatMap { UIImage(contentsOfFile: $0.path) }
    }

    private var price: String {
        if let evidence = item.priceEvidence, evidence.median > 0 { return evidence.displayRange }
        return item.resaleText
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            FindPhoto(image: photo).frame(height: 150)
            Text(item.title.capitalizedFirst)
                .font(.hudDisplay(16, weight: .semibold))
                .foregroundStyle(Color.hudInk)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if !price.isEmpty {
                Text(price).font(.footnote).foregroundStyle(Color.hudMuted).lineLimit(1)
            }
            TintTag(text: item.status == .shortlisted ? "Saved" : item.status.label)
        }
        .card(padding: 10)
        .accessibilityElement(children: .combine)
    }
}
