import MuxaV2
import SwiftUI

/// The files of the Task behind an item: what the agent named and what
/// changed. A file opens in the Reader over the Inbox, so the user reviews
/// without Focus (ADR 0122).
struct ItemFiles: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem
    @State private var files: [PreviewFile] = []
    @State private var shown: Shown?

    /// Rows before All Files takes over.
    private static let limit = 6

    private struct Shown: Identifiable {
        var terminal: MuxaV2.Terminal
        var target: ReaderTarget?
        var id: String { "\(terminal.id)/\(target?.path ?? "")" }
    }

    var body: some View {
        if let terminal {
            // A stack, not a Group: an empty Group never runs its task.
            VStack(spacing: 0) {
                if !files.isEmpty { card(terminal) }
            }
            // The list is read again when the agent's turn ends or its review changes.
            .task(id: [terminal.id, terminal.status?.state, item.note]) { await load() }
            .sheet(item: $shown) { ItemReader(terminal: $0.terminal, start: $0.target) }
        }
    }

    private var terminal: MuxaV2.Terminal? {
        guard let id = item.terminal else { return nil }
        return model.terminals.first { $0.id == id && $0.taskDir != nil }
    }

    private func card(_ terminal: MuxaV2.Terminal) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Files").font(.system(size: 13)).foregroundStyle(Palette.textSecondary)
                Spacer()
                Button(files.count > Self.limit ? "All \(files.count) Files" : "All Files") {
                    shown = Shown(terminal: terminal, target: nil)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.accent)
                .font(.system(size: 13))
                .accessibilityIdentifier("detail.files.all")
            }
            ForEach(files.prefix(Self.limit)) { file in
                Button { shown = Shown(terminal: terminal, target: ReaderTarget(kind: file.kind, path: file.entry.path, scope: file.scope)) } label: {
                    row(file)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("detail.file.\(file.entry.path)")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(radius: 12, border: true)
    }

    private func row(_ file: PreviewFile) -> some View {
        HStack(spacing: 8) {
            Image(systemName: file.kind == .images ? "photo" : file.kind == .docs ? "doc.text" : "plus.forwardslash.minus")
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 18)
            Text(file.entry.path).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            if let added = file.entry.added, let removed = file.entry.removed {
                Text("+\(added) −\(removed)").font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            Image(systemName: "chevron.forward").font(.caption).foregroundStyle(Palette.textTertiary)
        }
        .foregroundStyle(Palette.text)
        .frame(minHeight: 36)
        .contentShape(Rectangle())
    }

    private func load() async {
        guard let id = terminal?.id else { return files = [] }
        let docs = await model.readerList(id, kind: .docs)
        // Outside a repo the server refuses to list changes.
        let changes = docs?.root == nil ? nil : await model.readerList(id, kind: .changes)
        let images = await model.readerList(id, kind: .images)
        guard !Task.isCancelled else { return }
        files = PreviewFile.pick(named: item.files ?? [], docs: docs, changes: changes, images: images)
    }
}

/// The Reader over the Inbox, or in the place of a Thread's page.
struct ItemReader: View {
    @Environment(\.dismiss) private var dismiss
    let terminal: MuxaV2.Terminal
    var start: ReaderTarget?
    var kind: ReaderKind = .docs
    var place = OpenedPlace.sheet
    /// Nil closes the sheet it is in.
    var close: (() -> Void)?

    var body: some View {
        #if os(macOS)
        // Its own bar, as an open output has: a sheet's toolbar adds a second one at the bottom.
        VStack(spacing: 0) {
            header
            Divider()
            panel
        }
        .background(Palette.ground)
        .opened(in: place, close: leave)
        #else
        NavigationStack {
            panel
                .navigationTitle(terminal.title)
                .inlineTitle()
                .toolbar { ToolbarItem(placement: .confirmationAction) { done } }
        }
        #endif
    }

    private var panel: some View {
        ReaderPanel(terminal: terminal, start: start, kind: kind).background(Palette.ground)
    }

    private var done: some View {
        Button("Done", action: leave).accessibilityIdentifier("detail.reader.done")
    }

    private func leave() { if let close { close() } else { dismiss() } }

    #if os(macOS)
    /// Return closes the sheet. On the page it belongs to the message field of Chat.
    private var closesOnReturn: Bool { if case .sheet = place { true } else { false } }

    private var header: some View {
        Text(terminal.title).font(.headline).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 60)
            .frame(maxWidth: .infinity, minHeight: minTouch)
            .overlay(alignment: .leading) {
                done.buttonStyle(.plain).foregroundStyle(Palette.accent).keyboardShortcut(closesOnReturn ? .defaultAction : nil)
            }
            .overlay(alignment: .trailing) { FillButton(place: place).buttonStyle(.borderless) }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
    }
    #endif
}
