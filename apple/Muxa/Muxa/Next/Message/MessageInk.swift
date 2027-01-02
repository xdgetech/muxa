import MuxaSession
import SwiftUI
#if canImport(UIKit)
import UIKit

typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
#else
import AppKit

typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
#endif

/// The colors and the size of a message's text, read from the theme while a view draws.
struct MessageInk: Hashable {
    var size: CGFloat
    var text: Color
    var secondary = Palette.textSecondary
    var link = Palette.accent
    var inlineCode = Palette.raised
    var code = Palette.terminalText
    var codeBack = Palette.terminal
    var border = Palette.border
    var stripe = Palette.surface

    @MainActor
    static func body(_ color: Color = Palette.text) -> MessageInk {
        #if canImport(UIKit)
        MessageInk(size: PlatformFont.preferredFont(forTextStyle: .body).pointSize, text: color)
        #else
        MessageInk(size: PlatformFont.systemFontSize, text: color)
        #endif
    }
}

extension NSAttributedString.Key {
    /// What a run becomes when it is copied: a bullet, a cell's end and the space between blocks are not the shown characters.
    static let messageCopy = NSAttributedString.Key("muxa.message.copy")
    static let messageCode = NSAttributedString.Key("muxa.message.code")
    /// The color of the bar beside a quote.
    static let messageQuote = NSAttributedString.Key("muxa.message.quote")
    static let messageImage = NSAttributedString.Key("muxa.message.image")
    /// The color of a line across the message.
    static let messageRule = NSAttributedString.Key("muxa.message.rule")
}

/// The room an image has in a message. The text view puts the image itself over it.
final class MessageImage: NSObject {
    let image: MessageBlock.Image
    let indent: CGFloat
    /// Tells the same image twice in a row apart.
    private let at: Int

    init(_ image: MessageBlock.Image, indent: CGFloat, at: Int) {
        self.image = image
        self.indent = indent
        self.at = at
    }

    override var hash: Int { image.hashValue ^ at }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MessageImage else { return false }
        return image == other.image && indent == other.indent && at == other.at
    }
}

/// A code block of a message. Equal boxes are the same block of a reply that grew.
final class MessageCode: NSObject {
    let code: String
    let indent: CGFloat
    let back: PlatformColor
    let border: PlatformColor

    init(code: String, indent: CGFloat, back: PlatformColor, border: PlatformColor) {
        self.code = code
        self.indent = indent
        self.back = back
        self.border = border
    }

    override var hash: Int { code.hashValue }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MessageCode else { return false }
        return code == other.code && indent == other.indent && back == other.back && border == other.border
    }

    static let padding: CGFloat = 10
    /// A phone and a tablet have no pointer to show the copy button with, so it has a strip of its own above the code.
    #if canImport(UIKit)
    static let top: CGFloat = 32
    #else
    static let top = padding
    #endif
}

extension NSAttributedString {
    /// The text of a range as it is pasted elsewhere: Markdown's lists, cells apart by tabs, and no trailing line breaks.
    func messageCopy(in range: NSRange) -> String {
        var copied = ""
        enumerateAttribute(.messageCopy, in: range) { value, part, _ in
            copied += (value as? String) ?? attributedSubstring(from: part).string
        }
        // A drag to the end of a line takes its line break too.
        return String(copied.reversed().drop { $0.isNewline }.reversed())
    }

    static func message(plain text: String, font: PlatformFont, color: Color) -> NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: PlatformColor(color)])
    }
}

/// Draws the blocks of a message into one text, so a selection runs through all of them.
@MainActor
struct MessageWriter {
    private let ink: MessageInk
    private let out = NSMutableAttributedString()

    private init(_ ink: MessageInk) { self.ink = ink }

    static func write(_ blocks: [MessageBlock], _ ink: MessageInk) -> NSAttributedString {
        let writer = MessageWriter(ink)
        for (at, block) in blocks.enumerated() {
            writer.add(block, next: at + 1 < blocks.count ? blocks[at + 1] : nil)
        }
        return writer.out
    }

    private static let blockSpace: CGFloat = 10
    private var step: CGFloat { (ink.size * 1.6).rounded() }

