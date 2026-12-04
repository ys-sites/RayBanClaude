import SwiftUI
import AVKit

// MARK: - Recording settings section (Settings → after Camera)
//
// Lives in POVRecordingViews.swift so SettingsView stays untouched except for
// one line inserting this section after `cameraSection`.

struct RecordingSettingsSection: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject private var recorder: POVRecordingManager

    @State private var showDiscardConfirm = false
    @State private var showGallery = false

    init(viewModel: SessionViewModel) {
        self.viewModel = viewModel
        self.recorder = viewModel.povRecorder
    }

    var body: some View {
        Section {
            // Status + live preview (the same frame the AI sees).
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 9, height: 9)
                Text(statusText)
                    .font(.subheadline.weight(.medium))
                if recorder.isActive {
                    Text(recorder.elapsedLabel)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if recorder.isRecording {
                    Text("● REC")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.red)
                }
            }

            previewRow

            // Controls
            HStack(spacing: 12) {
                if recorder.isRecording {
                    Button(role: .destructive) { viewModel.stopPOVRecording() } label: {
                        Label("Stop & save", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Button { viewModel.pausePOVRecording() } label: {
                        Label("Pause", systemImage: "pause.fill")
                    }
                    .buttonStyle(.bordered)
                } else if recorder.isPaused {
                    Button { viewModel.resumePOVRecording() } label: {
                        Label("Resume", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    Button(role: .destructive) { viewModel.stopPOVRecording() } label: {
                        Label("Stop & save", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                    Button(role: .destructive) { showDiscardConfirm = true } label: {
                        Label("Discard", systemImage: "trash")
                    }
                    .buttonStyle(.bordered)
                } else {
                    Button { viewModel.startPOVRecording() } label: {
                        Label("Start recording", systemImage: "record.circle")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .confirmationDialog("Discard this recording?", isPresented: $showDiscardConfirm) {
                Button("Discard recording", role: .destructive) {
                    Task { await recorder.discard() }
                }
                Button("Keep recording", role: .cancel) {}
            } message: {
                Text("The partial video file will be deleted.")
            }

            LabeledContent("Video source", value: recorder.isActive ? recorder.videoSourceLabel : viewModel.activeFrameSource.shortLabel)
            LabeledContent("Microphone", value: recorder.micLabel.isEmpty ? AudioSessionManager.shared.microphoneLabel : recorder.micLabel)

            Picker("Microphone", selection: $recorder.micSource) {
                ForEach(POVMicSource.allCases) { source in
                    Text(source.label).tag(source)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Include JARVIS voice", isOn: $recorder.includeJarvisVoice)

            Picker("Quality", selection: $recorder.quality) {
                ForEach(POVQuality.allCases) { quality in
                    Text(quality.label).tag(quality)
                }
            }
            .pickerStyle(.segmented)

            LabeledContent("Storage used", value: "\(recorder.storageLabel) · \(recorder.recordings.count) video\(recorder.recordings.count == 1 ? "" : "s")")

            NavigationLink("Saved videos") {
                POVRecordingGalleryView(recorder: recorder)
            }
            .disabled(recorder.recordings.isEmpty)

            if let error = recorder.lastError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("POV Recording")
        } footer: {
            Text("""
            Records first-person video from the glasses (or the iPhone camera when the glasses are off) together with your microphone and JARVIS's voice, into one video file stored on this iPhone.
            Voice: “Jarvis, start recording”, “stop recording”, “pause recording”, “resume recording”, “save the video”, “how long have we been recording?”
            The glasses' recording light stays on while recording. Locking the phone or backgrounding the app ends the recording and saves what was captured — recording does not continue in the background.
            Microphone and quality changes apply to the next recording.
            """)
        }
    }

    private var statusColor: Color {
        switch recorder.state {
        case .recording: return .red
        case .paused: return .orange
        case .idle: return .secondary
        }
    }

    private var statusText: String {
        switch recorder.state {
        case .recording: return "Recording"
        case .paused: return "Paused — \(recorder.interruptionNote ?? "paused by you")"
        case .idle: return "Not recording"
        }
    }

    @ViewBuilder
    private var previewRow: some View {
        if let image = previewImage {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxHeight: 180)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            HStack {
                Image(systemName: "video.slash")
                Text("No camera frame yet — open the camera or connect the glasses")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var previewImage: UIImage? {
        if viewModel.activeFrameSource == .rayBan {
            return viewModel.rayBanManager.latestImage
        }
        guard let data = viewModel.cameraManager.latestFrame else { return nil }
        return UIImage(data: data)
    }
}

// MARK: - Saved videos gallery

struct POVRecordingGalleryView: View {
    @ObservedObject var recorder: POVRecordingManager

    var body: some View {
        List {
            ForEach(recorder.recordings) { recording in
                NavigationLink {
                    POVRecordingDetailView(recorder: recorder, recording: recording)
                } label: {
                    HStack(spacing: 12) {
                        if let thumb = recorder.thumbnail(for: recording) {
                            Image(uiImage: thumb)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 72, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 6))
                        } else {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(Color.secondary.opacity(0.2))
                                .frame(width: 72, height: 48)
                                .overlay(Image(systemName: "video").foregroundStyle(.secondary))
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(recording.startedAt, style: .date)
                                .font(.subheadline.weight(.medium))
                            Text("\(recording.durationLabel) · \(recording.videoSource) · \(recording.micLabel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            if recording.wasInterrupted {
                                Text("Interrupted — \(recording.interruptionNote ?? "ended early")")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer()
                        Text(recording.sizeLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { indexSet in
                for index in indexSet {
                    recorder.delete(recorder.recordings[index])
                }
            }
        }
        .navigationTitle("Saved videos")
    }
}

// MARK: - One saved video: play, export, share, delete

struct POVRecordingDetailView: View {
    @ObservedObject var recorder: POVRecordingManager
    let recording: POVRecording

    @State private var player: AVPlayer?
    @State private var exportMessage: String?
    @State private var showDeleteConfirm = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let player {
                    VideoPlayer(player: player)
                        .frame(height: 260)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .onAppear { player.play() }
                        .onDisappear { player.pause() }
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(Color.secondary.opacity(0.15))
                        .frame(height: 260)
                        .overlay(Text("Video file not found").foregroundStyle(.secondary))
                }

                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Recorded", value: recording.startedAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("Length", value: recording.durationLabel)
                    LabeledContent("Video", value: recording.videoSource)
                    LabeledContent("Microphone", value: recording.micLabel)
                    LabeledContent("JARVIS voice", value: recording.jarvisIncluded ? "Included" : "Not included")
                    LabeledContent("Size", value: recording.sizeLabel)
                    if recording.wasInterrupted {
                        Text("Interrupted — \(recording.interruptionNote ?? "ended early"). The saved file is the partial recording up to that point.")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 12) {
                    Button {
                        Task {
                            let ok = await recorder.exportToPhotos(recording)
                            exportMessage = ok ? "Saved to Photos" : (recorder.lastError ?? "Could not save to Photos")
                        }
                    } label: {
                        Label("Export to Photos", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)

                    if let url = recorder.fileURL(for: recording) {
                        ShareLink(item: url) {
                            Label("Share", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                    }
                }

                Button(role: .destructive) { showDeleteConfirm = true } label: {
                    Label("Delete video", systemImage: "trash")
                }
                .buttonStyle(.bordered)

                if let message = exportMessage {
                    Text(message).font(.caption).foregroundStyle(.secondary)
                }

                Text("Videos stay on this iPhone unless you export or share them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding()
        }
        .navigationTitle(recording.startedAt.formatted(date: .abbreviated, time: .omitted))
        .onAppear {
            if let url = recorder.fileURL(for: recording) {
                player = AVPlayer(url: url)
            }
        }
        .alert("Delete this video?", isPresented: $showDeleteConfirm) {
            Button("Delete", role: .destructive) {
                recorder.delete(recording)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}

// MARK: - Top-bar recording badge (ContentView)

struct POVRecordingBadge: View {
    @ObservedObject var recorder: POVRecordingManager

    var body: some View {
        Group {
            if recorder.isRecording {
                HStack(spacing: 4) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text("REC \(recorder.elapsedLabel)")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.red)
                        .monospacedDigit()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .hudPanel()
                .accessibilityLabel("Recording \(recorder.elapsedLabel)")
            } else if recorder.isPaused {
                HStack(spacing: 4) {
                    Circle().fill(Color.orange).frame(width: 7, height: 7)
                    Text("Paused")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.orange)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .hudPanel()
                .accessibilityLabel("Recording paused")
            }
        }
    }
}
