import MuxaV2
import SwiftUI

/// One output of a Thread, large, with the Thread's buttons under it, so the user
/// decides while they look (ADR 0132).
struct OutputViewer: View {
    @Environment(NextModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let thread: WorkThread
    let files: [ThreadOutput]
    @Binding var draft: String
    let images: ComposerImages
    let wide: Bool
    let pickedCard: ThreadTopic
    @State private var at: Int
    /// With the file it is of: the view shows a new file before its content is read.
    @State private var read: (file: String, content: Result<ReaderContent, ReaderFolderError>)?
    @State private var exported: (file: String, export: ReaderExport)?

    init(thread: WorkThread, files: [ThreadOutput], first: ThreadOutput, draft: Binding<String>, images: ComposerImages, wide: Bool, pickedCard: ThreadTopic) {
        self.thread = thread
        self.files = files
        _draft = draft
        self.images = images
        self.wide = wide
        self.pickedCard = pickedCard
        _at = State(initialValue: files.firstIndex(of: first) ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            shown
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #if os(iOS)
                .simultaneousGesture(file.kind == .image ? swipe : nil)
                #else
                // A click on an image takes the keyboard from the field.
                .focusable()
                .focusEffectDisabled()
                #endif
            if let now = model.thread(thread.id) {
                ThreadDock(thread: now, card: card(in: now), draft: $draft, images: images, wide: wide) { dismiss() }
            }
        }
        .background(Palette.ground)
        .arrowSteps(step)
        #if os(macOS)
        .background(OpensWithoutField())
        .frame(minWidth: 760, idealWidth: 900, minHeight: 560, idealHeight: 760)
        #endif
        .task(id: file.id) { await load() }
        .onDisappear { setExport(nil) }
    }

    private var file: ThreadOutput { files[at] }
    private var content: Result<ReaderContent, ReaderFolderError>? { read?.file == file.id ? read?.content : nil }
    private var export: ReaderExport? { exported?.file == file.id ? exported?.export : nil }

    /// The file's own Task when it waits: Approve must be about what is on screen.
    private func card(in thread: WorkThread) -> ThreadTopic {
        let cards = model.cards(of: thread)
        return cards.first { model.agentID(of: $0) == file.terminal } ?? cards.first { $0.id == pickedCard.id } ?? cards[0]
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button("Done") { dismiss() }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.accent)
                .frame(minHeight: minTouch)
                .accessibilityIdentifier("output.close")
            Spacer(minLength: 4)
            VStack(spacing: 2) {
                Text(file.name).font(.headline).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("output.title")
                Text(["\(at + 1) of \(files.count)", thread.tasks.first { $0.terminal == file.terminal }?.title]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary).lineLimit(1)
                    .accessibilityIdentifier("output.position")
            }
            Spacer(minLength: 4)
            Button("Previous Output", systemImage: "chevron.left") { step(-1) }
                .disabled(at == 0)
                .accessibilityIdentifier("output.previous")
            Button("Next Output", systemImage: "chevron.right") { step(1) }
                .disabled(at + 1 >= files.count)
                .accessibilityIdentifier("output.next")
            if let export { ReaderFileActions(export: export) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    @ViewBuilder private var shown: some View {
        switch content {
        case nil: ProgressView()
        case .failure(let e):
            ContentUnavailableView("Cannot open the file", systemImage: "doc.questionmark", description: Text(e.message))
                .accessibilityIdentifier("output.error")
        case .success(let c):
            switch file.kind {
            case .image:
                if let image = c.bytes.flatMap(Image.init(data:)) {
                    image.resizable().scaledToFit().padding(12).readerFileDrag(export)
                        .accessibilityLabel(file.name)
                        .accessibilityIdentifier("output.image")
                } else {
                    ContentUnavailableView("Not an image", systemImage: "photo")
                }
            case .html: HtmlWebView(text: c.text ?? "", path: c.path)
            case .markdown: page(c.text ?? "", c.path)
            case .text:
                if let text = c.text {
                    page(Self.fenced(text), c.path)
                } else {
                    ContentUnavailableView("A binary file", systemImage: "doc")
                }
            }
        }
    }

    private func page(_ text: String, _ path: String) -> some View {
        ReaderWebView(text: text, path: path, kind: .markdown) { href, _ in
            if let url = URL(string: href), ["http", "https"].contains(url.scheme?.lowercased()) { openURL(url) }
        }
    }

    @Environment(\.openURL) private var openURL

    /// The text as one code block, whatever backticks it has itself.
    static func fenced(_ text: String) -> String {
        var longest = 2, run = 0
        for c in text {
            run = c == "`" ? run + 1 : 0
            longest = max(longest, run)
        }
        let fence = String(repeating: "`", count: longest + 1)
        return "\(fence)\n\(text)\n\(fence)"
    }

    private func step(_ by: Int) {
        if files.indices.contains(at + by) { at += by }
    }

    #if os(iOS)
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 40).onEnded { drag in
            let (dx, dy) = (drag.translation.width, drag.translation.height)
            if abs(dx) > abs(dy) * 2 { step(dx < 0 ? 1 : -1) }
        }
    }
    #endif

    private func load() async {
        setExport(nil)
        let file = file
        let answer = await model.threadOutput(thread.id, terminal: file.terminal, path: file.path)
        guard !Task.isCancelled else { return }
        read = (file.id, answer)
        guard let c = try? answer.get() else { return }
        // An image's base64 decodes off the main thread. Without a copy Share stays hidden.
        let next = try? await Task.detached { () throws -> ReaderExport? in
            guard let f = ReaderFile(kind: file.kind == .image ? .images : .docs, content: c) else { return nil }
            return ReaderExport(file: f, copy: try f.writeCopy())
        }.value
        if Task.isCancelled {
            if let next { ReaderFile.removeCopy(next.copy) }
        } else {
            setExport(next.map { (file.id, $0) })
        }
    }

    private func setExport(_ next: (file: String, export: ReaderExport)?) {
        if let old = exported { ReaderFile.removeCopy(old.export.copy) }
        exported = next
    }
}

#if os(macOS)
/// Takes the keyboard of a new sheet. The Mac would give it to the first field,
/// and the arrow keys with it.
private struct OpensWithoutField: NSViewRepresentable {
    func makeNSView(context: Context) -> Holder { Holder() }
    func updateNSView(_ view: Holder, context: Context) {}

    final class Holder: NSView {
        override var acceptsFirstResponder: Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.initialFirstResponder = self
        }
    }
}
#endif
