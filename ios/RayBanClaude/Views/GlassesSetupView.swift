import SwiftUI
import UserNotifications

extension GlassesSetup {
    /// The setup as it is right now
    @MainActor
    init(viewModel: SessionViewModel, glasses: RayBanManager, pictureSeen: Bool) {
        self.init(hasClaudeKey: viewModel.config.hasDirectKey,
                  micAllowed: viewModel.micAllowed,
                  isLinked: glasses.isRegistered,
                  isConnected: glasses.hasActiveDevice,
                  hasSeenPicture: pictureSeen)
    }
}

/// Guides through everything the glasses need, one step at a time. Finished steps tick themselves off.
struct GlassesSetupView: View {
    static let pictureSeenKey = "JarvisCameraVerified"

    @ObservedObject private var viewModel: SessionViewModel
    @ObservedObject private var glasses: RayBanManager
    @AppStorage(GlassesSetupView.pictureSeenKey) private var pictureSeen = false
    @State private var testImage: UIImage?
    @State private var testProblem: String?
    @State private var isTesting = false
    @State private var showHelp = false
    private let onStart: () -> Void

    init(viewModel: SessionViewModel, onStart: @escaping () -> Void) {
        self.viewModel = viewModel
        self.glasses = viewModel.rayBanManager
        self.onStart = onStart
    }

    private var setup: GlassesSetup {
        GlassesSetup(viewModel: viewModel, glasses: glasses, pictureSeen: pictureSeen)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if setup.isReady || (setup.isOnlyAsleep && testImage != nil) {
                    AccentTitle(before: "You're ", word: "ready")
                    readyCard
                } else {
                    AccentTitle(before: "Connect your ", word: "glasses", size: 30)
                }
                steps
                help
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(alignment: .top) {
            HeroWash().frame(height: 320).ignoresSafeArea(edges: .top)
        }
        .background(Color.hudBackground.ignoresSafeArea())
        .toolbarBackground(.hidden, for: .navigationBar)
        .animation(.easeInOut(duration: 0.25), value: setup)
        .onAppear { viewModel.refreshPermissions() }
    }

    // MARK: Ready

    private var readyCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let testImage {
                FindPhoto(image: testImage).frame(height: 240)
                Text("This is what your glasses see.").font(.subheadline).foregroundStyle(Color.hudMuted)
            }
            PrimaryPill(title: "Start thrifting", action: onStart)
            SecondaryPill(title: "Test the voice in your glasses", icon: "speaker.wave.2") { viewModel.playVoiceTest() }
            if let testProblem { problem(testProblem) }
            Button(isTesting ? "Taking a picture" : "Take another test picture") { takeTestPicture() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.hudCyan)
                .frame(maxWidth: .infinity, minHeight: 44)
                .disabled(isTesting)
        }
        .card(padding: 20)
    }

    // MARK: Steps

    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(GlassesSetup.Step.allCases) { step in
                let isNext = setup.next == step
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        marker(step, isNext: isNext)
                        Text(step.title)
                            .font(.hudDisplay(17, weight: isNext ? .semibold : .medium))
                            .foregroundStyle(isNext || setup.isDone(step) ? Color.hudInk : Color.hudMuted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(setup.isDone(step) ? "Done" : "Open")
                    if isNext { control(for: step) }
                }
                .padding(.vertical, 14)
                if step != GlassesSetup.Step.allCases.last {
                    Rectangle().fill(Color.hudLine).frame(height: HUDMetrics.hairline)
                }
            }
        }
        .padding(.vertical, -10)
        .card(padding: 20)
    }

    private func marker(_ step: GlassesSetup.Step, isNext: Bool) -> some View {
        let done = setup.isDone(step)
        return ZStack {
            Circle().fill(done ? Color.hudOK : isNext ? Color.hudCyan : Color.hudTint)
            if done {
                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
            } else {
                Text("\(step.rawValue + 1)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isNext ? Color.hudOnAccent : Color.hudMuted)
            }
        }
        .frame(width: 30, height: 30)
    }

    @ViewBuilder
    private func control(for step: GlassesSetup.Step) -> some View {
        switch step {
        case .claude:
            ClaudeKeyForm(viewModel: viewModel)
        case .microphone:
            explain("So Jarvis hears “Hey Jarvis”. Listening for it happens on the iPhone only.")
            PrimaryPill(title: "Allow microphone") { Task { await viewModel.allowMicrophone() } }
        case .link:
            explain("The Meta AI app opens. Tap Allow there and you come straight back.")
            if let text = glasses.registrationProblem { problem(text) }
            PrimaryPill(title: glasses.isRegistering ? "Open Meta AI again" : "Link in Meta AI") {
                Task { await viewModel.connectGlasses() }
            }
        case .wear:
            HStack(spacing: 10) {
                ProgressView().tint(.hudCyan)
                explain("Open the temples and put the glasses on. This ticks itself off.")
            }
            Button("They're on, take a test picture anyway") { takeTestPicture() }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.hudCyan)
                .frame(minHeight: 44)
                .disabled(isTesting)
            if let testProblem { problem(testProblem) }
        case .picture:
            explain("The first time, Meta AI asks if this app may use the camera. Waking the glasses can take half a minute.")
            if let testProblem { problem(testProblem) }
            PrimaryPill(title: isTesting ? "Waiting for the picture" : "Take a test picture", isBusy: isTesting) {
                takeTestPicture()
            }
        }
    }

    private func explain(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Color.hudMuted).fixedSize(horizontal: false, vertical: true)
    }

    private func problem(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(Color.hudBad)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func takeTestPicture() {
        guard !isTesting else { return }
        isTesting = true
        testProblem = nil
        Task {
            let data = await glasses.captureSilentFrame()
            isTesting = false
            guard let image = data.flatMap(UIImage.init(data:)) else {
                testProblem = glasses.lastCaptureFailure?.message ?? "No picture arrived. Take the glasses off, put them on again and retry."
                return
            }
            testImage = image
            pictureSeen = true
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            // Finds also show on the lock screen while the phone is in the pocket
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
    }

    // MARK: Help

    private var help: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { withAnimation { showHelp.toggle() } } label: {
                HStack {
                    Text("It won't connect").font(.hudDisplay(17, weight: .semibold)).foregroundStyle(Color.hudInk)
                    Spacer()
                    Image(systemName: showHelp ? "chevron.up" : "chevron.down").foregroundStyle(Color.hudCyan)
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressedStyle())
            if showHelp { GlassesHelp() }
        }
        .card(padding: 20)
    }
}

