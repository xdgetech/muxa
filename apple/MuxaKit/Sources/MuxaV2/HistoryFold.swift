/// Which entries of a Thread's History stay out of sight until the user asks
/// (ADR 0135). Kotlin has the same `hidden`.
public enum HistoryFold {
    /// The request that began the Thread.
    private static let head = 1
    private static let tail = 5
    /// What one click adds in the Apple apps: 200 entries at once stop the page.
    private static let page = 20

    /// nil when everything shows. One entry alone is never hidden: the line
    /// that says so takes as much room.
    public static func hidden(of count: Int) -> Range<Int>? {
        count > head + tail + 1 ? head..<(count - tail) : nil
    }

    /// The part of `hidden` that the next click shows: its newest entries.
    public static func next(of hidden: Range<Int>) -> Range<Int> {
        hidden.count > page + 1 ? (hidden.upperBound - page)..<hidden.upperBound : hidden
    }
}
