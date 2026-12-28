/// The first lines of a message, which can be a long pasted text. Laying out all of
/// it takes seconds, so a view asks for the part it shows.
public enum MessageLines {
    /// More characters than a line of the widest window holds.
    static let longestLine = 1000
    /// What a line of a folded text counts for: a text without line breaks folds too.
    static let foldedLine = 100

    /// Has the height of a field for `text` that grows with it over `lines`.
    public static func sizing(_ text: String, lines: ClosedRange<Int>) -> String {
        var head = String(self.head(of: text, lines: lines.upperBound, characters: lines.upperBound * longestLine))
        let breaks = head.count(where: \.isNewline)
        head += String(repeating: "\n", count: max(0, lines.lowerBound - 1 - breaks))
        // A text view shows a last empty line; `Text` leaves it out.
        return head.last.map(\.isNewline) ?? true ? head + " " : head
    }

    /// The first `shown` lines of a text longer than `most`; nil when all of it shows.
    /// Empty lines do not count: Markdown leaves them out.
    public static func fold(_ text: String, over most: Int, to shown: Int) -> String? {
        guard head(of: text, lines: most, characters: most * foldedLine, countsEmpty: false).endIndex < text.endIndex else { return nil }
        return String(head(of: text, lines: shown, characters: shown * foldedLine, countsEmpty: false))
    }

    private static func head(of text: String, lines: Int, characters: Int, countsEmpty: Bool = true) -> Substring {
        var (full, used, isEmpty) = (0, 0, true)
        for i in text.indices {
            if used == characters { return text[..<i] }
            used += 1
            if text[i].isNewline {
                if countsEmpty || !isEmpty { full += 1 }
                if full == lines { return text[..<i] }
                isEmpty = true
            } else if !text[i].isWhitespace {
                isEmpty = false
            }
        }
        return text[...]
    }
}
