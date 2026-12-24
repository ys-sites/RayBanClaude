import SwiftUI

/// Conversation with Jarvis: transcript, typing, microphone and expert mode
struct ChatView: View {
    @ObservedObject var viewModel: SessionViewModel
    @State private var text = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 8)
            if viewModel.transcript.isEmpty && viewModel.chatCaptureStore.recentScans.isEmpty {
                empty
            } else {
                TranscriptView(
                    messages: viewModel.transcript,
                    fileRequest: viewModel.bridge.fileRequest,
                    captureStore: viewModel.chatCaptureStore,
                    onRecalibrate: {
                        isTyping = false
                        viewModel.showCalibrationSheet = true
                    },
                    onTapOutside: { isTyping = false }
                )
                .padding(.horizontal, 12)
            }
            if !viewModel.currentTranscription.isEmpty {
                Label(viewModel.currentTranscription, systemImage: "waveform")
                    .font(.subheadline)
                    .foregroundStyle(Color.hudInk)
                    .lineLimit(2)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .hudPanel(border: .hudLineStrong)
                    .padding(.horizontal, 16)
            }
            inputRow.padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(alignment: .top) {
            HeroWash().frame(height: 220).ignoresSafeArea(edges: .top)
        }
        .onChange(of: viewModel.state) { _, state in if state == .listening { isTyping = false } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center) {
                AccentTitle(before: "Ask ", word: "Jarvis", size: 30)
                Spacer()
                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    viewModel.resetConversation()
                } label: {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.hudCyan)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("New conversation")
            }
            HStack(spacing: 8) {
                Circle().fill(stateColor).frame(width: 7, height: 7)
                Text(viewModel.state.rawValue).font(.subheadline).foregroundStyle(Color.hudInk).lineLimit(1)
                Spacer()
                modeMenu
            }
        }
    }

    private var modeMenu: some View {
        Menu {
            ForEach(viewModel.modeManager.visibleModes) { mode in
                Button { viewModel.modeManager.setActiveMode(mode) } label: { Label(mode.name, systemImage: mode.icon) }
            }
        } label: {
            HStack(spacing: 5) {
                Text(viewModel.modeManager.activeMode.name).font(.subheadline.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .foregroundStyle(Color.hudCyan)
            .frame(minHeight: 44)
        }
        .accessibilityLabel("Expert mode: \(viewModel.modeManager.activeMode.name)")
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer()
            Text("Try one of these").font(.subheadline).foregroundStyle(Color.hudMuted)
            ForEach(viewModel.modeManager.activeMode.quickActions, id: \.self) { question in
                ChipButton(title: question) { Task { await viewModel.sendText(question) } }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .contentShape(Rectangle())
        .onTapGesture { isTyping = false }
    }

    // MARK: Input

    private var inputRow: some View {
        HStack(spacing: 10) {
            HStack(spacing: 8) {
                TextField("Message", text: $text, prompt: Text("Write to Jarvis").foregroundStyle(Color.hudMuted))
                    .focused($isTyping)
                    .submitLabel(.send)
                    .foregroundStyle(Color.hudInk)
                    .onSubmit(send)
                if !text.isEmpty {
                    Button(action: send) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.hudOnAccent)
                            .frame(width: 32, height: 32)
                            .background(Color.hudCyan, in: Circle())
                    }
                    .accessibilityLabel("Send")
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 9)
            .frame(minHeight: 52)
            .background(Color.hudSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
            micButton
        }
    }

    private func send() {
        let message = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        isTyping = false
        guard !message.isEmpty else { return }
        Task { await viewModel.sendText(message, typed: true) }
    }

    private var micButton: some View {
        Button {
            isTyping = false
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            viewModel.micTapped()
        } label: {
            ZStack {
                Circle().fill(viewModel.state == .listening ? Color.hudBad : Color.hudCyan)
                if viewModel.isProcessing && viewModel.state == .thinking {
                    ProgressView().tint(.hudOnAccent)
                } else {
                    Image(systemName: micIcon)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Color.hudOnAccent)
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .frame(width: 52, height: 52)
            .background { if viewModel.state == .listening { ListeningPulse(color: .hudBad) } }
        }
        .buttonStyle(PressedStyle())
        .accessibilityLabel(micLabel)
    }

    private var micIcon: String {
        switch viewModel.state {
        case .listening, .idle, .standby, .disconnected: return "mic.fill"
        case .thinking: return "ellipsis"
        case .speaking: return "stop.fill"
        }
    }

    private var micLabel: String {
        switch viewModel.state {
        case .listening: return "Stop listening"
        case .speaking: return "Stop Jarvis talking"
        default: return "Speak"
        }
    }

    private var stateColor: Color {
        switch viewModel.state {
        case .disconnected, .listening: return .hudBad
        case .thinking: return .hudWarn
        case .idle, .standby, .speaking: return .hudOK
        }
    }
}
