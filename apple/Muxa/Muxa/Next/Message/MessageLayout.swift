import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Draws what a message has behind its text: the box of code, the bar of a quote and rules.
final class MessageLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: CGPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            storage.enumerateAttribute(.messageCode, in: shown) { value, range, _ in
                guard let code = value as? MessageCode else { return }
                draw(code, box(of: code, at: range.location, in: container).offsetBy(dx: origin.x, dy: origin.y))
            }
            storage.enumerateAttribute(.messageQuote, in: shown) { value, range, _ in
                guard let color = value as? PlatformColor else { return }
                let lines = lines(of: storage.wholeRange(of: .messageQuote, at: range.location))
                color.setFill()
                CGRect(x: origin.x, y: origin.y + lines.minY, width: 3, height: lines.height).fillRounded(1.5)
            }
            storage.enumerateAttribute(.messageRule, in: shown) { value, range, _ in
                guard let color = value as? PlatformColor else { return }
                color.setFill()
                CGRect(x: origin.x, y: origin.y + lines(of: range).midY, width: container.size.width, height: 1).fillRounded(0)
            }
        }
        // The selection is drawn here too, over the boxes.
        super.drawBackground(forGlyphRange: glyphs, at: origin)
    }

    /// The used rectangle of a text view's container is as wide as the container, so the lines are asked.
    fileprivate var longestLine: CGFloat {
        var longest: CGFloat = 0
        enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: numberOfGlyphs)) { _, used, _, _, _ in longest = max(longest, used.maxX) }
        return longest
    }

    /// The boxes of the code blocks, in the container.
    func codeBoxes() -> [(code: MessageCode, box: CGRect)] {
        guard let storage = textStorage, let container = textContainers.first else { return [] }
        var boxes: [(MessageCode, CGRect)] = []
        storage.enumerateAttribute(.messageCode, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if let code = value as? MessageCode { boxes.append((code, box(of: code, at: range.location, in: container))) }
        }
        return boxes
    }

    /// The room of the images, in the container.
    func imageBoxes() -> [(room: MessageImage, box: CGRect)] {
        guard let storage = textStorage, let container = textContainers.first else { return [] }
        var boxes: [(MessageImage, CGRect)] = []
        storage.enumerateAttribute(.messageImage, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let room = value as? MessageImage else { return }
            let line = lines(of: range)
            boxes.append((room, CGRect(x: room.indent, y: line.maxY - ChatImageCard.height,
                                       width: max(container.size.width - room.indent, 0), height: ChatImageCard.height)))
        }
        return boxes
    }

    private func box(of code: MessageCode, at character: Int, in container: NSTextContainer) -> CGRect {
        guard let storage = textStorage else { return .zero }
        let lines = lines(of: storage.wholeRange(of: .messageCode, at: character))
        return CGRect(x: code.indent, y: lines.minY - MessageCode.top, width: container.size.width - code.indent,
                      height: lines.height + MessageCode.top + MessageCode.padding)
    }

    /// The lines' own rectangle, without the space before and after their paragraphs.
    private func lines(of characters: NSRange) -> CGRect {
        var all = CGRect.null
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: characters, actualCharacterRange: nil)) { _, used, _, _, _ in
            all = all.union(used)
        }
        return all.isNull ? .zero : all
    }

    private func draw(_ code: MessageCode, _ box: CGRect) {
        code.border.setFill()
        box.fillRounded(8)
        code.back.setFill()
        box.insetBy(dx: 1, dy: 1).fillRounded(7)
    }
}

extension NSAttributedString {
    fileprivate func wholeRange(of key: NSAttributedString.Key, at location: Int) -> NSRange {
        var range = NSRange()
        _ = attribute(key, at: location, longestEffectiveRange: &range, in: NSRange(location: 0, length: length))
        return range
    }
}

