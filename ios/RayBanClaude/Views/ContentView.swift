import SwiftUI
import AVFoundation

/// Frame of the app: four tabs, plus everything that has to be visible on every tab
/// (running scan, timers, follow-up questions, messages).
struct ContentView: View {
    @ObservedObject private var viewModel: SessionViewModel
    @ObservedObject private var thriftScanner: ThriftScanner
    @ObservedObject private var stylistScanner: StylistScanner
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab = DemoMode.startTab
    @State private var openedItem: UnifiedItem?
    @State private var keyboardVisible = false
    @State private var hasStarted = false

    init(viewModel: SessionViewModel) {
        self.viewModel = viewModel
        self.thriftScanner = viewModel.thriftScanner
        self.stylistScanner = viewModel.stylistScanner
    }

    private var isScanning: Bool { thriftScanner.isScanning || stylistScanner.isScanning }
    private var keepsScreenOn: Bool { viewModel.config.keepScreenOn || isScanning }

    var body: some View {
        VStack(spacing: 0) {
            screen.frame(maxWidth: .infinity, maxHeight: .infinity)
            overlays
            if !keyboardVisible { AppTabBar(selection: $tab) }
        }
        .background(Color.hudBackground.ignoresSafeArea())
        .animation(.easeInOut(duration: 0.2), value: viewModel.errorMessage)
        .animation(.easeInOut(duration: 0.2), value: viewModel.pendingPermission)
        .sheet(item: messageDraftBinding) { draft in
            MessageComposeView(draft: draft) { viewModel.phoneActions.messageDraft = nil }
                .ignoresSafeArea()
        }
        .sheet(isPresented: $viewModel.showSetup) { setupSheet }
        .sheet(item: $openedItem) { item in
            NavigationStack {
                UnifiedItemDetailView(item: item, itemStore: viewModel.unifiedStore)
                    .toolbar { ToolbarItem(placement: .topBarLeading) { Button("Done") { openedItem = nil } } }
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
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardVisible = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardVisible = false }
        .onChange(of: viewModel.notice) { _, notice in hideNoticeLater(notice) }
        .onChange(of: scenePhase) { _, phase in viewModel.scenePhaseChanged(phase) }
        // The iPhone may lock while Jarvis only listens (pocket mode), but not during a live scan
        .onChange(of: keepsScreenOn, initial: true) { _, on in UIApplication.shared.isIdleTimerDisabled = on }
        .onChange(of: thriftScanner.isScanning) { _, scanning in
            if scanning {
                viewModel.showSetup = false
                tab = .home
            }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .task {
            guard !hasStarted, !DemoMode.isActive else { return }
            hasStarted = true
            await viewModel.start()
        }
    }

    @ViewBuilder
    private var screen: some View {
        switch tab {
        case .home: HomeView(viewModel: viewModel, openTab: { tab = $0 }, openItem: { openedItem = $0 })
        case .finds:
            FindsView(viewModel: viewModel) {
                tab = .home
                viewModel.startThriftScan()
            }
        case .chat: ChatView(viewModel: viewModel)
        case .settings: SettingsView(viewModel: viewModel)
        }
    }

    private var setupSheet: some View {
        NavigationStack {
            GlassesSetupView(viewModel: viewModel) {
                viewModel.showSetup = false
                tab = .home
                viewModel.startThriftScan()
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Close") { viewModel.showSetup = false }.fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - On every tab

    private var overlays: some View {
        VStack(spacing: 8) {
            if thriftScanner.isScanning && tab != .home {
                LiveStrip(viewModel: viewModel) { tab = .home }.padding(.horizontal, 16)
            }
            if !viewModel.phoneActions.timers.isEmpty {
                TimersBar(timers: viewModel.phoneActions.timers) { viewModel.phoneActions.cancel($0) }
            }
            if !viewModel.offlineQueue.isOnline {
                banner("No internet. Jarvis carries on as soon as it's back.", icon: "wifi.slash", color: .hudWarn)
            }
            if let confirmation = viewModel.phoneActions.confirmation {
                ActionConfirmationCard(confirmation: confirmation,
                                       onSelect: { viewModel.confirmAction($0) },
                                       onCancel: { viewModel.dismissAction() })
                    .padding(.horizontal, 16)
            }
            if let request = viewModel.pendingPermission {
                PermissionCard(request: request) { allow in
                    Task { await viewModel.answerPermission(request, allow: allow) }
                }
                .padding(.horizontal, 16)
            }
            if let code = viewModel.codeToast { codeBanner(code).padding(.horizontal, 16) }
            if let notice = viewModel.notice { banner(notice, icon: "info.circle", color: .hudCyan) }
            if let error = viewModel.errorMessage { errorBanner(error) }
        }
        .padding(.bottom, 8)
    }

    private func banner(_ text: String, icon: String, color: Color) -> some View {
        Label { Text(text).foregroundStyle(Color.hudInk) } icon: { Image(systemName: icon).foregroundStyle(color) }
            .font(.subheadline)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .hudPanel()
            .padding(.horizontal, 16)
    }

    private func errorBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(Color.hudBad)
            Text(text).font(.subheadline).foregroundStyle(Color.hudInk).lineLimit(4)
            Spacer(minLength: 0)
            Button { viewModel.errorMessage = nil } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.hudMuted)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss message")
        }
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .hudPanel(border: Color.hudBad.opacity(0.35))
        .padding(.horizontal, 16)
    }

    private func codeBanner(_ code: DetectedCode) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(code.typeLabel).font(.caption.weight(.semibold)).foregroundStyle(Color.hudMuted)
                Text(code.value).font(.subheadline).foregroundStyle(Color.hudInk).lineLimit(2)
            }
            Spacer(minLength: 0)
            Button { viewModel.copyCodeToClipboard(code) } label: {
                Image(systemName: "doc.on.doc").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Copy code")
            Button { viewModel.sendCodeToChat(code) } label: {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 24)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Ask Jarvis about this code")
        }
        .foregroundStyle(Color.hudCyan)
        .padding(.leading, 14)
        .padding(.vertical, 4)
        .hudPanel()
    }

    // MARK: - Bindings

    private var messageDraftBinding: Binding<MessageDraft?> {
        Binding(get: { viewModel.phoneActions.messageDraft }, set: { viewModel.phoneActions.messageDraft = $0 })
    }

    private var pairingBinding: Binding<Bool> {
        Binding(get: { viewModel.pendingPairing != nil }, set: { if !$0 { viewModel.pendingPairing = nil } })
    }

    private var pairingMessage: String {
        let host = viewModel.pendingPairing?.host ?? ""
        let port = viewModel.pendingPairing.map { String($0.port) } ?? ""
        return "Jarvis will connect to \(host):\(port). Only confirm if you just scanned the QR code in your own dashboard."
    }

    private func hideNoticeLater(_ notice: String?) {
        guard notice != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if viewModel.notice == notice { viewModel.notice = nil }
        }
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
