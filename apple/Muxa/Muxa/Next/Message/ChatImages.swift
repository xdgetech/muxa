import ImageIO
import MuxaSession
import MuxaV2
import SwiftUI

/// How one message of a Chat gets and opens the images it names (ADR 0151).
struct ChatImageSource {
    /// Of the message: another message may name the same file after it changed.
    let key: String
    let read: @MainActor (_ path: String) async -> Result<ReaderContent, ReaderFolderError>
    let open: @MainActor (OpenedChatImage) -> Void

    @MainActor func known(_ path: String) -> LoadedChatImage? { ChatImageLoader.known(key, path) }

    @MainActor func load(_ path: String) async -> Result<LoadedChatImage, ReaderFolderError> {
        await ChatImageLoader.load(key, path, read: read)
    }
}

/// An image of a Chat, large.
struct OpenedChatImage: Identifiable {
    let id = UUID()
    let title: String
    let file: ReaderFile
}

final class LoadedChatImage: Sendable {
    let data: Data
    /// Smaller than the file: a Chat may show many.
    let preview: CGImage

    init(data: Data, preview: CGImage) {
        self.data = data
        self.preview = preview
    }

    /// Nil when this device cannot decode it.
    static func decode(_ content: ReaderContent) -> LoadedChatImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1400,
        ] as CFDictionary
        guard let data = content.bytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let preview = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return LoadedChatImage(data: data, preview: preview)
    }
}

/// One image at a time goes over the connection, so the terminal and the Chat's
/// text get their turn between two of them.
@MainActor
private enum ChatImageLoader {
    private static let cache: NSCache<NSString, LoadedChatImage> = {
        let cache = NSCache<NSString, LoadedChatImage>()
        cache.totalCostLimit = 96 << 20
        return cache
    }()
    private static var last: Task<Void, Never>?

    static func known(_ key: String, _ path: String) -> LoadedChatImage? { cache.object(forKey: name(key, path)) }

    static func load(_ key: String, _ path: String,
                     read: @escaping @MainActor (String) async -> Result<ReaderContent, ReaderFolderError>) async -> Result<LoadedChatImage, ReaderFolderError> {
        let before = last
        let work = Task { () -> Result<LoadedChatImage, ReaderFolderError> in
            await before?.value
            if let known = known(key, path) { return .success(known) }
            // The row left the screen while it waited.
            if Task.isCancelled { return .failure(ReaderFolderError(message: "Not loaded.")) }
            switch await read(path) {
            case .failure(let why): return .failure(why)
            case .success(let content):
                guard let image = await Task.detached(operation: { LoadedChatImage.decode(content) }).value else {
                    return .failure(ReaderFolderError(message: "This device cannot show the image."))
                }
                cache.setObject(image, forKey: name(key, path), cost: image.data.count + image.preview.bytesPerRow * image.preview.height)
                return .success(image)
            }
        }
        last = Task { _ = await work.value }
        return await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
    }

    private static func name(_ key: String, _ path: String) -> NSString { "\(key)\n\(path)" as NSString }
}

/// An image of a Chat in a box whose height never changes: not when it loads and
/// not when it cannot, so the text the user reads stays where it is.
struct ChatImageCard: View {
    let image: MessageBlock.Image
    let source: ChatImageSource
    @State private var result: Result<LoadedChatImage, ReaderFolderError>?
    @State private var tries = 0

    static let height: CGFloat = 240
    static let maxWidth: CGFloat = 560

    init(image: MessageBlock.Image, source: ChatImageSource) {
        self.image = image
        self.source = source
        _result = State(initialValue: source.known(image.path).map(Result.success))
    }

    var body: some View {
        Button(action: press) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.raised)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Palette.border))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(maxWidth: Self.maxWidth)
        .frame(height: Self.height)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: tries) {
            if case .success = result { return }
            result = nil
            let loaded = await source.load(image.path)
            if !Task.isCancelled { result = loaded }
        }
    }

    private var name: String { image.alt.isEmpty ? fileName : image.alt }

    private var fileName: String { ReaderFile.fileName(image.path.removingPercentEncoding ?? image.path) }

    @ViewBuilder private var content: some View {
        switch result {
        case nil:
            ProgressView().accessibilityLabel("Loading \(name)").accessibilityIdentifier("chat.image.loading")
        case .success(let loaded):
            VStack(spacing: 6) {
                Image(decorative: loaded.preview, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(maxWidth: CGFloat(loaded.preview.width), maxHeight: CGFloat(loaded.preview.height))
                    .frame(maxHeight: .infinity)
                if !image.alt.isEmpty {
                    Text(image.alt).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(1)
                }
            }
            .padding(8)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityHint("Opens the image")
            .accessibilityAddTraits(.isImage)
            .accessibilityIdentifier("chat.image")
        case .failure(let why):
            VStack(spacing: 6) {
                Image(systemName: "photo.badge.exclamationmark").font(.system(size: 22)).foregroundStyle(Palette.textTertiary)
                    .accessibilityHidden(true)
                Text(name).font(.system(size: 14)).foregroundStyle(Palette.text).lineLimit(3)
                Text(why.message).font(.system(size: 12)).foregroundStyle(Palette.textSecondary).lineLimit(4)
            }
            .multilineTextAlignment(.center)
            .padding(12)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Tries again")
            .accessibilityIdentifier("chat.image.error")
        }
    }

    private func press() {
        switch result {
        case nil: break
        case .success(let loaded): source.open(OpenedChatImage(title: name, file: ReaderFile(name: fileName, data: loaded.data)))
        case .failure: tries += 1
        }
    }
}

