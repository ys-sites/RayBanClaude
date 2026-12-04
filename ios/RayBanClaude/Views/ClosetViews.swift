import PhotosUI
import SwiftUI
import UIKit

// MARK: - My Closet list & Add Item (Upgrade 6, Part C)

struct ClosetListView: View {
    @ObservedObject var store: ClosetStore
    @ObservedObject var viewModel: SessionViewModel

    @State private var pickerItem: PhotosPickerItem?
    @State private var showCamera = false
    @State private var isTagging = false
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("Add item from Photos", systemImage: "photo.on.rectangle.angled")
                }
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button {
                        showCamera = true
                    } label: {
                        Label("Add item with iPhone camera", systemImage: "camera")
                    }
                }
                if viewModel.activeFrameSource == .rayBan && viewModel.rayBanManager.isRegistered {
                    Button {
                        Task { await addFromGlasses() }
                    } label: {
                        Label("Add item from Ray-Ban glasses", systemImage: "eyeglasses")
                    }
                }
                if isTagging {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Jarvis is cataloging the piece …").font(.caption).foregroundStyle(Color.hudMuted)
                    }
                }
                if let statusMessage {
                    Text(statusMessage).font(.caption).foregroundStyle(Color.hudGold)
                }
            } header: {
                HUDLabel("Add to My Closet")
            } footer: {
                Text("Or simply say \"Hey Jarvis, add this to my closet\". Uses one quick Haiku call per item (faces blurred on-device); goes-with checks run on-device first for free.")
            }

            if store.items.isEmpty {
                Section {
                    Text("Your closet is empty so far. Add a few staple jackets, knits, trousers, and shoes — or import your generated style profile in Settings → Style profile.")
                        .font(.callout)
                        .foregroundStyle(Color.hudMuted)
                }
            } else {
                ForEach(ClosetItem.Category.allCases) { category in
                    let group = store.items.filter { $0.category == category }
                    if !group.isEmpty {
                        Section {
                            ForEach(group) { item in
                                NavigationLink {
                                    ClosetItemEditView(store: store, item: item)
                                } label: {
                                    HStack(spacing: 12) {
                                        ClosetThumbnail(url: store.photoURL(for: item))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(item.name).font(.headline)
                                            Text(detailLine(item)).font(.caption).foregroundStyle(Color.hudMuted)
                                            if !item.styleTags.isEmpty {
                                                Text(item.styleTags.joined(separator: " · "))
                                                    .font(.caption2)
                                                    .foregroundStyle(Color.hudGold)
                                            }
                                        }
                                    }
                                }
                            }
                            .onDelete { offsets in
                                let ids = Set(offsets.map { group[$0].id })
                                store.delete(ids: ids)
                            }
                        } header: {
                            HUDLabel("\(category.label) (\(group.count))")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("My Closet (\(store.items.count))")
        .hudList()
        .onChange(of: pickerItem) { _, selected in
            guard let selected else { return }
            Task {
                if let data = try? await selected.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await tagAndAdd(image)
                }
                pickerItem = nil
            }
        }
        .sheet(isPresented: $showCamera) {
            CameraPickerSheet { image in
                showCamera = false
                if let image { Task { await tagAndAdd(image) } }
            }
        }
    }

    private func detailLine(_ item: ClosetItem) -> String {
        let parts = [
            item.colors.joined(separator: "/"),
            item.material,
            "formality \(item.formality)/5",
            item.season,
        ].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }

    private func tagAndAdd(_ image: UIImage) async {
        isTagging = true
        statusMessage = nil
        statusMessage = await viewModel.addClosetItem(from: image)
        isTagging = false
    }

    private func addFromGlasses() async {
        isTagging = true
        statusMessage = nil
        if let image = viewModel.rayBanManager.latestImage {
            statusMessage = await viewModel.addClosetItem(from: image)
        } else if let data = await viewModel.rayBanManager.capturePhoto(), let image = UIImage(data: data) {
            statusMessage = await viewModel.addClosetItem(from: image)
        } else {
            statusMessage = "Glasses camera wasn't ready — try iPhone camera or Photos."
        }
        isTagging = false
    }
}

