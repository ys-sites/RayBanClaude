import SwiftUI

/// Start page: one big button to start thrifting, what the glasses see while it runs, and what Jarvis has spotted
struct HomeView: View {
    @ObservedObject private var viewModel: SessionViewModel
    @ObservedObject private var scanner: ThriftScanner
    @ObservedObject private var tripStore: TripStore
    @ObservedObject private var itemStore: UnifiedItemStore
    private let openTab: (AppTab) -> Void
    private let openItem: (UnifiedItem) -> Void
    private let maxRecentFinds = 6

    init(viewModel: SessionViewModel, openTab: @escaping (AppTab) -> Void, openItem: @escaping (UnifiedItem) -> Void) {
        self.viewModel = viewModel
        self.scanner = viewModel.thriftScanner
        self.tripStore = viewModel.tripStore
        self.itemStore = viewModel.unifiedStore
        self.openTab = openTab
        self.openItem = openItem
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                HomeActions(viewModel: viewModel)
                StylistScanBar(viewModel: viewModel, scanner: viewModel.stylistScanner, modeManager: viewModel.modeManager,
                               store: viewModel.stylistStore, priceStore: viewModel.priceStore)
                    .padding(.horizontal, -16)
                if let trip = tripStore.activeTrip { TripCard(trip: trip, tripStore: tripStore, itemStore: itemStore) }
                finds
                quickQuestions
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(alignment: .top) {
            HeroWash().frame(height: 420).ignoresSafeArea(edges: .top)
        }
        .animation(.easeInOut(duration: 0.25), value: scanner.isScanning)
        .animation(.easeInOut(duration: 0.25), value: viewModel.spottedFinds)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(Self.greeting(hour: Calendar.current.component(.hour, from: Date())))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.hudInk)
                Spacer()
                POVRecordingBadge(recorder: viewModel.povRecorder)
                GlassesPill(glasses: viewModel.rayBanManager) { viewModel.showSetup = true }
            }
            if scanner.isScanning {
                AccentTitle(before: "I'm ", word: "looking", secondLine: "for good pieces")
            } else {
                AccentTitle(before: "Ready to ", word: "thrift", after: "?")
            }
        }
    }

    static func greeting(hour: Int) -> String {
        switch hour {
        case 5..<12: return "Good morning"
        case 12..<18: return "Good afternoon"
        default: return "Good evening"
        }
    }

    // MARK: Finds

    private var recentFinds: [UnifiedItem] {
        Array(itemStore.finds.sorted { $0.updatedAt > $1.updatedAt }.prefix(maxRecentFinds))
    }

    @ViewBuilder
    private var finds: some View {
        if !viewModel.spottedFinds.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("Just spotted")
                ForEach(viewModel.spottedFinds) { find in
                    Button {
                        if let item = itemStore.items.first(where: { $0.id == find.itemId }) { openItem(item) }
                    } label: {
                        SpottedRow(find: find)
                    }
                    .buttonStyle(PressedStyle())
                }
            }
        } else if !recentFinds.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    sectionTitle("Recent finds")
                    Spacer()
                    Button("See all") { openTab(.finds) }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.hudCyan)
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(recentFinds) { item in
                            Button { openItem(item) } label: { FindCard(item: item, itemStore: itemStore).frame(width: 160) }
                                .buttonStyle(PressedStyle())
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }
                .padding(.horizontal, -20)
                .padding(.bottom, -16)
            }
        } else if scanner.isScanning {
            InfoBox(text: "Pause on a piece for a second so Jarvis gets a sharp look. What he likes shows up here.", icon: "eye")
        }
    }

    private var quickQuestions: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Ask about what you see")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(["What is this worth?", "Does this suit me?", "Read the label", "What do you see?"], id: \.self) { question in
                        ChipButton(title: question) {
                            openTab(.chat)
                            Task { await viewModel.sendText(question) }
                        }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, -20)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.hudDisplay(20, weight: .semibold))
            .foregroundStyle(Color.hudInk)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Start button, live view, setup

