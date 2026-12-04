import SwiftUI

struct TranscriptView: View {
    let messages: [TranscriptMessage]
    let fileRequest: @MainActor (String) -> URLRequest?
    @ObservedObject var captureStore: ChatCaptureStore
    var onRecalibrate: () -> Void = {}
    var onTapOutside: () -> Void = {}

    @State private var showRecentViews = true
    @State private var viewerSelection: UUID?

    var body: some View {
        VStack(spacing: 0) {
            // Live scanning: collapsible "Recent views" strip (last 3 frames) without flooding chat
            if !captureStore.recentScans.isEmpty {
                recentViewsStrip
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: 8) {
                        ForEach(messages) { message in
                            MessageBubble(
                                message: message,
                                fileRequest: fileRequest,
                                capture: message.captureId.flatMap { captureStore.item(for: $0) },
                                captureStore: captureStore,
                                onTapCapture: { id in viewerSelection = id }
                            )
                            .id(message.id)
                        }
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                    .onTapGesture { onTapOutside() }
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: messages.last?.id) { _, lastId in
                    guard let lastId else { return }
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(lastId, anchor: .bottom) }
                }
            }
        }
        // Solid panel background so orb/hint text never bleeds through behind the transcript
        .background(Color.hudSurface)
        .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
            .strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
        .fullScreenCover(item: viewerBinding) { item in
            CaptureGalleryViewer(
                captureStore: captureStore,
                initialId: item.id,
                onRecalibrate: {
                    viewerSelection = nil
                    onRecalibrate()
                }
            )
        }
    }

    private var viewerBinding: Binding<ChatCaptureItem?> {
        Binding(
            get: { viewerSelection.flatMap { captureStore.item(for: $0) } },
            set: { viewerSelection = $0?.id }
        )
    }

    private var recentViewsStrip: some View {
        VStack(spacing: 6) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showRecentViews.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eye")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.hudGold)
                    Text("Recent views (\(captureStore.recentScans.count))")
                        .font(.hudMono(10, weight: .semibold))
                        .foregroundStyle(Color.hudMuted)
                        .textCase(.uppercase)
                    Spacer()
                    Image(systemName: showRecentViews ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.hudMuted)
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, showRecentViews ? 2 : 8)
            }
            .buttonStyle(.plain)

            if showRecentViews {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(captureStore.recentScans) { item in
                            Button { viewerSelection = item.id } label: {
                                HStack(spacing: 4) {
                                    if let crop = captureStore.cropImage(for: item) {
                                        Image(uiImage: crop)
                                            .resizable()
                                            .scaledToFill()
                                            .frame(width: 44, height: 44)
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    }
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(item.sourceLabel ?? "Unknown source") · \(item.modeLabel)")
                                            .font(.hudMono(9, weight: .semibold))
                                            .foregroundStyle(Color.hudInk)
                                        Text(item.eyeLevelOK ? "eye level ✓" : "check ⚠️")
                                            .font(.hudMono(9))
                                            .foregroundStyle(item.eyeLevelOK ? Color.hudOK : Color.hudWarn)
                                    }
                                }
                                .padding(5)
                                .background(Color.hudBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
                }
            }
            Divider().overlay(Color.hudLine)
        }
    }
}

struct MessageBubble: View {
    let message: TranscriptMessage
    let fileRequest: @MainActor (String) -> URLRequest?
    var capture: ChatCaptureItem? = nil
    var captureStore: ChatCaptureStore? = nil
    var onTapCapture: (UUID) -> Void = { _ in }

    var body: some View {
        switch message.role {
        case .system:
            VStack(spacing: 6) {
                Text(message.text)
                    .font(.hudMono(11))
                    .foregroundStyle(Color.hudMuted)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                if let capture, let captureStore {
                    CapturePairThumbnail(item: capture, store: captureStore) {
                        onTapCapture(capture.id)
                    }
                }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 8)
        case .user, .assistant:
            bubble
        }
    }