    private func add(_ block: MessageBlock, next: MessageBlock?) {
        let breaks = next.map { block.breaks(before: $0) } ?? 0
        let space = breaks == 1 ? (ink.size * 0.2).rounded() : Self.blockSpace
        let color = block.quoted ? ink.secondary : ink.text
        let start = out.length
        switch block.kind {
        case .paragraph(let spans):
            let style = paragraph(block, space: space)
            style.lineSpacing = (ink.size * 0.25).rounded()
            let rest = mark(block, spans, color)
            append(rest, size: ink.size, color: color)
            end(breaks)
            apply(style, from: start)
        case .heading(let level, let spans):
            let style = paragraph(block, space: breaks == 1 ? space : 8)
            style.paragraphSpacingBefore = start == 0 ? 0 : 4
            append(mark(block, spans, color), size: ink.size * [1.4, 1.25, 1.1][min(level, 3) - 1] * (level > 3 ? 1 / 1.1 : 1), color: color, bold: true)
            end(breaks)
            apply(style, from: start)
        case .code(let code): add(code: code, block, breaks: breaks, space: space)
        case .table(let rows, let columns, _): add(table: rows, columns, breaks: breaks)
        case .image(let image): add(image: image, block, breaks: breaks, space: space)
        case .rule:
            out.append(NSAttributedString(string: "\u{2014}", attributes: [
                .font: PlatformFont.systemFont(ofSize: ink.size), .foregroundColor: PlatformColor.clear, .messageCopy: "---",
                .messageRule: PlatformColor(ink.border),
            ]))
            end(breaks)
            apply(paragraph(block, space: space), from: start)
        }
        if block.quoted {
            out.addAttribute(.messageQuote, value: PlatformColor(Palette.borderStrong), range: NSRange(location: start, length: out.length - start))
        }
    }

    private func apply(_ style: NSParagraphStyle, from start: Int) {
        out.addAttribute(.paragraphStyle, value: style, range: NSRange(location: start, length: out.length - start))
    }

    private func end(_ breaks: Int) {
        guard breaks > 0 else { return }
        out.append(NSAttributedString(string: "\n", attributes: [
            .font: PlatformFont.systemFont(ofSize: ink.size), .messageCopy: String(repeating: "\n", count: breaks),
        ]))
    }

    private func indent(_ block: MessageBlock) -> CGFloat { CGFloat(block.depth) * step + (block.quoted ? ink.size : 0) }

