import Foundation

/// A message's Markdown as a flat list of blocks, for a text view that shows all of it.
/// HTML stays as its source. An image on the host is a block of its own (ADR 0151); one on the web is only
/// its alternative text, so a message never makes the app fetch what it names.
public struct MessageBlock: Equatable, Sendable {
    public struct Span: Equatable, Sendable {
        public var text: String
        public var bold = false
        public var italic = false
        public var code = false
        public var struck = false
        /// Only `http` and `https`: another link shows as a link and opens nothing.
        public var url: URL?
        public var isLink = false
        /// An image on the host; `text` is its alternative text.
        var image: Image?
    }

    public struct Image: Hashable, Sendable {
        public var alt: String
        /// As the message names it, percent-encoded.
        public var path: String

        public init(alt: String, path: String) {
            self.alt = alt
            self.path = path
        }
    }

    public enum Alignment: Equatable, Sendable { case left, center, right }

    public enum Kind: Equatable, Sendable {
        case paragraph([Span])
        case heading(Int, [Span])
        /// Without the line break that ends it.
        case code(String)
        /// The first row is the header. `source` is the table's own Markdown.
        case table(rows: [[[Span]]], columns: [Alignment], source: String)
        case rule
        case image(Image)
    }

    public enum Marker: Equatable, Sendable {
        case bullet
        case number(Int)
    }

    public var kind: Kind
    /// How many lists the block is in.
    public var depth = 0
    /// Only on the first block of a list item.
    public var marker: Marker?
    public var quoted = false
    /// The outermost list the block is in: its items stay together.
    var list: Int?

    /// The line breaks before `next` in copied text: list items follow each other, other blocks have an empty line between.
    public func breaks(before next: MessageBlock) -> Int { list != nil && list == next.list ? 1 : 2 }

    public static func parse(_ markdown: String) -> [MessageBlock] {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible, appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else {
            return [MessageBlock(kind: .paragraph([Span(text: markdown)]))]
        }
        var reader = Reader(lines: markdown.split(separator: "\n", omittingEmptySubsequences: false))
        for run in parsed.runs { reader.read(run, String(parsed[run.range].characters)) }
        return reader.finish()
    }
}

private struct Reader {
    let lines: [Substring]
    private var blocks: [MessageBlock] = []
    private var open: Open?
    private var markedItems: Set<Int> = []

    init(lines: [Substring]) { self.lines = lines }

    /// The block whose runs still come.
    private struct Open {
        var id: Int
        var block: MessageBlock
        var firstLine = Int.max
        var lastLine = 0

        mutating func cover(_ first: Int, _ last: Int) {
            firstLine = min(firstLine, first)
            lastLine = max(lastLine, last)
        }
    }

    mutating func read(_ run: AttributedString.Runs.Run, _ text: String) {
        let parts = run.presentationIntent?.components ?? []
        // A table's cells are one block; anything else is told apart by its innermost part.
        let table = parts.first { if case .table = $0.kind { true } else { false } }
        // An HTML block has no parts, and each is a run of its own.
        let id = table?.identity ?? parts.first?.identity ?? -(blocks.count + 1)
        if open?.id != id || parts.isEmpty {
            close()
            open = Open(id: id, block: start(parts, table: table?.kind))
        }
        if let position = run.markdownSourcePosition { open?.cover(position.startLine, position.endLine) }
        add(text, run, parts)
    }

    mutating func finish() -> [MessageBlock] {
        close()
        return blocks
    }

    private mutating func start(_ parts: [PresentationIntent.IntentType], table: PresentationIntent.Kind?) -> MessageBlock {
        var block = MessageBlock(kind: .paragraph([]))
        if case .table(let columns) = table {
            block.kind = .table(rows: [], columns: columns.map {
                switch $0.alignment {
                case .center: .center
                case .right: .right
                default: .left
                }
            }, source: "")
        }
        // Innermost first.
        for (at, part) in parts.enumerated() {
            switch part.kind {
            case .header(let level): block.kind = .heading(level, [])
            case .codeBlock: block.kind = .code("")
            case .thematicBreak: block.kind = .rule
            case .blockQuote: block.quoted = true
            case .unorderedList, .orderedList:
                block.depth += 1
                block.list = part.identity
            case .listItem(let number) where block.depth == 0 && markedItems.insert(part.identity).inserted:
                if at + 1 < parts.count, case .orderedList = parts[at + 1].kind { block.marker = .number(number) } else { block.marker = .bullet }
            default: break
            }
        }
        return block
    }

