import MuxaV2
import SwiftUI

/// A file or link that a review in the Thread named.
struct ThreadOutput: Identifiable, Equatable {
    var terminal: String
    /// Unix seconds of the review.
    var at: Int64
    var path: String

    /// A newer review may name the same file with new content.
    var id: String { "\(terminal)/\(at)/\(path)" }
    var name: String { (path as NSString).lastPathComponent }
    var kind: OutputKind { OutputKind(path: path) }
}

/// What the Thread's Tasks made, as tiles (ADR 0132): the files and links their
/// last reviews named, and the changes. A file opens large, with the page's
/// buttons under it.
struct ThreadOutputs: View {
    @Environment(NextModel.self) private var model
    @Environment(\.openURL) private var openURL
    let thread: WorkThread
    let card: ThreadTopic
    let record: ThreadRecord?
    @Binding var draft: String
    let images: ComposerImages
    let wide: Bool
    @State private var changes: ReaderList?
    @State private var shown: ThreadOutput?
    @State private var reader: Reader?
    @State private var download = OutputDownload()

    private struct Reader: Identifiable {
        var terminal: MuxaV2.Terminal
        var kind: ReaderKind
        var id: String { "\(terminal.id)/\(kind.rawValue)" }
    }

    var body: some View {
        // A stack, not a Group: an empty Group never runs its task.
        VStack(alignment: .leading, spacing: 10) {
            if !files.isEmpty || !links.isEmpty || place != nil {
                HStack(spacing: 14) {
                    Text("Outputs").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                    Spacer()
                    if !files.isEmpty {
                        OutputDownloadButton(download: download) { startDownload() }
                    }
                    if let place {
                        Button("All Files") { reader = Reader(terminal: place, kind: .docs) }
                            .buttonStyle(.plain)
                            .foregroundStyle(Palette.accent)
                            .font(.system(size: 13))
                            .accessibilityIdentifier("thread.files.all")
                    }
                }
                OutputDownloadResult(download: download)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 104, maximum: 180), spacing: 10)], alignment: .leading, spacing: 10) {
                    ForEach(files) { f in
                        tile(f.name, detail: f.kind.title, id: "thread.output.\(f.path)") { shown = f } preview: { OutputPreview(thread: thread.id, output: f) }
                    }
                    ForEach(Array(links.enumerated()), id: \.offset) { n, link in
                        tile(link.title ?? link.url, detail: "Link", id: "thread.link.\(n)") {
                            if let url = URL(string: link.url), ["http", "https"].contains(url.scheme?.lowercased()) { openURL(url) }
                        } preview: { OutputSymbol(name: "link") }
                    }
                    if let place, let changed, !changed.isEmpty {
                        tile(changed.count == 1 ? "1 changed file" : "\(changed.count) changed files", detail: sum(changed), id: "thread.changes") {
                            reader = Reader(terminal: place, kind: .changes)
                        } preview: { OutputSymbol(name: "plus.forwardslash.minus") }
                    }
                }
            }
        }
        .task(id: [place?.id, place?.status?.state, "\(record?.log.count ?? 0)"]) { await loadChanges() }
        .sheet(item: $shown) { first in
            OutputViewer(thread: thread, files: files.contains(first) ? files : [first], first: first, draft: $draft, images: images, wide: wide, pickedCard: card)
        }
        .sheet(item: $reader) { ItemReader(terminal: $0.terminal, kind: $0.kind) }
    }

    private func startDownload() {
        let (model, id) = (model, thread.id)
        let zip = OutputZip(title: thread.title, tasks: thread.tasks, outputs: record?.newestOutputs ?? [])
        download.start(zip) { try await model.threadOutput(id, terminal: $0.terminal, path: $0.path).get() }
    }

    private var files: [ThreadOutput] {
        (record?.newestOutputs ?? []).flatMap { o in (o.files ?? []).map { ThreadOutput(terminal: o.terminal, at: o.at, path: $0) } }
    }

    private var links: [ItemLink] { (record?.newestOutputs ?? []).flatMap { $0.links ?? [] } }

    /// The working place of the picked card's Task, or of the newest Task that has one.
    private var place: MuxaV2.Terminal? {
        let ids = [model.agentID(of: card)].compactMap { $0 } + thread.tasks.reversed().map(\.terminal)
        return ids.lazy.compactMap { id in model.terminals.first { $0.id == id && $0.taskDir != nil } }.first
    }

    /// Uncommitted, then the branch's; one row per file.
    private var changed: [ReaderEntry]? {
        guard let changes else { return nil }
        var seen: Set<String> = []
        return (changes.entries + (changes.branch?.entries ?? [])).filter { seen.insert($0.path).inserted }
    }

    private func sum(_ entries: [ReaderEntry]) -> String {
        "+\(entries.compactMap(\.added).reduce(0, +)) −\(entries.compactMap(\.removed).reduce(0, +))"
    }

    private func loadChanges() async {
        guard let id = place?.id else { return changes = nil }
        let list = await model.changesList(id)
        if !Task.isCancelled { changes = list }
    }

    private func tile(_ name: String, detail: String, id: String, open: @escaping () -> Void, @ViewBuilder preview: () -> some View) -> some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 0) {
                preview().frame(maxWidth: .infinity).frame(height: 76).clipped()
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 13)).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
                    Text(detail).font(.system(size: 12)).foregroundStyle(Palette.textSecondary)
                }
                .padding(8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .card(radius: 10, border: true)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier(id)
    }
}

extension OutputKind {
    var title: String {
        switch self {
        case .image: "Image"
        case .html: "HTML"
        case .markdown: "Markdown"
        case .text: "File"
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .html: "globe"
        case .markdown: "doc.richtext"
        case .text: "doc.text"
        }
    }
}

private struct OutputSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 24))
            .foregroundStyle(Palette.textSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.raised)
    }
}

/// An image shows itself; another file shows its type.
private struct OutputPreview: View {
    @Environment(NextModel.self) private var model
    let thread: String
    let output: ThreadOutput
    @State private var image: Image?

    var body: some View {
        ZStack {
            if let image { image.resizable().scaledToFill() } else { OutputSymbol(name: output.kind.symbol) }
        }
        .task(id: output.id) {
            guard output.kind == .image else { return }
            let read = await model.threadOutput(thread, terminal: output.terminal, path: output.path)
            image = (try? read.get())?.bytes.flatMap(Image.init(data:))
        }
    }
}
