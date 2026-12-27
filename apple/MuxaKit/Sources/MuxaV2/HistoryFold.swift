/// Which entries of a Thread's History stay out of sight until the user asks
/// (ADR 0135). Kotlin has the same.
public enum HistoryFold {
    /// The request that began the Thread.
    private static let head = 1
    private static let tail = 5

    /// nil when everything shows. One entry alone is never hidden: the line
    /// that says so takes as much room.
    public static func hidden(of count: Int) -> Range<Int>? {
        count > head + tail + 1 ? head..<(count - tail) : nil
    }
}
