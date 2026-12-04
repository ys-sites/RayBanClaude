import SwiftUI
import UIKit

// MARK: - Full-Screen Hands-Free QR Calibration Flow (Prompt 12 Section 4)

struct CameraCalibrationFlowView: View {
    @ObservedObject var viewModel: SessionViewModel
    @StateObject private var controller = CameraCalibrationController()
    @Environment(\.dismiss) private var dismiss
    @State private var originalBrightness: CGFloat = UIScreen.main.brightness
    @State private var qrImage: UIImage? = CameraCalibrationController.generateQRImage(size: 320)

    var body: some View {
        ZStack {
            Color.white.ignoresSafeArea()

            VStack(spacing: 22) {
                HStack {
                    Spacer()
                    Button("Close") {
                        controller.stop(rayBanManager: viewModel.rayBanManager)
                        dismiss()
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.black.opacity(0.75))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.black.opacity(0.06), in: Capsule())
                }
                .padding(.horizontal, 20)
                .padding(.top, 12)

                Spacer()

                if let qrImage {
                    Image(uiImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 260, height: 260)
                        .overlay {
                            // Subtle center crosshair so the wearer's eye locks on the exact middle
                            Circle()
                                .stroke(Color.black.opacity(0.35), lineWidth: 1.5)
                                .frame(width: 22, height: 22)
                        }
                        .accessibilityLabel("Eye-level calibration QR code")
                }

                VStack(spacing: 8) {
                    Text(controller.phase.statusText)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .multilineTextAlignment(.center)

                    if controller.phase.isRunning {
                        Text(controller.isStill ? "Head steady — looking for QR…" : "Hold steady at eye level…")
                            .font(.hudMono(12))
                            .foregroundStyle(Color.black.opacity(0.6))
                    } else if case .timedOut = controller.phase {
                        Button("Try again") {
                            startCalibration()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.black)
                        .padding(.top, 6)
                    } else if case .failed = controller.phase {
                        Button("Retry") {
                            startCalibration()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Color.black)
                        .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 24)

                Spacer()
            }
        }
        .onAppear {
            originalBrightness = UIScreen.main.brightness
            UIScreen.main.brightness = 1.0
            startCalibration()
        }
        .onDisappear {
            UIScreen.main.brightness = originalBrightness
            controller.stop(rayBanManager: viewModel.rayBanManager)
        }
    }

    private func startCalibration() {
        controller.onSample = { image, mode in
            viewModel.recordCalibrationSample(image, mode: mode)
        }
        controller.speakLine = { line in
            viewModel.speakCalibrationPrompt(line)
        }
        controller.onFinished = { updated, frame in
            viewModel.completeCameraCalibration(updated, referenceFrame: frame)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                dismiss()
            }
        }
        controller.start(rayBanManager: viewModel.rayBanManager, existing: viewModel.calibrationStore.calibration)
    }
}

// MARK: - Settings → Camera: "What Jarvis Sees" Live Preview & Fine-Tune (Prompt 12 Section 5)

struct CameraCalibrationSettingsView: View {
    @ObservedObject var viewModel: SessionViewModel
    @ObservedObject var store: CameraCalibrationStore
    @ObservedObject var rayBanManager: RayBanManager
    @State private var showCalibrationFlow = false
    @State private var previewActive = false
    @State private var previewDetector = PauseDetector()