/// What Meta wants before it lets a self-installed app use the glasses
struct GlassesHelp: View {
    @Environment(\.openURL) private var openURL

    private let developerSteps = [
        "Sign in at the Wearables Developer Center and verify your identity (photo ID and selfie, 18 or older).",
        "There, open Team, then Members, and connect the Meta account you use in the Meta AI app. Accept the link.",
        "In the Meta AI app open Settings, then App info. Tap the version number five times and turn on Developer Mode.",
        "Come back here and link your glasses.",
    ]
    private let checks = [
        "Update the Meta AI app (V302 or newer) and the glasses (V130 or newer). Older glasses software ends the camera when the microphone opens.",
        "Developer Mode can switch itself off after an update. Turn it on again.",
        "Close the Meta AI app after linking. It can hold on to the camera.",
        "Still stuck? Put the glasses in their case for ten seconds, then put them on again.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Since December 2026 Meta only lets verified developers use Developer Mode, and this app needs it. You do this once.")
                .foregroundStyle(Color.hudInk)
            ForEach(Array(developerSteps.enumerated()), id: \.offset) { index, text in
                HStack(alignment: .top, spacing: 12) {
                    HUDStepBadge(number: index + 1)
                    Text(text).foregroundStyle(Color.hudInk)
                }
            }
            SecondaryPill(title: "Open the Developer Center", icon: "safari") { open("https://wearables.developer.meta.com") }
            SecondaryPill(title: "Open the Meta AI app", icon: "eyeglasses") { open("fb-viewapp://") }
            Text("Also worth checking").font(.hudDisplay(16, weight: .semibold)).foregroundStyle(Color.hudInk).padding(.top, 4)
            ForEach(checks, id: \.self) { Text($0).foregroundStyle(Color.hudMuted) }
        }
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { openURL(url) }
    }
}

/// Paste, check and save the Claude API key
struct ClaudeKeyForm: View {
    @ObservedObject var viewModel: SessionViewModel
    var onSaved: () -> Void = {}
    @State private var key = ""
    @State private var problem: String?
    @State private var isChecking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Claude looks through the glasses for you. A thrifting trip usually costs a few cents.")
                .font(.subheadline)
                .foregroundStyle(Color.hudMuted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                SecureField("sk-ant-…", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(save)
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in key = strings.first ?? "" }
                }
                .labelStyle(.titleOnly)
                .buttonBorderShape(.capsule)
                .tint(.hudGold)
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(minHeight: 52)
            .background(Color.hudBackground, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
            if let problem {
                Label(problem, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(Color.hudBad)
            }
            PrimaryPill(title: isChecking ? "Checking the key" : "Save key", isBusy: isChecking, action: save)
            if let url = URL(string: "https://console.anthropic.com/settings/keys") {
                Link("Get a key from Anthropic", destination: url)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.hudCyan)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
        }
    }

    private func save() {
        let cleaned = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ClaudeConfig.isKeyShaped(cleaned) else {
            problem = "That doesn't look like a Claude key. It starts with sk-ant-."
            return
        }
        problem = nil
        isChecking = true
        Task {
            let outcome = await ClaudeKeyCheck.run(key: cleaned)
            isChecking = false
            guard outcome != .rejected else {
                problem = "Claude doesn't accept this key. Copy it again or create a new one."
                return
            }
            key = ""
            viewModel.saveClaudeKey(cleaned)
            onSaved()
        }
    }
}
