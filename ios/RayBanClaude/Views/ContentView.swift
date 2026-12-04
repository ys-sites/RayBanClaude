import SwiftUI
import AVFoundation

struct ContentView: View {
    @ObservedObject var viewModel: SessionViewModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var showTripJournal = false
    @State private var selectedFindItem: UnifiedItem?
    @State private var textInput = ""
    @FocusState private var inputFocused: Bool
    @State private var hasRequestedPermissions = false
    @State private var showQuickActions = false

    var body: some View {
        layeredContent
            .sheet(item: messageDraftBinding) { draft in
                MessageComposeView(draft: draft) { viewModel.phoneActions.messageDraft = nil }
                    .ignoresSafeArea()
            }
            .sheet(isPresented: $showSettings) {
                SettingsView(viewModel: viewModel, rayBanManager: viewModel.rayBanManager, modeManager: viewModel.modeManager)
            }
            .sheet(isPresented: $showTripJournal) {
                NavigationStack {
                    TripJournalView(tripStore: viewModel.tripStore, itemStore: viewModel.unifiedStore)
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { showTripJournal = false } } }
                }
            }
            .sheet(item: $selectedFindItem) { item in
                NavigationStack {
                    UnifiedItemDetailView(item: item, itemStore: viewModel.unifiedStore)
                        .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { selectedFindItem = nil } } }
                }
            }
            .fullScreenCover(isPresented: $viewModel.showCalibrationSheet) {
                CameraCalibrationFlowView(viewModel: viewModel)
            }
            .alert("Pair with PC?", isPresented: pairingBinding) {
                Button("Pair") { viewModel.confirmPairing() }
                Button("Cancel", role: .cancel) { viewModel.pendingPairing = nil }
            } message: {
                Text(pairingMessage)
            }
            .onChange(of: viewModel.modeManager.activeMode.id) { _, _ in showQuickActionsTemporarily() }
            .onChange(of: viewModel.notice) { _, notice in hideNoticeLater(notice) }
            .onAppear {
                // Default: the iPhone may lock – the app keeps listening through the glasses (pocket mode)
                UIApplication.shared.isIdleTimerDisabled = viewModel.config.keepScreenOn
                if DemoMode.showSettings { showSettings = true }
            }
            .onChange(of: viewModel.config.keepScreenOn) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
            .onChange(of: scenePhase) { _, phase in viewModel.scenePhaseChanged(phase) }
            .onChange(of: viewModel.state) { _, newState in
                if newState == .listening { inputFocused = false }
            }
            .onChange(of: viewModel.stylistScanner.isScanning) { _, scanning in
                if scanning { inputFocused = false }
            }
            .onChange(of: viewModel.thriftScanner.isScanning) { _, scanning in
                if scanning { inputFocused = false }
            }
            .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
            .task { await requestPermissionsAndConnect() }
    }

    // MARK: - Layout

    private var layeredContent: some View {
        ZStack {
            cameraLayer
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { inputFocused = false }
            gradients
            mainColumn
        }
        .animation(.easeInOut(duration: 0.25), value: viewModel.transcript.count)
        .animation(.easeInOut(duration: 0.2), value: viewModel.state)
        .animation(.easeInOut(duration: 0.2), value: inputFocused)
        .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage)
        .animation(.easeInOut(duration: 0.2), value: viewModel.pendingPermission)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button {
                    inputFocused = false
                } label: {
                    HStack(spacing: 4) {
                        Text("Done")
                            .font(.hudMono(12, weight: .semibold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Color.hudGold)
                }
            }
        }
    }

    private var gradients: some View {
        // Solid backdrop when typing so nothing bleeds through behind chat/controls
        Color.hudBackground.opacity(inputFocused ? 0.94 : 0.42)
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }

    private var mainColumn: some View {
        VStack(spacing: 0) {
            headerSection
            Spacer(minLength: 6)
                .contentShape(Rectangle())
                .onTapGesture { inputFocused = false }
            cardsSection
            textInputBar
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, inputFocused ? 8 : 0)
            if !inputFocused {
                bottomControls.padding(.vertical, 10)
            }
        }
    }

    private var headerSection: some View {
        VStack(spacing: 8) {
            topBar.padding(.horizontal, 16).padding(.top, 6)
            if !viewModel.offlineQueue.isOnline {
                offlineStrip.padding(.horizontal, 16)
            }
            if let trip = viewModel.tripStore.activeTrip {
                tripStrip(trip).padding(.horizontal, 16)
            }
            if let focus = currentFindItem {
                currentFindCard(focus).padding(.horizontal, 16)
            }
            ThriftScanBar(viewModel: viewModel, scanner: viewModel.thriftScanner,
                          modeManager: viewModel.modeManager, priceStore: viewModel.priceStore)
            StylistScanBar(viewModel: viewModel, scanner: viewModel.stylistScanner, modeManager: viewModel.modeManager,
                           store: viewModel.stylistStore, priceStore: viewModel.priceStore)
            if !viewModel.phoneActions.timers.isEmpty {
                TimersBar(timers: viewModel.phoneActions.timers) { viewModel.phoneActions.cancel($0) }
            }
            if !viewModel.canTalk && !viewModel.config.isConfigured && !viewModel.config.hasDirectKey {
                pairingHint.padding(.horizontal, 16)
            }
        }
    }

    private var currentFindItem: UnifiedItem? {
        guard let id = viewModel.currentFocusItemId else { return nil }
        return viewModel.unifiedStore.items.first { $0.id == id }
    }

    private var offlineStrip: some View {
        HStack(spacing: 8) {
            Image(systemName: "wifi.slash")
                .font(.subheadline)
                .foregroundStyle(Color.hudWarn)
            Text("Signal is weak, sir. Scanning on-device (\(viewModel.offlineQueue.pendingCount) queued).")
                .font(.caption)
                .foregroundStyle(Color.hudInk)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .hudPanel(border: Color.hudWarn.opacity(0.6))
    }

    private func tripStrip(_ trip: TripRecord) -> some View {
        let basket = viewModel.unifiedStore.basket(inTrip: trip.id)
        let tagSum = basket.compactMap(\.tagPrice).reduce(0, +)
        let valSum = basket.map(\.estimatedValue).reduce(0, +)
        return Button { showTripJournal = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "bag")
                    .font(.subheadline)
                    .foregroundStyle(Color.hudCyan)
                VStack(alignment: .leading, spacing: 2) {
                    Text(trip.storeName)
                        .font(.hudDisplay(15, weight: .medium))
                        .foregroundStyle(Color.hudInk)
                    Text("\(basket.count) in basket · Tag CA$\(Int(tagSum.rounded())) · Est. CA$\(Int(valSum.rounded()))")
                        .font(.tailoredNumber(12, weight: .regular))
                        .foregroundStyle(Color.hudMuted)
                }
                Spacer()
                if trip.budget > 0 {
                    let left = max(0, trip.budget - tagSum)
                    Text("CA$\(Int(left.rounded())) left")
                        .font(.tailoredNumber(12, weight: .medium))
                        .foregroundStyle(tagSum > trip.budget ? Color.hudBad : Color.hudMuted)
                }
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(Color.hudMuted)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .hudPanel()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Active trip at \(trip.storeName), \(basket.count) items in basket")
    }

    private func currentFindCard(_ item: UnifiedItem) -> some View {
        Button { selectedFindItem = item } label: {
            HStack(spacing: 12) {
                if let file = item.photoFiles.first, let url = viewModel.unifiedStore.photoURL(file: file),
                   let ui = UIImage(contentsOfFile: url.path) {
                    Image(uiImage: ui)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.hudBackground)
                        .frame(width: 54, height: 54)
                        .overlay(Image(systemName: "tshirt").foregroundStyle(Color.hudMuted))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.hudDisplay(16, weight: .medium))
                        .foregroundStyle(Color.hudInk)
                        .lineLimit(1)
                    HStack(spacing: 8) {
                        if let ev = item.priceEvidence, ev.median > 0 {
                            Text(ev.displayRange).font(.tailoredNumber(12, weight: .medium)).foregroundStyle(Color.hudInk)
                        } else if !item.resaleText.isEmpty {
                            Text(item.resaleText).font(.caption).foregroundStyle(Color.hudInk)
                        }
                        if !item.conditionGrade.isEmpty {
                            Text("Grade \(item.conditionGrade)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(item.conditionGrade == "A" || item.conditionGrade == "B" ? Color.hudOK : Color.hudWarn)
                        }
                        if !item.size.isEmpty {
                            Text(item.size).font(.caption).foregroundStyle(Color.hudMuted)
                        }
                    }
                    if !item.verdict.isEmpty {
                        Text(item.verdict.capitalized)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(item.verdict.lowercased().contains("grab") ? Color.hudOK : Color.hudMuted)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Color.hudMuted)
            }
            .padding(12)
            .hudPanel()
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Current find: \(item.title)")
    }

    private var cardsSection: some View {
        VStack(spacing: 8) {
            if !viewModel.lastSpokenText.isEmpty || viewModel.transcript.contains(where: { $0.role == .user }) {
                jarvisLastLineCard.padding(.horizontal, 16)
            }
            if !viewModel.transcript.isEmpty || !viewModel.chatCaptureStore.recentScans.isEmpty {
                TranscriptView(
                    messages: viewModel.transcript,
                    fileRequest: viewModel.bridge.fileRequest,
                    captureStore: viewModel.chatCaptureStore,
                    onRecalibrate: {
                        inputFocused = false
                        viewModel.showCalibrationSheet = true
                    },
                    onTapOutside: { inputFocused = false }
                )
                .frame(maxHeight: inputFocused ? 340 : 230)
                .padding(.horizontal, 12)
            }
            if !viewModel.currentTranscription.isEmpty {
                liveTranscriptionBanner.padding(.horizontal, 16)
            }
            promptCards
            bannerStack
        }
    }

    /// Jarvis's last spoken line in Apple New York serif, with user's last request quietly underneath
    private var jarvisLastLineCard: some View {
        let lastUser = viewModel.transcript.last(where: { $0.role == .user })?.text
        let jarvisLine = viewModel.lastSpokenText.isEmpty
            ? (viewModel.transcript.last(where: { $0.role == .assistant })?.text ?? "")
            : viewModel.lastSpokenText
        return VStack(alignment: .leading, spacing: 6) {
            if !jarvisLine.isEmpty {
                Text(jarvisLine)
                    .font(.hudDisplay(19, weight: .regular))
                    .foregroundStyle(Color.hudInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let lastUser, !lastUser.isEmpty {
                Text("You: \(lastUser)")
                    .font(.footnote)
                    .foregroundStyle(Color.hudMuted)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .hudPanel()
    }

    /// Follow-up questions: call/message/navigation and tool approvals
    private var promptCards: some View {
        VStack(spacing: 0) {
            if let confirmation = viewModel.phoneActions.confirmation {
                ActionConfirmationCard(confirmation: confirmation,
                                       onSelect: { viewModel.confirmAction($0) },
                                       onCancel: { viewModel.dismissAction() })
                    .padding(.horizontal, 16).padding(.top, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let request = viewModel.pendingPermission {
                PermissionCard(request: request) { allow in
                    Task { await viewModel.answerPermission(request, allow: allow) }
                }
                .padding(.horizontal, 16).padding(.top, 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var bannerStack: some View {
        VStack(spacing: 0) {
            if let code = viewModel.codeToast {
                codeToastBanner(code).padding(.horizontal, 16).padding(.top, 6)
            }
            if let notice = viewModel.notice {
                noticeBanner(notice).padding(.horizontal, 16).padding(.top, 6)
            }
            if let error = viewModel.errorMessage {
                errorBanner(error).padding(.horizontal, 16).padding(.top, 6)
            }
        }
    }

    // MARK: - Bindings and flows

    private var messageDraftBinding: Binding<MessageDraft?> {
        Binding(get: { viewModel.phoneActions.messageDraft }, set: { viewModel.phoneActions.messageDraft = $0 })
    }

    private var pairingBinding: Binding<Bool> {
        Binding(get: { viewModel.pendingPairing != nil }, set: { if !$0 { viewModel.pendingPairing = nil } })
    }

    private var pairingMessage: String {
        let host = viewModel.pendingPairing?.host ?? ""
        let port = viewModel.pendingPairing.map { String($0.port) } ?? ""
        return "RayBan Claude will connect to \(host):\(port). Only confirm if you just scanned the QR code in your own dashboard."
    }

    private func hideNoticeLater(_ notice: String?) {
        guard notice != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if viewModel.notice == notice { viewModel.notice = nil }
        }
    }

    private func requestPermissionsAndConnect() async {
        guard !hasRequestedPermissions, !DemoMode.isActive else { return }
        hasRequestedPermissions = true
        if await viewModel.speechManager.requestAuthorization() {
            await viewModel.connect()
        } else {
            viewModel.errorMessage = "Microphone/speech recognition not allowed – enable it in iOS Settings"
        }
    }

    // MARK: - Camera

    @ViewBuilder
    private var cameraLayer: some View {
        if DemoMode.isActive {
            DemoSceneView()
        } else if scenePhase != .active {
            // Lower screen work when backgrounded or locked: skip live preview rendering
            Color.hudBackground
        } else if viewModel.activeFrameSource == .iPhone {
            CameraPreviewView(session: viewModel.cameraManager.captureSession)
        } else {
            RayBanLayer(
                rayBanManager: viewModel.rayBanManager,
                status: viewModel.frameSourceStatus,
                isConnected: viewModel.canTalk,
                hideOrbAndHint: inputFocused
            )
        }
    }

    // MARK: - Modes

    private var modeSelector: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(viewModel.modeManager.visibleModes) { mode in
                        modePill(mode).id(mode.id)
                    }
                }
                .padding(.horizontal, 16)
            }
            .onChange(of: viewModel.modeManager.activeMode.id) { _, newId in
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(newId, anchor: .center) }
            }
            .onAppear { proxy.scrollTo(viewModel.modeManager.activeMode.id, anchor: .center) }
        }
    }

    private func modePill(_ mode: VisionMode) -> some View {
        let isActive = viewModel.modeManager.activeMode.id == mode.id
        return Button {
            haptic(.light)
            viewModel.modeManager.setActiveMode(mode)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: mode.icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isActive ? Color.hudInk : mode.swiftColor)
                Text(mode.name)
                    .font(.hudMono(11, weight: .semibold))
                    .textCase(.uppercase)
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(isActive ? Color.hudInk : Color.hudMuted)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(isActive ? mode.swiftColor.opacity(0.3) : Color.hudPanel,
                        in: RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
                .strokeBorder(isActive ? mode.swiftColor : Color.hudLine, lineWidth: HUDMetrics.hairline))
            .shadow(color: isActive ? mode.swiftColor.opacity(0.6) : .clear, radius: 8)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mode \(mode.name)\(isActive ? ", active" : "")")
    }

    private var quickActionBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(viewModel.modeManager.activeMode.quickActions, id: \.self) { action in
                    Button {
                        haptic(.light)
                        Task { await viewModel.sendText(action) }
                    } label: {
                        let color = viewModel.modeManager.activeMode.swiftColor
                        Text(action)
                            .font(.hudMono(11, weight: .medium))
                            .foregroundStyle(Color.hudInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .hudPanel(border: color.opacity(0.6), tint: color)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func showQuickActionsTemporarily() {
        withAnimation { showQuickActions = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
            withAnimation(.easeOut(duration: 0.5)) { showQuickActions = false }
        }
    }

    // MARK: - Quiet Status Line + Compact Mode Menu (no neon chips)

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Circle()
                    .fill(routeColor)
                    .frame(width: 7, height: 7)
                Text(routeLabel)
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(Color.hudInk)
                Text("·").foregroundStyle(Color.hudMuted)
                Image(systemName: viewModel.activeFrameSource.icon)
                    .font(.footnote)
                    .foregroundStyle(Color.hudMuted)
                if viewModel.isPhoneOnly {
                    Text("Phone only")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Color.hudGold)
                    Text("·").foregroundStyle(Color.hudMuted)
                }
                POVRecordingBadge(recorder: viewModel.povRecorder)
                if viewModel.activeFrameSource == .rayBan {
                    BatteryBadge(rayBanManager: viewModel.rayBanManager)
                }
                Text("·").foregroundStyle(Color.hudMuted)
                Text(viewModel.state.rawValue)
                    .font(.footnote)
                    .foregroundStyle(stateColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .hudPanel()
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(routeAccessibility), \(viewModel.state.rawValue)\(viewModel.isPhoneOnly ? ", phone only" : "")")

            Spacer(minLength: 4)

            Menu {
                ForEach(viewModel.modeManager.visibleModes) { mode in
                    Button {
                        haptic(.light)
                        viewModel.modeManager.setActiveMode(mode)
                    } label: {
                        Label(mode.name, systemImage: mode.icon)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(viewModel.modeManager.activeMode.name)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.hudInk)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2)
                        .foregroundStyle(Color.hudMuted)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .hudPanel()
            }
            .accessibilityLabel("Mode: \(viewModel.modeManager.activeMode.name)")

            Button {
                haptic(.light)
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color.hudInk)
                    .frame(width: 36, height: 36)
                    .hudPanel()
            }
            .accessibilityLabel("Settings")
        }
    }

    private var pairingHint: some View {
        HStack(spacing: 12) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 26))
                .foregroundStyle(Color.hudCyan)
                .hudGlow()
            VStack(alignment: .leading, spacing: 4) {
                Text("Pair with your PC")
                    .font(.hudDisplay(14))
                    .textCase(.uppercase)
                    .foregroundStyle(Color.hudInk)
                Text("Start Claude on the PC, open the dashboard (localhost:18790) and scan the QR code with the iPhone camera.")
                    .font(.caption)
                    .foregroundStyle(Color.hudMuted)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hudPanel(border: .hudLineStrong, glow: .hudGlow, accent: .hudCyan)
    }

    // MARK: - Banner

    private var liveTranscriptionBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform")
                .foregroundStyle(Color.hudCyan)
                .hudGlow(radius: 4)
                .symbolEffect(.variableColor.iterative, isActive: true)
            Text(viewModel.currentTranscription)
                .font(.subheadline)
                .foregroundStyle(Color.hudInk)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .hudPanel(border: .hudLineStrong, accent: .hudCyan)
    }

    private func codeToastBanner(_ code: DetectedCode) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "qrcode").foregroundStyle(Color.hudOK).hudGlow(.hudOK, radius: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(code.typeLabel)
                    .font(.hudMono(10, weight: .bold))
                    .tracking(1)
                    .foregroundStyle(Color.hudOK.opacity(0.85))
                Text(code.value).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hudInk).lineLimit(2)
            }
            Spacer()
            Button { viewModel.copyCodeToClipboard(code) } label: {
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(Color.hudOK)
                    .frame(width: 30, height: 30)
                    .hudPanel(border: Color.hudOK.opacity(0.5))
            }
            .accessibilityLabel("Copy code")
            Button { viewModel.sendCodeToChat(code) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(Color.hudBackground)
                    .frame(width: 30, height: 30)
                    .background(Color.hudOK, in: RoundedRectangle(cornerRadius: HUDMetrics.radius))
                    .hudGlow(.hudOK)
            }
            .accessibilityLabel("Send code to Claude")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .hudPanel(border: Color.hudOK.opacity(0.5), accent: .hudOK)
    }

    private func noticeBanner(_ text: String) -> some View {
        Text(text)
            .font(.hudMono(11, weight: .medium))
            .foregroundStyle(Color.hudInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .hudPanel(border: .hudLineStrong)
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.hudBad)
                .hudGlow(.hudBad, radius: 4)
            Text(error).font(.caption).foregroundStyle(Color.hudInk).lineLimit(3)
            Spacer()
            Button { viewModel.errorMessage = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.hudBad)
                    .frame(width: 22, height: 22)
                    .hudPanel(border: Color.hudBad.opacity(0.6))
            }
            .accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .hudPanel(border: .hudBad, glow: Color.hudBad.opacity(0.35), accent: .hudBad, tint: .hudBad)
    }

    // MARK: - Input

    private var textInputBar: some View {
        HStack(spacing: 8) {
            Text("›")
                .font(.hudMono(17, weight: .bold))
                .foregroundStyle(Color.hudCyan)
                .accessibilityHidden(true)
            TextField("Message", text: $textInput,
                      prompt: Text("Message …").foregroundStyle(Color.hudMuted))
                .focused($inputFocused)
                .submitLabel(.send)
                .textFieldStyle(.plain)
                .foregroundStyle(Color.hudInk)
                .tint(.hudCyan)
                .onSubmit {
                    sendTextInput()
                }
                .onChange(of: textInput) { _, value in
                    if value.hasSuffix("\n") {
                        textInput = value.trimmingCharacters(in: .newlines)
                        sendTextInput()
                    }
                }
            if !textInput.isEmpty {
                Button(action: sendTextInput) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color.hudBackground)
                        .frame(width: 30, height: 30)
                        .background(Color.hudCyan, in: RoundedRectangle(cornerRadius: HUDMetrics.radius))
                }
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Color.hudSurface, in: RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
            .strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
    }

    private func sendTextInput() {
        let text = textInput.trimmingCharacters(in: .whitespacesAndNewlines)
        textInput = ""
        inputFocused = false
        guard !text.isEmpty else { return }
        haptic(.light)
        Task { await viewModel.sendText(text, typed: true) }
    }

    private var bottomControls: some View {
        HStack(spacing: 0) {
            Button {
                haptic(.medium)
                viewModel.resetConversation()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 18, weight: .regular))
                    Text("New").font(.caption)
                }
                .foregroundStyle(Color.hudMuted)
                .frame(maxWidth: .infinity)
            }
            .accessibilityLabel("New conversation")

            micButton

            Button {
                haptic(.light)
                viewModel.refreshCameraSource()
            } label: {
                VStack(spacing: 4) {
                    Image(systemName: viewModel.activeFrameSource.icon)
                        .font(.system(size: 18, weight: .regular))
                        .foregroundStyle(Color.hudInk)
                    Text(viewModel.activeFrameSource.shortLabel)
                        .font(.caption)
                        .foregroundStyle(Color.hudMuted)
                }
                .frame(maxWidth: .infinity)
            }
            .accessibilityLabel("Switch camera, currently \(viewModel.activeFrameSource.rawValue)")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color.hudSurface, in: RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
            .strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
        .padding(.horizontal, 16)
    }

    /// Clean circular mic button (flat surface, antique brass primary accent, pulse ONLY while listening)
    private var micButton: some View {
        Button {
            inputFocused = false
            haptic(viewModel.state == .speaking ? .rigid : .medium)
            if viewModel.state == .speaking {
                viewModel.interruptSpeaking()
            } else if viewModel.canTalk {
                viewModel.toggleListening()
            } else {
                Task { await viewModel.connect() }
            }
        } label: {
            ZStack {
                Circle()
                    .fill(micButtonColor)
                if viewModel.isProcessing && viewModel.state == .thinking {
                    ProgressView().tint(micIconColor)
                } else {
                    Image(systemName: micButtonIcon)
                        .font(.system(size: 24, weight: .regular))
                        .foregroundStyle(micIconColor)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 68, height: 68)
            .background { micHalo }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(micAccessibilityLabel)
    }

    @ViewBuilder
    private var micHalo: some View {
        if viewModel.state == .listening {
            ListeningPulse(color: .hudBad)
        } else {
            EmptyView()
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private var stateIcon: some View {
        switch viewModel.state {
        case .disconnected: Image(systemName: "wifi.slash")
        case .idle: Image(systemName: "checkmark")
        case .standby: Image(systemName: "ear")
        case .listening: Image(systemName: "waveform")
        case .thinking: Image(systemName: "brain")
        case .speaking: Image(systemName: "speaker.wave.2.fill")
        }
    }

    private var stateColor: Color {
        switch viewModel.state {
        case .disconnected: return .hudBad
        case .idle: return .hudOK
        case .standby: return .hudCyan
        case .listening: return .hudBad
        case .thinking: return .hudWarn
        case .speaking: return .hudCyan
        }
    }

    /// Without a connection the button is dimmed (tapping reconnects)
    private var micIsDimmed: Bool {
        switch viewModel.state {
        case .listening, .thinking, .speaking: return false
        default: return !viewModel.canTalk
        }
    }

    private var micButtonColor: Color {
        switch viewModel.state {
        case .listening: return .hudBad
        case .thinking: return .hudGold
        case .speaking: return .hudCyan
        default: return micIsDimmed ? .hudLineStrong : .hudCyan
        }
    }

    /// Night-blue icon on a glowing button, light one on a dimmed button
    private var micIconColor: Color {
        micIsDimmed ? .hudInk : .hudBackground
    }

    private var micButtonIcon: String {
        switch viewModel.state {
        case .listening: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "stop.fill"
        case .disconnected: return "wifi.slash"
        case .idle, .standby: return "mic"
        }
    }

    private var micAccessibilityLabel: String {
        switch viewModel.state {
        case .listening: return "Stop listening"
        case .speaking: return "Interrupt speech"
        case .disconnected: return "Connect"
        case .standby: return "Speak – or just say \"Hey Jarvis\""
        default: return "Speak"
        }
    }

    private var routeColor: Color {
        switch viewModel.route {
        case .pc: return .hudOK
        case .direct: return .hudWarn
        case .none: return .hudBad
        }
    }

    private var routeIcon: String {
        switch viewModel.route {
        case .pc: return "desktopcomputer"
        case .direct: return "antenna.radiowaves.left.and.right"
        case .none: return "wifi.slash"
        }
    }

    private var routeLabel: String {
        switch viewModel.route {
        case .pc: return viewModel.viaTailscale ? "PC · away" : "PC"
        case .direct: return "Direct"
        case .none: return "Offline"
        }
    }

    private var routeAccessibility: String {
        switch viewModel.route {
        case .pc: return viewModel.viaTailscale ? "Connected to the PC via Tailscale while away" : "Connected to the PC"
        case .direct: return "No PC, connected directly to Claude"
        case .none: return "Not connected"
        }
    }

    private var frameSourceColor: Color {
        switch viewModel.frameSourceStatus {
        case .connected: return .hudOK
        case .standby: return .hudOK.opacity(0.7)
        case .connecting: return .hudWarn
        case .error: return .hudBad
        case .disconnected: return .hudMuted
        }
    }

    private func haptic(_ style: UIImpactFeedbackGenerator.FeedbackStyle) {
        UIImpactFeedbackGenerator(style: style).impactOccurred()
    }
}

// MARK: - Approval card (permission relay)

struct PermissionCard: View {
    let request: PermissionRequest
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Claude wants to run \(request.toolName)", systemImage: "lock.shield.fill")
                .font(.hudDisplay(13))
                .textCase(.uppercase)
                .foregroundStyle(Color.hudGold)
                .hudGlow(.hudGold, radius: 4)
            if !request.description.isEmpty {
                Text(request.description).font(.caption).foregroundStyle(Color.hudInk)
            }
            if !request.inputPreview.isEmpty {
                Text(request.inputPreview)
                    .font(.hudMono(11, weight: .regular))
                    .foregroundStyle(Color.hudInk)
                    .lineLimit(4)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.hudBackground.opacity(0.7), in: RoundedRectangle(cornerRadius: HUDMetrics.radius))
                    .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius).strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
            }
            HStack {
                Button(role: .destructive) { answer(false) } label: {
                    Label("Deny", systemImage: "xmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(color: .hudBad))
                Button { answer(true) } label: {
                    Label("Allow", systemImage: "checkmark").frame(maxWidth: .infinity)
                }
                .buttonStyle(HUDButtonStyle(color: .hudOK, filled: true))
            }
            Text("Or just say \"Yes\" or \"No\".").font(.hudMono(10)).foregroundStyle(Color.hudMuted)
        }
        .padding(14)
        .hudPanel(border: Color.hudGold.opacity(0.7), glow: Color.hudGold.opacity(0.3), accent: .hudGold, tint: .hudGold)
    }
}

// MARK: - Microphone is listening

/// Pulsing ring while the microphone is open (stands still with "Reduce Motion")
struct ListeningPulse: View {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        Circle()
            .stroke(color.opacity(0.5), lineWidth: 3)
            .frame(width: 84, height: 84)
            .scaleEffect(pulse ? 1.25 : 1.0)
            .opacity(pulse ? 0 : 1)
            .shadow(color: color, radius: 6)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                guard !reduceMotion else { return }
                pulse = false
                withAnimation(.easeOut(duration: 1.2).repeatForever(autoreverses: false)) { pulse = true }
            }
    }
}