    var body: some View {
        Form {
            previewSection
            calibrationActionsSection
            fineTuneSection
            if store.calibration.showLastScanCrop {
                lastScanCropSection
            }
        }
        .navigationTitle("Camera calibration")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showCalibrationFlow) {
            CameraCalibrationFlowView(viewModel: viewModel)
        }
        .onDisappear {
            stopLivePreview()
        }
    }

    private var previewSection: some View {
        Section {
            VStack(spacing: 10) {
                GazePreviewCanvas(
                    image: livePreviewImage,
                    calibration: store.calibration,
                    rollDegrees: store.calibration.rollCorrectionEnabled ? rayBanManager.activeHeadRollDegrees() : nil
                )
                .frame(height: 280)
                .clipShape(RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: HUDMetrics.radius, style: .continuous)
                        .strokeBorder(Color.hudLine, lineWidth: HUDMetrics.hairline)
                )

                HStack {
                    Button(previewActive ? "Stop live preview" : "Start live glasses preview") {
                        if previewActive { stopLivePreview() } else { startLivePreview() }
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.hudCyan)

                    Spacer()

                    if !rayBanManager.measuredFrameGeometry.isEmpty {
                        Text(rayBanManager.measuredFrameGeometry)
                            .font(.hudMono(10))
                            .foregroundStyle(Color.hudMuted)
                    }
                }

                HStack(spacing: 14) {
                    Label("Eye-level view", systemImage: "viewfinder")
                        .font(.hudMono(10))
                        .foregroundStyle(Color.hudGold)
                    if store.calibration.wideEyeLevel {
                        Text("Full lens width")
                            .font(.hudMono(10))
                            .foregroundStyle(Color.hudMuted)
                    }
                    Spacer()
                }
            }
            .padding(.vertical, 4)
        } header: {
            HUDLabel("What Jarvis sees")
        } footer: {
            Text("The bright box shows the exact eye-level area Jarvis reads. Dimmed edges stay outside the primary gaze crop.")
        }
    }

    private var calibrationActionsSection: some View {
        Section {
            Button {
                stopLivePreview()
                showCalibrationFlow = true
            } label: {
                Label("Calibrate eye level", systemImage: "viewfinder")
            }

            if let date = store.calibration.calibratedAt {
                LabeledContent("Last calibrated", value: date.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Measured roll offset", value: String(format: "%.1f°", store.calibration.rollOffsetDegrees))
            } else {
                LabeledContent("Status", value: "Using eye-level defaults")
            }

            Button("Reset to default", role: .destructive) {
                store.resetToDefault()
            }
        } header: {
            HUDLabel("Hands-free calibration")
        } footer: {
            Text("Say \"Hey Jarvis, calibrate\" anytime or tap above for a 20-second two-step QR calibration.")
        }
    }

    private var fineTuneSection: some View {
        Section {
            Toggle("Roll correction", isOn: $store.calibration.rollCorrectionEnabled)
            Toggle("Show last scan crop", isOn: $store.calibration.showLastScanCrop)
            Toggle("Wide eye-level view (full lens width)", isOn: $store.calibration.wideEyeLevel)

            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Vertical view coverage", value: "\(Int((store.calibration.cropFraction * 100).rounded()))%")
                Slider(
                    value: $store.calibration.cropFraction,
                    in: CameraCalibration.cropFractionRange,
                    step: 0.05
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                if !store.calibration.wideEyeLevel {
                    LabeledContent("Eye level X (left / right)", value: String(format: "%.2f", store.calibration.rackGaze.x))
                    Slider(value: $store.calibration.rackGaze.x, in: 0.10...0.90, step: 0.01)
                }
                LabeledContent("Eye level Y (up / down)", value: String(format: "%.2f", store.calibration.rackGaze.y))
                Slider(value: $store.calibration.rackGaze.y, in: 0.10...0.90, step: 0.01)
            }
            LabeledContent("Close-up X", value: String(format: "%.2f", store.calibration.closeUpGaze.x))
            Slider(value: $store.calibration.closeUpGaze.x, in: 0...1, step: 0.01)
            LabeledContent("Close-up Y", value: String(format: "%.2f", store.calibration.closeUpGaze.y))
            Slider(value: $store.calibration.closeUpGaze.y, in: 0...1, step: 0.01)
        } header: {
            HUDLabel("Fine-tune")
        } footer: {
            Text("Adjust the rack and close-up gaze windows. Close-up crops are capped at 60% so tags stay readable; the wide view keeps the full lens width.")
        }
    }

    private var lastScanCropSection: some View {
        Section {
            if let crop = store.lastScanCropImage {
                HStack(spacing: 12) {
                    if let full = store.lastScanFullImage, let box = store.lastScanGazeBox {
                        VStack(spacing: 4) {
                            AnnotatedFrameThumbnail(image: full, gazeBox: box)
                                .frame(height: 130)
                            Text("Full frame")
                                .font(.hudMono(10))
                                .foregroundStyle(Color.hudMuted)
                        }
                    }
                    VStack(spacing: 4) {
                        Image(uiImage: crop)
                            .resizable()
                            .scaledToFit()
                            .frame(height: 130)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.hudGold, lineWidth: 1))
                        Text(store.lastScanClampedHard ? "Sent crop ⚠️" : "Sent crop ✓")
                            .font(.hudMono(10))
                            .foregroundStyle(store.lastScanClampedHard ? Color.hudWarn : Color.hudOK)
                    }
                }
                .padding(.vertical, 4)
            } else {
                Text("No scan crop captured yet in this session.")
                    .font(.caption)
                    .foregroundStyle(Color.hudMuted)
            }
        } header: {
            HUDLabel("Last scan sent to Claude")
        }
    }

    private var livePreviewImage: UIImage? {
        rayBanManager.latestImage ?? store.lastScanFullImage
    }

    private func startLivePreview() {
        previewActive = true
        try? rayBanManager.start()
        Task {
            let ok = await rayBanManager.beginScanning(detector: previewDetector, lowFrameRate: true)
            if !ok { previewActive = false }
        }
    }

    private func stopLivePreview() {
        guard previewActive else { return }
        previewActive = false
        rayBanManager.endScanning()
    }
}