/// Separate view: it observes the glasses, which publish on every video frame
private struct HomeActions: View {
    @ObservedObject private var viewModel: SessionViewModel
    @ObservedObject private var glasses: RayBanManager
    @ObservedObject private var scanner: ThriftScanner
    @AppStorage(GlassesSetupView.pictureSeenKey) private var pictureSeen = false

    init(viewModel: SessionViewModel) {
        self.viewModel = viewModel
        self.glasses = viewModel.rayBanManager
        self.scanner = viewModel.thriftScanner
    }

    private var usesPhone: Bool { viewModel.activeFrameSource == .iPhone }

    var body: some View {
        let setup = GlassesSetup(viewModel: viewModel, glasses: glasses, pictureSeen: pictureSeen)
        VStack(spacing: 14) {
            if scanner.isScanning {
                LiveScanCard(viewModel: viewModel, scanner: scanner)
            } else if setup.isReady || setup.isOnlyAsleep {
                startButton
                if setup.isOnlyAsleep {
                    InfoBox(text: "Your glasses aren't connected right now. Open the temples and put them on.", icon: "eyeglasses")
                }
            } else {
                setupCard(setup)
                if setup.hasClaudeKey, usesPhone {
                    LivePicture(viewModel: viewModel)
                        .frame(height: 220)
                        .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.cardRadius, style: .continuous))
                    SecondaryPill(title: "Try it with the iPhone camera", icon: "iphone", action: start)
                }
            }
        }
    }

    private var startButton: some View {
        VStack(spacing: 10) {
            PrimaryPill(title: viewModel.isStartingScan ? "Starting the camera" : "Start thrifting",
                        isBusy: viewModel.isStartingScan, action: start)
            Text("or say “Hey Jarvis, start thrifting”")
                .font(.footnote)
                .foregroundStyle(Color.hudMuted)
        }
    }

    private func setupCard(_ setup: GlassesSetup) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Get your glasses ready")
                .font(.hudDisplay(20, weight: .semibold))
                .foregroundStyle(Color.hudInk)
            ProgressView(value: Double(setup.doneCount), total: Double(GlassesSetup.Step.allCases.count))
                .tint(.hudCyan)
            Text("\(setup.doneCount) of \(GlassesSetup.Step.allCases.count) done. Next: \(setup.next?.title.lowercasedFirst ?? "")")
                .font(.subheadline)
                .foregroundStyle(Color.hudMuted)
            PrimaryPill(title: "Continue") { viewModel.showSetup = true }
        }
        .card(padding: 20)
    }

    private func start() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        viewModel.startThriftScan()
    }
}

extension String {
    /// "Link your glasses" → "link your glasses"
    var lowercasedFirst: String { self.prefix(1).lowercased() + self.dropFirst() }
    /// "beige trench coat" → "Beige trench coat"
    var capitalizedFirst: String { self.prefix(1).uppercased() + self.dropFirst() }
}

/// What the camera sees while Jarvis scans, with a stop button
private struct LiveScanCard: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var scanner: ThriftScanner

    var body: some View {
        VStack(spacing: 14) {
            LivePicture(viewModel: viewModel)
                .frame(height: 340)
                .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
                .overlay(alignment: .topLeading) { LiveBadge().padding(12) }
            HStack {
                Text(scanner.scanCount == 1 ? "1 look" : "\(scanner.scanCount) looks")
                Spacer()
                Text("about $\(String(format: "%.2f", scanner.costSoFar)) so far")
            }
            .font(.subheadline)
            .monospacedDigit()
            .foregroundStyle(Color.hudMuted)
            SecondaryPill(title: "Stop", icon: "stop.fill") {
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                viewModel.stopThriftScan()
            }
        }
        .card(padding: 12)
    }
}

/// Picture of the active camera (not drawn while the app is in the background)
struct LivePicture: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.scenePhase) private var scenePhase

    /// As an overlay, so that a wide picture never widens the page
    var body: some View {
        Color.hudViewfinder.overlay { picture }.clipped()
    }

    @ViewBuilder
    private var picture: some View {
        if DemoMode.isActive {
            DemoSceneView()
        } else if scenePhase == .active {
            if viewModel.activeFrameSource == .iPhone {
                CameraPreviewView(session: viewModel.cameraManager.captureSession)
            } else {
                GlassesPicture(glasses: viewModel.rayBanManager)
            }
        }
    }
}