struct ClosetItemEditView: View {
    @ObservedObject var store: ClosetStore
    @State var item: ClosetItem
    @State private var colorsText: String
    @State private var tagsText: String
    @Environment(\.dismiss) private var dismiss

    init(store: ClosetStore, item: ClosetItem) {
        self.store = store
        _item = State(initialValue: item)
        _colorsText = State(initialValue: item.colors.joined(separator: ", "))
        _tagsText = State(initialValue: item.styleTags.joined(separator: ", "))
    }

    var body: some View {
        Form {
            Section(hud: "Details") {
                LabeledContent("Name") {
                    TextField("Name", text: $item.name).multilineTextAlignment(.trailing)
                }
                Picker("Category", selection: $item.category) {
                    ForEach(ClosetItem.Category.allCases) { Text($0.label).tag($0) }
                }
                LabeledContent("Colors") {
                    TextField("charcoal, cream", text: $colorsText).multilineTextAlignment(.trailing)
                }
                LabeledContent("Material") {
                    TextField("wool, cotton, leather", text: $item.material).multilineTextAlignment(.trailing)
                }
                LabeledContent("Pattern") {
                    TextField("solid, ribbed", text: $item.pattern).multilineTextAlignment(.trailing)
                }
                LabeledContent("Style tags") {
                    TextField("smart casual, vintage", text: $tagsText).multilineTextAlignment(.trailing)
                }
                Stepper("Formality: \(item.formality) / 5", value: $item.formality, in: 1...5)
                LabeledContent("Season") {
                    TextField("all-season, fall/winter", text: $item.season).multilineTextAlignment(.trailing)
                }
            }
            .hudSection()
        }
        .hudList()
        .navigationTitle("Edit item")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Save") {
                    item.colors = colorsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    item.styleTags = tagsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                    store.update(item)
                    dismiss()
                }
                .fontWeight(.semibold)
            }
        }
    }
}

private struct ClosetThumbnail: View {
    let url: URL?
    private let side: CGFloat = 52

    var body: some View {
        Group {
            if let url, let image = UIImage(contentsOfFile: url.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "tshirt").foregroundStyle(Color.hudGold)
            }
        }
        .frame(width: side, height: side)
        .background(Color.hudPanel)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct CameraPickerSheet: UIViewControllerRepresentable {
    let onPicked: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let onPicked: (UIImage?) -> Void
        init(onPicked: @escaping (UIImage?) -> Void) { self.onPicked = onPicked }
        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            onPicked(info[.originalImage] as? UIImage)
        }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onPicked(nil)
        }
    }
}

// MARK: - Risky Brands editor (Upgrade 7, Part A)

struct RiskyBrandsView: View {
    @ObservedObject var store: AuthenticityStore
    @State private var newBrand = ""

    var body: some View {
        List {
            Section(hud: "Add brand") {
                TextField("e.g. Louis Vuitton", text: $newBrand).autocorrectionDisabled()
                Button("Add", systemImage: "plus.circle") {
                    let clean = newBrand.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clean.isEmpty else { return }
                    if !store.riskyBrands.contains(where: { $0.caseInsensitiveCompare(clean) == .orderedSame }) {
                        store.riskyBrands.append(clean)
                    }
                    newBrand = ""
                }
                .disabled(newBrand.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Section {
                ForEach(store.riskyBrands, id: \.self) { brand in
                    Text(brand)
                }
                .onDelete { store.riskyBrands.remove(atOffsets: $0) }
            } header: {
                HUDLabel("High counterfeit risk")
            } footer: {
                Text("Jarvis watches these brands closely and offers the guided close-up red-flag check (\"Hey Jarvis, is this real?\").")
            }
            Section {
                Button("Restore defaults", role: .destructive) { store.resetDefaults() }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Fake-check brands")
        .hudList()
    }
}