/// Renders the dimmed full frame with live roll levelling and bright Rack + Close-up gaze overlays.
struct GazePreviewCanvas: View {
    let image: UIImage?
    let calibration: CameraCalibration
    let rollDegrees: Double?

    var body: some View {
        GeometryReader { geometry in
            if let image {
                let correction = CameraCalibration.effectiveRollCorrectionDegrees(headRollDegrees: rollDegrees, rollOffsetDegrees: calibration.rollOffsetDegrees, enabled: calibration.rollCorrectionEnabled)
                let frame = ImageTools.rotateLevel(image, degrees: correction)
                let scale = min(geometry.size.width / frame.size.width, geometry.size.height / frame.size.height)
                let size = CGSize(width: frame.size.width * scale, height: frame.size.height * scale)
                ZStack(alignment: .topLeading) {
                    Image(uiImage: frame).resizable().frame(width: size.width, height: size.height).opacity(0.45)
                    gazeBox(calibration.rackGaze, label: "Rack", color: .hudGold, size: size)
                    gazeBox(calibration.closeUpGaze, label: "Close-up", color: .hudCyan, size: size)
                }
                .frame(width: size.width, height: size.height)
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
            } else {
                Text("Start the glasses preview to check both gaze windows")
                    .font(.hudMono(12)).foregroundStyle(Color.hudMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color.hudBackground)
    }

    private func gazeBox(_ gaze: CGPoint, label: String, color: Color, size: CGSize) -> some View {
        let box = CameraCalibration.gazeWindowRect(gaze: gaze, fraction: calibration.cropFraction).rect
        return Rectangle().strokeBorder(color, lineWidth: 2)
            .overlay(alignment: .topLeading) { Text(label).font(.hudMono(10)).foregroundStyle(color).padding(3) }
            .frame(width: box.width * size.width, height: box.height * size.height)
            .position(x: box.midX * size.width, y: box.midY * size.height)
    }
}

/// Draws a face-blurred full frame with the exact normalized gaze crop window overlaid cleanly.
struct AnnotatedFrameThumbnail: View {
    let image: UIImage
    let gazeBox: CGRect

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .overlay {
                GeometryReader { geo in
                    let rect = CGRect(
                        x: gazeBox.origin.x * geo.size.width,
                        y: gazeBox.origin.y * geo.size.height,
                        width: gazeBox.width * geo.size.width,
                        height: gazeBox.height * geo.size.height
                    )
                    Rectangle()
                        .strokeBorder(Color.hudGold, lineWidth: 1.75)
                        .frame(width: max(4, rect.width), height: max(4, rect.height))
                        .position(x: rect.midX, y: rect.midY)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.hudLineStrong, lineWidth: HUDMetrics.hairline))
    }
}