    private func paragraph(_ block: MessageBlock, space: CGFloat) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        let left = indent(block)
        style.headIndent = left
        style.firstLineHeadIndent = block.marker == nil ? left : left - step
        style.tabStops = [NSTextTab(textAlignment: .left, location: left)]
        style.defaultTabInterval = step
        style.paragraphSpacing = space
        return style
    }

    /// Writes the bullet, the number or the box of a list item, and gives back the text after it.
    private func mark(_ block: MessageBlock, _ spans: [MessageBlock.Span], _ color: Color) -> [MessageBlock.Span] {
        guard let marker = block.marker else { return spans }
        var (shown, copied, rest) = ("\u{2022}", "- ", spans)
        if case .number(let n) = marker {
            (shown, copied) = ("\(n).", "\(n). ")
        } else if let first = spans.first, let box = [("[ ] ", "\u{2610}"), ("[x] ", "\u{2611}"), ("[X] ", "\u{2611}")].first(where: { first.text.hasPrefix($0.0) }) {
            (shown, copied) = (box.1, "- " + box.0)
            rest[0].text.removeFirst(4)
        }
        out.append(NSAttributedString(string: shown + "\t", attributes: [
            .font: PlatformFont.systemFont(ofSize: ink.size), .foregroundColor: PlatformColor(color),
            .messageCopy: String(repeating: "  ", count: block.depth - 1) + copied,
        ]))
        return rest
    }

    private func append(_ spans: [MessageBlock.Span], size: CGFloat, color: Color, bold: Bool = false) {
        for span in spans {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: Self.font(span, size: size, bold: bold), .foregroundColor: PlatformColor(span.isLink ? ink.link : color),
            ]
            if span.code { attributes[.backgroundColor] = PlatformColor(ink.inlineCode) }
            if span.struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let url = span.url { attributes[.link] = url }
            // A line break of its own inside a paragraph must not end the paragraph.
            let lines = span.text.components(separatedBy: "\n")
            for (at, line) in lines.enumerated() {
                if at > 0 { out.append(NSAttributedString(string: "\u{2028}", attributes: attributes.merging([.messageCopy: "\n"]) { $1 })) }
                out.append(NSAttributedString(string: line, attributes: attributes))
            }
        }
    }

    private static func font(_ span: MessageBlock.Span, size: CGFloat, bold: Bool) -> PlatformFont {
        let weight: PlatformFont.Weight = bold || span.bold ? .semibold : .regular
        if span.code { return .monospacedSystemFont(ofSize: size * 0.88, weight: weight) }
        let base = PlatformFont.systemFont(ofSize: size, weight: weight)
        guard span.italic else { return base }
        #if canImport(UIKit)
        return base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.traitItalic))
            .map { UIFont(descriptor: $0, size: size) } ?? base
        #else
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
        #endif
    }

    private func add(image: MessageBlock.Image, _ block: MessageBlock, breaks: Int, space: CGFloat) {
        markAlone(block, space: space)
        let start = out.length
        let room = MessageImage(image, indent: indent(block), at: start)
        out.append(NSAttributedString(string: "\u{00A0}", attributes: [
            .font: PlatformFont.systemFont(ofSize: ink.size), .messageImage: room, .messageCopy: image.alt.isEmpty ? image.path : image.alt,
        ]))
        end(breaks)
        let style = paragraph(block, space: max(space, Self.blockSpace))
        style.minimumLineHeight = ChatImageCard.height
        style.maximumLineHeight = ChatImageCard.height
        apply(style, from: start)
    }

    /// An item that starts with code or an image: its bullet has a line of its own.
    private func markAlone(_ block: MessageBlock, space: CGFloat) {
        guard block.marker != nil else { return }
        let start = out.length
        _ = mark(block, [], ink.text)
        end(1)
        apply(paragraph(block, space: space), from: start)
    }

    private func add(code: String, _ block: MessageBlock, breaks: Int, space: CGFloat) {
        markAlone(block, space: space)
        let start = out.length
        let font = PlatformFont.monospacedSystemFont(ofSize: ink.size * 0.85, weight: .regular)
        let left = indent(block)
        let box = MessageCode(code: code, indent: left, back: PlatformColor(ink.codeBack), border: PlatformColor(ink.border))
        out.append(NSAttributedString(string: code, attributes: [.font: font, .foregroundColor: PlatformColor(ink.code)]))
        end(breaks)
        let all = NSRange(location: start, length: out.length - start)
        guard all.length > 0 else { return }
        out.addAttribute(.messageCode, value: box, range: all)
        let style = NSMutableParagraphStyle()
        style.headIndent = left + MessageCode.padding
        style.firstLineHeadIndent = style.headIndent
        style.tailIndent = -MessageCode.padding
        style.lineSpacing = (ink.size * 0.17).rounded()
        style.tabStops = []
        style.defaultTabInterval = ("    " as NSString).size(withAttributes: [.font: font]).width
        out.addAttribute(.paragraphStyle, value: style, range: all)
        // The first and the last line hold the room of the box around them.
        let text = out.string as NSString
        let first = text.paragraphRange(for: NSRange(location: start, length: 0))
        let last = text.paragraphRange(for: NSRange(location: max(start, out.length - 1), length: 0))
        let top = (style.mutableCopy() as? NSMutableParagraphStyle) ?? style
        top.paragraphSpacingBefore = MessageCode.top
        if first == last { top.paragraphSpacing = MessageCode.padding + Self.blockSpace }
        out.addAttribute(.paragraphStyle, value: top, range: first)
        guard first != last else { return }
        let bottom = (style.mutableCopy() as? NSMutableParagraphStyle) ?? style
        bottom.paragraphSpacing = MessageCode.padding + Self.blockSpace
        out.addAttribute(.paragraphStyle, value: bottom, range: last)
    }

    #if canImport(UIKit)
    /// UIKit has no tables in text; `MessageText` shows them between the texts.
    private func add(table rows: [[[MessageBlock.Span]]], _ columns: [MessageBlock.Alignment], breaks: Int) {}
    #else
    private func add(table rows: [[[MessageBlock.Span]]], _ columns: [MessageBlock.Alignment], breaks: Int) {
        let table = NSTextTable()
        table.numberOfColumns = columns.count
        table.collapsesBorders = true
        for (row, cells) in rows.enumerated() {
            for (column, spans) in cells.enumerated() {
                let cell = NSTextTableBlock(table: table, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setBorderColor(PlatformColor(ink.border))
                cell.setWidth(1, type: .absoluteValueType, for: .border)
                cell.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)
                cell.setWidth(9, type: .absoluteValueType, for: .padding, edge: .minX)
                cell.setWidth(9, type: .absoluteValueType, for: .padding, edge: .maxX)
                if row % 2 == 1 { cell.backgroundColor = PlatformColor(ink.stripe) }
                let style = NSMutableParagraphStyle()
                style.textBlocks = [cell]
                style.alignment = switch columns[column] {
                case .left: .left
                case .center: .center
                case .right: .right
                }
                let start = out.length
                append(spans, size: ink.size, color: ink.text, bold: row == 0)
                let last = column == cells.count - 1
                out.append(NSAttributedString(string: "\n", attributes: [
                    .font: PlatformFont.systemFont(ofSize: ink.size),
                    .messageCopy: !last ? "\t" : row < rows.count - 1 ? "\n" : String(repeating: "\n", count: max(breaks, 1)),
                ]))
                self.apply(style, from: start)
            }
        }
        guard breaks > 0 else { return }
        // A table has no space after it of its own.
        let start = out.length
        out.append(NSAttributedString(string: "\n", attributes: [.font: PlatformFont.systemFont(ofSize: 1), .messageCopy: ""]))
        let gap = NSMutableParagraphStyle()
        gap.maximumLineHeight = 1
        gap.paragraphSpacing = Self.blockSpace - 1
        apply(gap, from: start)
    }
    #endif
}