    private var isUser: Bool { message.role == .user }

    /// You in gold, Jarvis/Claude in brass/cyan
    private var roleColor: Color { isUser ? .hudGold : .hudCyan }

    private var bubble: some View {
        let shape = RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
        return HStack(alignment: .bottom, spacing: 6) {
            if isUser { Spacer(minLength: 44) }
            VStack(alignment: isUser ? .trailing : .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(isUser ? "You" : "Jarvis")
                        .font(.hudMono(10, weight: .semibold))
                        .tracking(1.2)
                        .foregroundStyle(roleColor)
                        .textCase(.uppercase)
                    if isUser && !message.delivered {
                        Image(systemName: "clock").font(.system(size: 8)).foregroundStyle(Color.hudMuted)
                            .accessibilityLabel("sending")
                    }
                }
                Text(message.text)
                    .font(.system(size: 14))
                    .foregroundStyle(Color.hudInk)
                    .multilineTextAlignment(isUser ? .trailing : .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)

                if let capture, let captureStore {
                    CapturePairThumbnail(item: capture, store: captureStore) {
                        onTapCapture(capture.id)
                    }
                }

                ForEach(message.attachments) { attachment in
                    AttachmentView(attachment: attachment, request: fileRequest(attachment.path))
                }

                if !message.toolCalls.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "wrench.and.screwdriver").font(.system(size: 8))
                        Text(message.toolCalls.prefix(2).joined(separator: ", ")).font(.hudMono(9))
                        if message.toolCalls.count > 2 {
                            Text("+\(message.toolCalls.count - 2)").font(.hudMono(9)).foregroundStyle(Color.hudMuted)
                        }
                    }
                    .foregroundStyle(Color.hudCyan.opacity(0.75))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Color.hudBackground, in: shape)
            .overlay(alignment: isUser ? .trailing : .leading) {
                Rectangle().fill(roleColor).frame(width: 2)
            }
            .overlay(shape.strokeBorder(roleColor.opacity(isUser ? 0.35 : 0.25), lineWidth: HUDMetrics.hairline))
            .clipShape(shape)
            if !isUser { Spacer(minLength: 44) }
        }
        .padding(.horizontal, 8)
    }
}

/// Side-by-side chat thumbnail pair: (1) full frame with gaze box drawn + (2) exact crop sent to Claude.
struct CapturePairThumbnail: View {
    let item: ChatCaptureItem
    @ObservedObject var store: ChatCaptureStore
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let full = store.fullImage(for: item) {
                        VStack(spacing: 2) {
                            AnnotatedFrameThumbnail(image: full, gazeBox: item.gazeBox)
                                .frame(width: 78, height: 86)
                            Text("Full")
                                .font(.hudMono(9))
                                .foregroundStyle(Color.hudMuted)
                        }
                    }
                    if let crop = store.cropImage(for: item) {
                        VStack(spacing: 2) {
                            Image(uiImage: crop)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 78, height: 86)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.hudGold, lineWidth: 1))
                            Text("Sent")
                                .font(.hudMono(9))
                                .foregroundStyle(Color.hudGold)
                        }
                    }
                }
                HStack(spacing: 6) {
                    Text("\(item.sourceLabel ?? "Unknown source") · \(item.modeLabel)")
                        .font(.hudMono(9, weight: .semibold))
                        .foregroundStyle(Color.hudMuted)
                    Text("·").foregroundStyle(Color.hudMuted)
                    Text(item.statusLabel)
                        .font(.hudMono(9, weight: .semibold))
                        .foregroundStyle(item.eyeLevelOK ? Color.hudOK : Color.hudWarn)
                }
            }
            .padding(6)
            .background(Color.hudSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Captured image in \(item.modeLabel) mode, \(item.statusLabel). Tap to zoom.")
    }
}

