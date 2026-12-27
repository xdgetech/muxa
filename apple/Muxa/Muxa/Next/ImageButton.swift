import MuxaV2
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Where the user picks images from.
enum ImagePick { case photos, files }

/// Picks images for the next message. iOS offers the photo library, files, and
/// the image on the clipboard.
struct ImageButton: View {
    let images: ComposerImages
    @State private var pick: ImagePick?

    var body: some View {
        control
            .disabled(images.sending)
            .picksImages(into: images, $pick)
            .help("Add an image to the message")
            .accessibilityLabel("Add Image")
            .accessibilityIdentifier("image.add")
    }

    @ViewBuilder private var control: some View {
        #if os(macOS)
        Button { pick = .files } label: { symbol }.buttonStyle(.plain)
        #else
        Menu { ImageMenuItems(images: images, pick: $pick) } label: { symbol }
        #endif
    }

    private var symbol: some View {
        Image(systemName: "photo.badge.plus")
            .font(.system(size: 17))
            .foregroundStyle(Palette.textSecondary)
            .frame(minWidth: minTouch, minHeight: minTouch)
            .contentShape(Rectangle())
    }
}

/// The ways to add an image, for a menu; the view around it has `picksImages`.
struct ImageMenuItems: View {
    let images: ComposerImages
    @Binding var pick: ImagePick?

    var body: some View {
        #if os(macOS)
        Button("Add Image…", systemImage: "photo.badge.plus") { pick = .files }.accessibilityIdentifier("image.add.files")
        #else
        Button("Photos", systemImage: "photo.on.rectangle") { pick = .photos }.accessibilityIdentifier("image.add.photos")
        Button("Files…", systemImage: "folder") { pick = .files }.accessibilityIdentifier("image.add.files")
        // Asks what kind the clipboard holds, which shows no paste alert.
        if UIPasteboard.general.hasImages {
            Button("Paste Image", systemImage: "doc.on.clipboard") { paste() }.accessibilityIdentifier("image.add.paste")
        }
        #endif
    }

    #if os(iOS)
    private func paste() {
        let providers = UIPasteboard.general.itemProviders
        images.take { await ImageItems.sources(of: providers) }
    }
    #endif
}

extension View {
    /// Shows the picker of `pick`, and what the user picks goes into `images`.
    func picksImages(into images: ComposerImages, _ pick: Binding<ImagePick?>) -> some View {
        modifier(ImagePickers(images: images, pick: pick))
    }
}

private struct ImagePickers: ViewModifier {
    let images: ComposerImages
    @Binding var pick: ImagePick?
    @State private var photos: [PhotosPickerItem] = []

    func body(content: Content) -> some View {
        content
            .fileImporter(isPresented: shows(.files), allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                switch result {
                case .success(let urls): images.take { urls.map(ImageSource.file) }
                case .failure(let error): images.error = error.localizedDescription
                }
            }
            .photosPicker(isPresented: shows(.photos), selection: $photos, matching: .images)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                images.take { await sources(of: items) }
            }
    }

    private func shows(_ which: ImagePick) -> Binding<Bool> {
        Binding { pick == which } set: { if !$0, pick == which { pick = nil } }
    }

    private func sources(of items: [PhotosPickerItem]) async -> [ImageSource] {
        var sources: [ImageSource] = []
        for item in items {
            // Empty data shows as an image that cannot be read.
            sources.append(.data((try? await item.loadTransferable(type: Data.self)) ?? Data(), name: nil))
        }
        return sources
    }
}