// MARK: - iPhone camera preview

struct CameraPreviewView: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> PreviewContainerView {
        let view = PreviewContainerView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewContainerView, context: Context) {}

    final class PreviewContainerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer {
            // layerClass is set to AVCaptureVideoPreviewLayer above
            layer as! AVCaptureVideoPreviewLayer // swiftlint:disable:this force_cast
        }
    }
}

// MARK: - Glasses preview

/// Separate subview so that only it is redrawn on every video frame.
struct RayBanLayer: View {
    @ObservedObject var rayBanManager: RayBanManager
    let status: FrameSourceStatus
    let isConnected: Bool
    var hideOrbAndHint: Bool = false

    var body: some View {
        ZStack {
            RayBanVideoView(rayBanManager: rayBanManager)
            if rayBanManager.latestImage == nil {
                HUDBackdrop()
                if !hideOrbAndHint {
                    VStack(spacing: 18) {
                        lens
                        if status == .standby && isConnected {
                            HUDLabel("Camera off")
                            Text("The glasses only take a photo on demand – when you show or ask something (\"What is that?\").")
                                .font(.subheadline)
                                .foregroundStyle(Color.hudMuted)
                                .multilineTextAlignment(.center)
                        } else if status.isConnected {
                            ProgressView().tint(.hudCyan)
                            HUDLabel("Receiving image from the glasses …")
                        } else {
                            Text(isConnected ? status.label : "Connect to the PC first")
                            .font(.hudMono(13))
                            .foregroundStyle(Color.hudMuted)
                            .multilineTextAlignment(.center)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.vertical, 32)
                .overlay(HUDCorners(length: 18).stroke(Color.hudCyan.opacity(0.7), lineWidth: 2))
                .padding(.horizontal, 32)
                .accessibilityElement(children: .combine)
            }
        }
    }
    }

    /// Glasses icon inside a stationary lens made of hairlines
    private var lens: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color.hudGlow, .clear], center: .center, startRadius: 0, endRadius: 64))
            Circle()
                .strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline)
            Circle()
                .stroke(Color.hudRing, style: StrokeStyle(lineWidth: HUDMetrics.hairline, dash: [3, 4]))
                .padding(10)
            Image(systemName: "eyeglasses")
                .font(.system(size: 46, weight: .thin))
                .foregroundStyle(Color.hudCyan)
                .hudGlow(radius: 10)
        }
        .frame(width: 128, height: 128)
        .accessibilityHidden(true)
    }
}

