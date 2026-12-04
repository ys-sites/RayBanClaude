import SwiftUI
import AVKit

struct CameraDiagnosticsView: View {
    @ObservedObject var viewModel: SessionViewModel
    @State private var testing = false
    @State private var result = "Ready"
    @State private var image: UIImage?
    @State private var exportURL: URL?
    @AppStorage("JarvisIMURollMapping") private var mapping = "Unverified"
    @AppStorage("JarvisCameraOrientation") private var orientation = "SDK metadata"

    @AppStorage("JarvisCameraSource") private var cameraSource = "Automatic"

    var body: some View {
        Form {
            Section("Hardware diagnostics") {
                Picker("Conversation camera", selection: $cameraSource) {
                    ForEach(["Automatic", "Glasses", "iPhone"], id: \.self) { Text($0) }
                }
                .onChange(of: cameraSource) { _, _ in viewModel.refreshCameraSource() }
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    Text(viewModel.rayBanManager.diagnosticReport).font(.caption).textSelection(.enabled)
                    Text("Kokoro " + KokoroSpeech.shared.state.label).font(.caption)
                    Text("Last successful glasses capture " + (viewModel.rayBanManager.lastSuccessfulCapture?.formatted() ?? "None"))
                }
                SystemAudioRoutePicker().frame(height: 40)
                Button("Test glasses audio") { viewModel.speechManager.testTone() }
                Button("Test Apple voice") { viewModel.speechManager.testAppleVoice() }
                Button("Test JARVIS voice") { Task { await viewModel.speechManager.testJarvisVoice() } }
                Button("Reconnect glasses") {
                    viewModel.rayBanManager.stop()
                    do { try viewModel.rayBanManager.start() }
                    catch { result = error.localizedDescription }
                }
                Button("Copy diagnostic report") {
                    UIPasteboard.general.string = viewModel.rayBanManager.diagnosticReport + "\nKokoro=" + KokoroSpeech.shared.state.label
                }
            }
            Section("Test glasses camera") {
                Button(testing ? "Testing…" : "Test glasses camera") {
                    testing = true
                    image = nil
                    Task {
                        let began = Date()
                        let capture = await viewModel.rayBanManager.capturePhotoResult()
                        switch capture {
                        case .success(let data):
                            // Privacy: fail safely – show nothing when the test image
                            // cannot be privacy-checked, instead of the unblurred frame
                            if let raw = UIImage(data: data),
                               let safe = PrivacyImageProcessor.sanitizeForStorageOrNil(ImageTools.normalizedUp(raw)) {
                                image = safe
                                result = viewModel.rayBanManager.lastCaptureKind + " ? " + String(format: "%.2f seconds · %d × %d · orientation %d", Date().timeIntervalSince(began), raw.cgImage?.width ?? 0, raw.cgImage?.height ?? 0, raw.imageOrientation.rawValue)
                            } else {
                                result = "Privacy check failed – test image not shown"
                            }
                        case .failure(let failure):
                            result = String(format: "%.2f seconds · ", Date().timeIntervalSince(began)) + String(describing: failure) + "\n" + failure.message
                        }
                        testing = false
                    }
                }
                .disabled(testing)
                Text(result).font(.hudMono(12)).textSelection(.enabled)
                if let image { Image(uiImage: image).resizable().scaledToFit() }
            }
            Section("Hardware configuration") {
                Picker("Image orientation", selection: $orientation) {
                    ForEach(["SDK metadata", "Up", "Right", "Down", "Left"], id: \.self) { Text($0) }
                }
                Picker("IMU roll axes", selection: $mapping) {
                    ForEach(["Unverified", "X / -Y", "-X / -Y", "X / -Z", "-X / -Z"], id: \.self) { Text($0) }
                }
                Text("Keep IMU axes Unverified until real samples establish their mapping. Rotation is skipped in this state. Image orientation follows DAT metadata unless you select an override.")
                    .font(.caption)
            }
            Section("Debug log") {
                Button("Prepare diagnostic export") {
                    CameraDiagnostics.shared.log("configuration orientation=\(orientation) rollAxes=\(mapping)")
                    exportURL = CameraDiagnostics.shared.export()
                }
                if let exportURL { ShareLink("Export camera logs", item: exportURL) }
                Text("Includes device and stream states, permissions, capture duration, resolution, orientation and raw IMU samples. Logs stay on this device until you share them.").font(.caption)
            }
        }
        .navigationTitle("Camera Diagnostics")
        .hudList()
    }
}

/// iOS owns Bluetooth output selection. Show the system route picker directly.
private struct SystemAudioRoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView { AVRoutePickerView() }
    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