private struct GlassesPicture: View {
    @ObservedObject var glasses: RayBanManager

    var body: some View {
        Color.hudViewfinder.overlay {
            if let image = glasses.latestImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                VStack(spacing: 10) {
                    ProgressView().tint(.hudCyan)
                    Text("Waiting for the glasses").font(.footnote).foregroundStyle(Color.hudMuted)
                }
            }
        }
        .clipped()
        .accessibilityLabel("Live picture from the glasses")
    }
}

struct LiveBadge: View {
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(Color.white).frame(width: 7, height: 7)
            Text("Live").font(.caption.weight(.bold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.hudBad, in: Capsule())
        .accessibilityLabel("Live scan running")
    }
}

/// Shown on the other tabs while a scan runs
struct LiveStrip: View {
    @ObservedObject var viewModel: SessionViewModel
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    LiveBadge()
                    Text("Thrift mode is on").font(.subheadline.weight(.medium)).foregroundStyle(Color.hudInk)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressedStyle())
            Button("Stop") { viewModel.stopThriftScan() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.hudCyan)
                .frame(minWidth: 44, minHeight: 44)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .hudPanel()
    }
}

/// Connection and battery of the glasses, top right; opens the glasses page
private struct GlassesPill: View {
    @ObservedObject var glasses: RayBanManager
    let action: () -> Void

    private var text: String {
        guard glasses.hasActiveDevice else { return "Not connected" }
        return glasses.batteryLevel.map { "\($0) %" } ?? "Connected"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Circle().fill(glasses.hasActiveDevice ? Color.hudOK : Color.hudWarn).frame(width: 7, height: 7)
                Image(systemName: "eyeglasses").font(.system(size: 14))
                Text(text).font(.footnote.weight(.semibold))
            }
            .foregroundStyle(Color.hudInk)
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .background(Color.hudSurface.opacity(0.85), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
            .frame(minHeight: 44)
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel("Glasses: \(text)")
    }
}

// MARK: - Rows

private struct SpottedRow: View {
    let find: SpottedFind

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            FindPhoto(image: find.image).frame(width: 84, height: 100)
            VStack(alignment: .leading, spacing: 6) {
                Text(find.title).font(.hudDisplay(17, weight: .semibold)).foregroundStyle(Color.hudInk)
                Text(find.line).font(.subheadline).foregroundStyle(Color.hudMuted)
                TintTag(text: find.price.isEmpty ? "Great look" : find.price)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .card(padding: 12)
    }
}

/// Active shop visit: basket and what is left of the budget
private struct TripCard: View {
    let trip: TripRecord
    @ObservedObject var tripStore: TripStore
    @ObservedObject var itemStore: UnifiedItemStore
    @State private var showJournal = false

    var body: some View {
        let basket = itemStore.basket(inTrip: trip.id)
        let spent = basket.compactMap(\.tagPrice).reduce(0, +)
        Button { showJournal = true } label: {
            HStack(spacing: 12) {
                Image(systemName: "bag").font(.system(size: 18)).foregroundStyle(Color.hudCyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(trip.storeName).font(.hudDisplay(17, weight: .semibold)).foregroundStyle(Color.hudInk)
                    Text("\(basket.count) in the basket, CA$\(Int(spent.rounded()))")
                        .font(.subheadline).foregroundStyle(Color.hudMuted)
                }
                Spacer()
                if trip.budget > 0 {
                    Text("CA$\(Int(max(0, trip.budget - spent).rounded())) left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(spent > trip.budget ? Color.hudBad : Color.hudInk)
                }
            }
            .card()
        }
        .buttonStyle(PressedStyle())
        .sheet(isPresented: $showJournal) {
            NavigationStack {
                TripJournalView(tripStore: tripStore, itemStore: itemStore)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { showJournal = false } } }
            }
        }
    }
}
