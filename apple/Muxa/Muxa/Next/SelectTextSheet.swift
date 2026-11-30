import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Text that MarkdownUI shows as one SwiftUI `Text` per block, in a system
/// text view: on iOS a `Text` copies only as a whole, and on the Mac a
/// selection stops at each paragraph. Here any range selects and copies.
struct SelectTextSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let text: String

    var body: some View {
        NavigationStack {
            SelectableText(text: NSAttributedString.selectable(markdown: text))
                .background(Palette.ground)
                .navigationTitle(title)
                .inlineTitle()
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 360)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }.accessibilityIdentifier("select.done")
                    }
                }
        }
    }
}

/// What a Select Text sheet shows: its title and the Markdown to select from.
struct SelectableNote: Identifiable {
    let title: String
    let text: String
    var id: String { title + text }
}

extension SelectableText {
    static let id = "select.text"
}

#if canImport(UIKit)
private struct SelectableText: UIViewRepresentable {
    let text: NSAttributedString

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        view.dataDetectorTypes = []
        view.accessibilityIdentifier = SelectableText.id
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        view.attributedText = text
    }
}
#else
private struct SelectableText: NSViewRepresentable {
    let text: NSAttributedString

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isSelectable = true
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: 12, height: 16)
            view.setAccessibilityIdentifier(SelectableText.id)
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? NSTextView)?.textStorage?.setAttributedString(text)
    }
}
#endif

extension NSAttributedString {
    #if canImport(UIKit)
    private typealias PlatformFont = UIFont
    private typealias PlatformColor = UIColor
    #else
    private typealias PlatformFont = NSFont
    private typealias PlatformColor = NSColor
    #endif

    /// The Markdown with its line breaks kept and its inline styles (bold,
    /// italic, code) shown, so a copied range has no `**` or backticks.
    /// Block syntax (`#`, `- `) stays as written. Links are not live: the
    /// sheet is for selecting.
    static func selectable(markdown: String) -> NSAttributedString {
        let size = PlatformFont.systemFontSize + 2
        let color = PlatformColor(Palette.text)
        let parsed = (try? AttributedString(
            markdown: markdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        )) ?? AttributedString(markdown)
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            let intent = run.inlinePresentationIntent ?? []
            result.append(NSAttributedString(
                string: String(parsed[run.range].characters),
                attributes: [.font: font(intent, size: size), .foregroundColor: color]
            ))
        }
        return result
    }

    private static func font(_ intent: InlinePresentationIntent, size: CGFloat) -> PlatformFont {
        if intent.contains(.code) { return .monospacedSystemFont(ofSize: size * 0.9, weight: .regular) }
        let base = PlatformFont.systemFont(ofSize: size, weight: intent.contains(.stronglyEmphasized) ? .semibold : .regular)
        guard intent.contains(.emphasized) else { return base }
        #if canImport(UIKit)
        return base.fontDescriptor.withSymbolicTraits(.traitItalic).map { UIFont(descriptor: $0, size: size) } ?? base
        #else
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        #endif
    }
}

/// Copy and Select Text for a note: Copy takes the whole note as written.
struct NoteCopyButtons: View {
    let title: String
    let note: String
    @State private var selecting: SelectableNote?

    var body: some View {
        HStack(spacing: 0) {
            Button("Select Text", systemImage: "character.cursor.ibeam") {
                selecting = SelectableNote(title: title, text: note)
            }
            .help("Select part of the note")
            .accessibilityIdentifier("detail.note.select")
            Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(note) }
                .help("Copy the note")
                .accessibilityIdentifier("detail.note.copy")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(BareIconStyle(color: Palette.textSecondary))
        .sheet(item: $selecting) { SelectTextSheet(title: $0.title, text: $0.text) }
    }
}