    private mutating func add(_ text: String, _ run: AttributedString.Runs.Run, _ parts: [PresentationIntent.IntentType]) {
        guard var block = open?.block else { return }
        let intent = run.inlinePresentationIntent ?? []
        let link = run.link
        let web = link.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
        let image = run.imageURL.flatMap { Self.onHost($0) ? MessageBlock.Image(alt: Self.alt(text), path: $0.relativeString) : nil }
        let span = MessageBlock.Span(
            text: run.imageURL != nil ? Self.alt(text) : parts.isEmpty ? text.trimmingCharacters(in: .newlines) : text,
            bold: intent.contains(.stronglyEmphasized), italic: intent.contains(.emphasized),
            code: intent.contains(.code), struck: intent.contains(.strikethrough), url: web, isLink: link != nil, image: image)
        switch block.kind {
        case .paragraph(let spans): block.kind = .paragraph(spans + [span])
        case .heading(let level, let spans): block.kind = .heading(level, spans + [span])
        case .code(let code): block.kind = .code(code + text)
        case .rule, .image: break
        case .table(var rows, let columns, let source):
            var (row, column) = (0, 0)
            for part in parts {
                if case .tableRow(let n) = part.kind { row = n }
                if case .tableCell(let n) = part.kind { column = n }
            }
            // An empty cell has no run.
            while rows.count <= row { rows.append(Array(repeating: [], count: columns.count)) }
            if column < columns.count { rows[row][column].append(span) }
            block.kind = .table(rows: rows, columns: columns, source: source)
        }
        open?.block = block
    }

    private mutating func close() {
        guard let done = open else { return }
        open = nil
        var block = done.block
        switch block.kind {
        case .code(let code): block.kind = .code(code.hasSuffix("\n") ? String(code.dropLast()) : code)
        case .table(let rows, let columns, _): block.kind = .table(rows: rows, columns: columns, source: source(done))
        default: break
        }
        blocks += Self.withImages(block)
    }

    /// An image in a paragraph comes where it is written, one in a heading or a table after it.
    private static func withImages(_ block: MessageBlock) -> [MessageBlock] {
        var kinds: [MessageBlock.Kind] = []
        switch block.kind {
        case .paragraph(let spans) where spans.contains(where: { $0.image != nil }):
            var text: [MessageBlock.Span] = []
            func close() {
                let trimmed = trim(text)
                if !trimmed.isEmpty { kinds.append(.paragraph(trimmed)) }
                text = []
            }
            for span in spans {
                guard let image = span.image else {
                    text.append(span)
                    continue
                }
                close()
                kinds.append(.image(image))
            }
            close()
        case .heading(_, let spans): kinds = [block.kind] + spans.compactMap(\.image).map(MessageBlock.Kind.image)
        case .table(let rows, _, _): kinds = [block.kind] + rows.joined().joined().compactMap(\.image).map(MessageBlock.Kind.image)
        default: return [block]
        }
        return kinds.enumerated().map { at, kind in
            var part = block
            part.kind = kind
            if at > 0 { part.marker = nil }
            return part
        }
    }

    /// Without the space that was between the text and an image.
    private static func trim(_ spans: [MessageBlock.Span]) -> [MessageBlock.Span] {
        var rest = spans[...]
        while let first = rest.first, first.text.allSatisfy(\.isWhitespace) { rest.removeFirst() }
        while let last = rest.last, last.text.allSatisfy(\.isWhitespace) { rest.removeLast() }
        guard !rest.isEmpty else { return [] }
        rest[rest.startIndex].text = String(rest[rest.startIndex].text.drop(while: \.isWhitespace))
        let end = rest.endIndex - 1
        while rest[end].text.last?.isWhitespace == true { rest[end].text.removeLast() }
        return Array(rest)
    }

    private static func onHost(_ url: URL) -> Bool { url.scheme == nil || url.isFileURL }

    /// Foundation puts an object character where an image has no text.
    private static func alt(_ text: String) -> String { text == "\u{FFFC}" ? "" : text }

    /// The table's lines without the indent or `>` of the list or quote around it.
    private func source(_ table: Open) -> String {
        guard table.firstLine >= 1, table.firstLine <= table.lastLine, table.firstLine <= lines.count else { return "" }
        return lines[(table.firstLine - 1)..<min(table.lastLine, lines.count)]
            .map { String($0.drop { $0 == " " || $0 == "\t" || $0 == ">" }) }.joined(separator: "\n")
    }
}