/// The images of a tool's result. A generated one shows; those the agent only
/// opened to look at stay folded, so they do not fill the Chat.
struct ToolImages: View {
    let images: [ChatImage]
    let source: ChatImageSource
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(images.filter { $0.made == true }.compactMap(\.path).enumerated()), id: \.offset) { _, path in card(path, "Generated image") }
            if !seen.isEmpty {
                Button { open.toggle() } label: {
                    Label(seen.count == 1 ? "1 image opened" : "\(seen.count) images opened", systemImage: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.textSecondary)
                        #if os(iOS)
                        .frame(minHeight: minTouch)
                        #else
                        .frame(minHeight: 24)
                        #endif
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(open ? "Expanded" : "Collapsed")
                .accessibilityIdentifier("chat.tool.images")
                if open {
                    ForEach(Array(seen.compactMap(\.path).enumerated()), id: \.offset) { _, path in card(path, "") }
                    if unknown > 0 {
                        Text(unknown == 1 ? "1 image is not shown: the agent's record does not say which file it is."
                             : "\(unknown) images are not shown: the agent's record does not say which files they are.")
                            .font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("chat.tool.images.unknown")
                    }
                }
            }
        }
    }

    private var seen: [ChatImage] { images.filter { $0.made != true } }
    private var unknown: Int { seen.filter { $0.path == nil }.count }

    private func card(_ path: String, _ alt: String) -> some View {
        ChatImageCard(image: MessageBlock.Image(alt: alt, path: path), source: source)
    }
}

/// An image of a Chat, as large as the window or the screen; two fingers make it larger.
struct ChatImageViewer: View {
    @Environment(\.dismiss) private var dismiss
    let opened: OpenedChatImage
    @State private var export: ReaderExport?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button("Done") { dismiss() }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.accent)
                    .frame(minHeight: minTouch)
                    .accessibilityIdentifier("chat.viewer.close")
                Spacer(minLength: 4)
                Text(opened.title).font(.headline).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("chat.viewer.title")
                Spacer(minLength: 4)
                if let export { ReaderFileActions(export: export) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            Divider()
            picture.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.ground)
        #if os(macOS)
        .opened(in: .sheet) { dismiss() }
        #endif
        .task {
            let file = opened.file
            export = try? await Task.detached { ReaderExport(file: file, copy: try file.writeCopy()) }.value
        }
        .onDisappear { if let export { ReaderFile.removeCopy(export.copy) } }
    }

    @ViewBuilder private var picture: some View {
        #if os(iOS)
        ZoomedImage(data: opened.file.data, label: opened.title)
        #else
        if let image = Image(data: opened.file.data) {
            image.resizable().scaledToFit().padding(12).readerFileDrag(export)
                .accessibilityLabel(opened.title)
                .accessibilityIdentifier("chat.viewer.image")
        }
        #endif
    }
}

#if os(iOS)
/// Fits at first; a pinch or a double tap makes it larger.
private struct ZoomedImage: UIViewRepresentable {
    let data: Data
    let label: String

    func makeUIView(context: Context) -> Scroller { Scroller(UIImage(data: data), label) }
    func updateUIView(_ view: Scroller, context: Context) {}

    final class Scroller: UIScrollView, UIScrollViewDelegate {
        private let picture: UIImageView
        private static let doubleTapZoom: CGFloat = 3

        init(_ image: UIImage?, _ label: String) {
            picture = UIImageView(image: image)
            super.init(frame: .zero)
            picture.contentMode = .scaleAspectFit
            picture.isAccessibilityElement = true
            picture.accessibilityTraits = .image
            picture.accessibilityLabel = label
            picture.accessibilityIdentifier = "chat.viewer.image"
            addSubview(picture)
            delegate = self
            maximumZoomScale = 8
            let twice = UITapGestureRecognizer(target: self, action: #selector(tappedTwice))
            twice.numberOfTapsRequired = 2
            addGestureRecognizer(twice)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not from a nib") }

        private var fitted: CGSize = .zero

        override func layoutSubviews() {
            super.layoutSubviews()
            // Also after a rotation; a zoom keeps the size of the view.
            guard bounds.size != fitted else { return }
            fitted = bounds.size
            zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        @objc private func tappedTwice(_ tap: UITapGestureRecognizer) {
            guard zoomScale == 1 else { return setZoomScale(1, animated: true) }
            let at = tap.location(in: picture)
            let size = CGSize(width: bounds.width / Self.doubleTapZoom, height: bounds.height / Self.doubleTapZoom)
            zoom(to: CGRect(x: at.x - size.width / 2, y: at.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}
#endif