struct BatteryBadge: View {
    @ObservedObject var rayBanManager: RayBanManager

    var body: some View {
        if let battery = rayBanManager.batteryLevel {
            Text("\(battery) %")
                .font(.hudMono(11, weight: .medium))
                .foregroundStyle(battery < 15 ? Color.hudBad : Color.hudInk)
                .accessibilityLabel("Glasses battery \(battery) percent")
        }
    }
}

struct RayBanVideoView: UIViewRepresentable {
    @ObservedObject var rayBanManager: RayBanManager

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.backgroundColor = UIColor(Color.hudBackground)
        view.contentMode = .scaleAspectFill
        view.clipsToBounds = true
        return view
    }

    /// Called on every new frame (this used to run on a display link,
    /// which created a task per screen frame).
    func updateUIView(_ uiView: UIImageView, context: Context) {
        uiView.image = rayBanManager.latestImage
    }
}


// MARK: - Running timers

struct TimersBar: View {
    let timers: [RunningTimer]
    let onCancel: (RunningTimer) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(timers) { timer in
                    Button { onCancel(timer) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: timer.isAlarm ? "alarm.fill" : "timer")
                            Text(timer.label).lineLimit(1)
                            TimelineView(.periodic(from: .now, by: 1)) { context in
                                Text(Self.remaining(until: timer.fireDate, now: context.date, isAlarm: timer.isAlarm))
                                    .monospacedDigit()
                            }
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).opacity(0.6)
                        }
                        .font(.hudMono(12, weight: .semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(Color.hudGold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .hudPanel(border: Color.hudGold.opacity(0.7), glow: Color.hudGold.opacity(0.25), tint: .hudGold)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(timer.isAlarm ? "Alarm" : "Timer") \(timer.label), tap to delete")
                }
            }
            .padding(.horizontal, 16)
        }
    }

    static func remaining(until date: Date, now: Date, isAlarm: Bool) -> String {
        if isAlarm {
            return date.formatted(date: .omitted, time: .shortened)
        }
        let seconds = max(0, Int(date.timeIntervalSince(now)))
        return seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

// MARK: - Confirmation before call, message, navigation

struct ActionConfirmationCard: View {
    let confirmation: ActionConfirmation
    let onSelect: (ActionConfirmation.Option) -> Void
    let onCancel: () -> Void

    private var icon: String {
        switch confirmation.kind {
        case .call: return "phone.fill"
        case .message: return "message.fill"
        case .navigate: return "map.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(confirmation.title, systemImage: icon)
                .font(.hudDisplay(14))
                .textCase(.uppercase)
                .foregroundStyle(Color.hudOK)
                .hudGlow(.hudOK, radius: 4)
            if case .message(let text) = confirmation.kind {
                Text("“\(text)”").font(.caption).foregroundStyle(Color.hudInk).lineLimit(3)
            }
            ForEach(confirmation.options) { option in
                Button { onSelect(option) } label: {
                    Label(option.label, systemImage: icon).frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(HUDButtonStyle(color: .hudOK, filled: true))
            }
            Button(role: .cancel, action: onCancel) {
                Text("Cancel").frame(maxWidth: .infinity)
            }
            .buttonStyle(HUDButtonStyle(color: .hudMuted))
            if confirmation.options.count == 1 {
                Text("Or just say \"Yes\" or \"No\".").font(.hudMono(10)).foregroundStyle(Color.hudMuted)
            }
        }
        .padding(14)
        .hudPanel(border: Color.hudOK.opacity(0.7), glow: Color.hudOK.opacity(0.25), accent: .hudOK, tint: .hudOK)
    }
}
