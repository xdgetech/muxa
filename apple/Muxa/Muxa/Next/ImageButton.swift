import MuxaV2
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Picks images for the next message. iOS offers the photo library, files, and
/// the image on the clipboard.
struct ImageButton: View {
    let images: ComposerImages
    @State private var pickingFile = false
    @State private var pickingPhoto = false
    @State private var photos: [PhotosPickerItem] = []

    var body: some View {
        control
            .disabled(images.sending)
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): images.take { urls.map(ImageSource.file) }
                case .failure(let error): images.error = error.localizedDescription
                }
            }
            .photosPicker(isPresented: $pickingPhoto, selection: $photos, matching: .images)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                images.take { await sources(of: items) }
            }
            .help("Add an image to the message")
            .accessibilityLabel("Add Image")
            .accessibilityIdentifier("image.add")
    }

    @ViewBuilder private var control: some View {
        #if os(macOS)
        Button { pickingFile = true } label: { symbol }.buttonStyle(.plain)
        #else
        Menu {
            Button("Photos", systemImage: "photo.on.rectangle") { pickingPhoto = true }.accessibilityIdentifier("image.add.photos")
            Button("Files…", systemImage: "folder") { pickingFile = true }.accessibilityIdentifier("image.add.files")
            // Asks what kind the clipboard holds, which shows no paste alert.
            if UIPasteboard.general.hasImages {
                Button("Paste Image", systemImage: "doc.on.clipboard") { paste() }.accessibilityIdentifier("image.add.paste")
            }
        } label: { symbol }
        #endif
    }

    private var symbol: some View {
        Image(systemName: "photo.badge.plus")
            .font(.system(size: 17))
            .foregroundStyle(Palette.textSecondary)
            .frame(minWidth: minTouch, minHeight: minTouch)
            .contentShape(Rectangle())
    }

    private func sources(of items: [PhotosPickerItem]) async -> [ImageSource] {
        var sources: [ImageSource] = []
        for item in items {
            // Empty data shows as an image that cannot be read.
            sources.append(.data((try? await item.loadTransferable(type: Data.self)) ?? Data(), name: nil))
        }
        return sources
    }

    #if os(iOS)
    private func paste() {
        let providers = UIPasteboard.general.itemProviders
        images.take { await ImageItems.sources(of: providers) }
    }
    #endif
}