/// Full-screen viewer with swipe between captured images, pinch-to-zoom, metadata badge, and "Wrong spot? Recalibrate".
struct CaptureGalleryViewer: View {
    @ObservedObject var captureStore: ChatCaptureStore
    @State private var selectedId: UUID
    let onRecalibrate: () -> Void
    @Environment(\.dismiss) private var dismiss

    init(captureStore: ChatCaptureStore, initialId: UUID, onRecalibrate: @escaping () -> Void) {
        self.captureStore = captureStore
        _selectedId = State(initialValue: initialId)
        self.onRecalibrate = onRecalibrate
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.hudBackground.ignoresSafeArea()

                if captureStore.items.isEmpty {
                    Text("No captured images.")
                        .foregroundStyle(Color.hudMuted)
                } else {
                    TabView(selection: $selectedId) {
                        ForEach(captureStore.items) { item in
                            CaptureDetailPage(item: item, store: captureStore, onRecalibrate: onRecalibrate)
                                .tag(item.id)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .automatic))
                }
            }
            .navigationTitle("What Jarvis saw")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }
}

private struct CaptureDetailPage: View {
    let item: ChatCaptureItem
    @ObservedObject var store: ChatCaptureStore
    let onRecalibrate: () -> Void

    @State private var showFullWithBox = false
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0

    var body: some View {
        VStack(spacing: 12) {
            // Mode, time, and eye-level calibration badge
            HStack(spacing: 8) {
                Text(item.timestamp.formatted(date: .omitted, time: .shortened))
                    .font(.hudMono(11))
                    .foregroundStyle(Color.hudMuted)
                Text("·").foregroundStyle(Color.hudMuted)
                Text("\(item.sourceLabel ?? "Unknown source") · \(item.modeLabel)")
                    .font(.hudMono(11, weight: .semibold))
                    .foregroundStyle(Color.hudInk)
                Spacer()
                Text(item.statusLabel)
                    .font(.hudMono(11, weight: .semibold))
                    .foregroundStyle(item.eyeLevelOK ? Color.hudOK : Color.hudWarn)
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)

            Picker("View", selection: $showFullWithBox) {
                Text("Sent to Claude").tag(false)
                Text("Full frame + box").tag(true)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)

            GeometryReader { geo in
                ZStack {
                    if showFullWithBox, let full = store.fullImage(for: item) {
                        AnnotatedFrameThumbnail(image: full, gazeBox: item.gazeBox)
                            .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                            .scaleEffect(zoomScale)
                    } else if let crop = store.cropImage(for: item) {
                        Image(uiImage: crop)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: geo.size.width, maxHeight: geo.size.height)
                            .scaleEffect(zoomScale)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            zoomScale = min(max(lastZoomScale * value, 1.0), 4.0)
                        }
                        .onEnded { _ in
                            lastZoomScale = zoomScale
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        zoomScale = zoomScale > 1.2 ? 1.0 : 2.2
                        lastZoomScale = zoomScale
                    }
                }
            }
            .padding(.horizontal, 12)

            if let reason = item.warningReason {
                Text(reason)
                    .font(.hudMono(11))
                    .foregroundStyle(Color.hudWarn)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
            }

            Button {
                onRecalibrate()
            } label: {
                Label("Wrong spot? Recalibrate", systemImage: "viewfinder")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.hudBackground)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.hudGold, in: RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
    }
}

/// Attachment from Claude: images are loaded with the token and displayed, otherwise just the name.
struct AttachmentView: View {
    let attachment: Attachment
    let request: URLRequest?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 200, maxHeight: 200)
                    .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius))
                    .overlay(RoundedRectangle(cornerRadius: HUDMetrics.radius).strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
            } else {
                Label(attachment.name, systemImage: attachment.isImage ? "photo" : "paperclip")
                    .font(.hudMono(11))
                    .foregroundStyle(Color.hudInk.opacity(0.85))
            }
        }
        .task(id: attachment.path) {
            guard attachment.isImage, let request,
                  let result = try? await URLSession.shared.data(for: request),
                  (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return }
            image = UIImage(data: result.0)
        }
    }
}