extension CGRect {
    fileprivate func fillRounded(_ radius: CGFloat) {
        #if canImport(UIKit)
        UIBezierPath(roundedRect: self, cornerRadius: radius).fill()
        #else
        NSBezierPath(roundedRect: self, xRadius: radius, yRadius: radius).fill()
        #endif
    }
}

/// The text of one message, its layout, and the size it needs at a width.
@MainActor
final class MessageLayout {
    let storage = NSTextStorage()
    let manager = MessageLayoutManager()
    let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    private var sizes: [CGFloat: CGSize] = [:]

    init() {
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
    }

    /// A message that starts or ends with code needs room for its box: the layout drops the space there.
    private(set) var inset: CGFloat = 0

    /// Puts in only what is new after the common start, so a reply that grows keeps
    /// what is `selected` in it. Gives back the selection to set.
    func show(_ text: NSAttributedString, lines: Int, selected: NSRange) -> NSRange {
        let end = NSMaxRange(selected)
        let kept = selected.length > 0 && end <= text.length
            && (storage.string as NSString).substring(to: end) == (text.string as NSString).substring(to: end)
        let same = storage.commonStart(with: text)
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: same, length: storage.length - same),
                                  with: text.attributedSubstring(from: NSRange(location: same, length: text.length - same)))
        storage.endEditing()
        container.maximumNumberOfLines = lines
        container.lineBreakMode = lines == 0 ? .byWordWrapping : .byTruncatingTail
        inset = 0
        if text.length > 0 {
            if text.attribute(.messageCode, at: 0, effectiveRange: nil) != nil { inset = MessageCode.top }
            if text.attribute(.messageCode, at: text.length - 1, effectiveRange: nil) != nil { inset = max(inset, MessageCode.padding) }
        }
        sizes = [:]
        return kept ? selected : NSRange(location: 0, length: 0)
    }

    /// Rows are asked for their size at widths no window has; a layout of one letter per line would be slow.
    private static let least: CGFloat = 60
    private static let most: CGFloat = 10_000

    func size(width proposed: CGFloat?, fills: Bool) -> CGSize {
        let width = min(max(proposed ?? Self.most, Self.least), Self.most)
        if let known = sizes[width] { return known }
        use(width: width)
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container)
        // The empty line after a table's last cell does not count.
        let extra = manager.extraLineFragmentRect
        let height = extra.height > 0 && storage.string.hasSuffix("\n") && storage.endsWithTable ? extra.minY : used.maxY
        let size = CGSize(width: fills ? width : min(width, manager.longestLine.rounded(.up) + 1), height: (height + 2 * inset).rounded(.up))
        sizes[width] = size
        return size
    }

    /// A text view gives its container its own height, which a reply that grows does not fit into.
    func use(width: CGFloat) {
        let size = CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        if container.size != size { container.size = size }
    }
}

extension NSAttributedString {
    fileprivate var endsWithTable: Bool {
        #if canImport(UIKit)
        false
        #else
        length > 0 && (attribute(.paragraphStyle, at: length - 1, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.isEmpty == false
        #endif
    }

    /// How many characters at the start have the same text and attributes.
    fileprivate func commonStart(with other: NSAttributedString) -> Int {
        let most = min(length, other.length)
        var at = 0
        while at < most {
            var (mine, others) = (NSRange(), NSRange())
            let a = attributes(at: at, effectiveRange: &mine) as NSDictionary
            guard a.isEqual(to: other.attributes(at: at, effectiveRange: &others)) else { return at }
            let run = NSRange(location: at, length: min(NSMaxRange(mine), NSMaxRange(others), most) - at)
            let (x, y) = ((string as NSString).substring(with: run), (other.string as NSString).substring(with: run))
            guard x == y else {
                let same = zip(x.utf16, y.utf16).prefix { $0 == $1 }.count
                // Not inside a character.
                return (string as NSString).rangeOfComposedCharacterSequence(at: at + same).location
            }
            at = NSMaxRange(run)
        }
        return at
    }
}
