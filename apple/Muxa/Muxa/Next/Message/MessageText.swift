import MuxaSession
import SwiftUI

/// What the menus of a message offer besides Copy.
struct MessageActions {
    var copyMessage: () -> Void
    var selectText: () -> Void
    var copyChat: () -> Void
    let images: ChatImageSource
}

/// A message, all of it in one text view: a selection runs through its
/// paragraphs, lists, code and, on the Mac, tables. Web links open in the
/// browser; other links do nothing. An image on the host shows where it is written (ADR 0151).
struct MessageText: View {
    enum Content: Hashable {
        case markdown(String)
        case plain(String)
        case small(String)
        /// A tool's line and result, in a small monospaced font.
        case console(String, size: CGFloat, lines: Int)
    }

    let content: Content
    var color: Color = Palette.text
    let actions: MessageActions
    let identifier: String
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let ink = MessageInk.body(color)
        #if canImport(UIKit)
        if case .markdown(let text) = content {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(MessageCache.parts(text).enumerated()), id: \.offset) { _, part in
                    switch part {
                    case .text(let blocks): MessageTextView(shown: Shown(content: .blocks(blocks), ink: ink), fills: true, actions: actions, identifier: identifier)
                    // A cell copies as a whole.
                    case .table(let source): MarkdownText(text: source)
                    }
                }
            }
        } else {
            one(ink)
        }
        #else
        one(ink)
        #endif
    }

    private func one(_ ink: MessageInk) -> some View {
        MessageTextView(shown: Shown(content: .whole(content), ink: ink), fills: fills, actions: actions, identifier: identifier)
    }

    private var fills: Bool { if case .plain = content { false } else { true } }

    /// The part of a message a text view shows. Equal ones need no work.
    struct Shown: Hashable {
        enum Part: Hashable {
            case whole(Content)
            case blocks(MessageBlocks)
        }

        let content: Part
        let ink: MessageInk

        var lines: Int { if case .whole(.console(_, _, let lines)) = content { lines } else { 0 } }

        @MainActor var text: NSAttributedString {
            switch content {
            case .blocks(let blocks): MessageCache.written(self) { MessageWriter.write(blocks.all, ink) }
            case .whole(.markdown(let text)): MessageCache.written(self) { MessageWriter.write(MessageBlock.parse(text), ink) }
            case .whole(.plain(let text)): .message(plain: text, font: .systemFont(ofSize: ink.size), color: ink.text)
            case .whole(.small(let text)): .message(plain: text, font: .preferredFont(forTextStyle: .caption1), color: ink.text)
            case .whole(.console(let text, let size, _)):
                .message(plain: text, font: .monospacedSystemFont(ofSize: size, weight: .regular), color: ink.text)
            }
        }
    }
}

/// The blocks of a message between two tables, told apart by their source text.
struct MessageBlocks: Hashable {
    let all: [MessageBlock]
    let source: String
    let part: Int

    static func == (a: Self, b: Self) -> Bool { a.part == b.part && a.source == b.source }

    func hash(into hasher: inout Hasher) {
        hasher.combine(part)
        hasher.combine(source)
    }
}

/// A row is made again each time it scrolls into view, so what it shows is kept.
@MainActor
private enum MessageCache {
    enum Part {
        case text(MessageBlocks)
        case table(String)
    }

    private final class Box<Value>: NSObject {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private final class Key: NSObject {
        let shown: MessageText.Shown
        init(_ shown: MessageText.Shown) { self.shown = shown }
        override var hash: Int { shown.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.shown == shown }
    }

    private static let texts: NSCache<Key, NSAttributedString> = {
        let cache = NSCache<Key, NSAttributedString>()
        cache.countLimit = 200
        return cache
    }()

    private static let split: NSCache<NSString, Box<[Part]>> = {
        let cache = NSCache<NSString, Box<[Part]>>()
        cache.countLimit = 200
        return cache
    }()

    static func written(_ shown: MessageText.Shown, _ write: () -> NSAttributedString) -> NSAttributedString {
        let key = Key(shown)
        if let known = texts.object(forKey: key) { return known }
        let text = write()
        texts.setObject(text, forKey: key)
        return text
    }

    static func parts(_ markdown: String) -> [Part] {
        if let known = split.object(forKey: markdown as NSString) { return known.value }
        var parts: [Part] = []
        var between: [MessageBlock] = []
        func close() {
            if !between.isEmpty { parts.append(.text(MessageBlocks(all: between, source: markdown, part: parts.count))) }
            between = []
        }
        for block in MessageBlock.parse(markdown) {
            guard case .table(_, _, let source) = block.kind else {
                between.append(block)
                continue
            }
            close()
            parts.append(.table(source))
        }
        close()
        split.setObject(Box(parts), forKey: markdown as NSString)
        return parts
    }
}
