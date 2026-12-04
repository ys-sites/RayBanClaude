import SwiftUI

struct CameraDiagnosticsView: View {
    @ObservedObject var viewModel: SessionViewModel
    @State private var testing = false
    @State private var result = "Ready"
    @State private var image: UIImage?
    @State private var exportURL: URL?
    @AppStorage("JarvisIMURollMapping") private var mapping = "Unverified"
    @AppStorage("JarvisCameraOrientation") private var orientation = "SDK metadata"

    var body: some View {
        Form {
            Section("Test glasses camera") {
                Button(testing ? "Testing…" : "Test glasses camera") {
                    testing = true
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
                                result = String(format: "%.2f seconds · %d × %d · orientation %d", Date().timeIntervalSince(began), raw.cgImage?.width ?? 0, raw.cgImage?.height ?? 0, raw.imageOrientation.rawValue)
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
