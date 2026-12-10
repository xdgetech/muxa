/// The color of an Inbox category (ADR 0118): one of a few status colors, by a
/// stable hash of the label, so a label has the same color on every device.
/// Android's `CategoryTint` must pick the same token for a label.
public enum CategoryTint {
    /// Failure red is left out: on a row it reads as late or failed.
    public static let tokens: [ThemeToken] = [.accent, .working, .needsYou, .decide, .textMid]

    public static func token(for label: String) -> ThemeToken {
        tokens[Int(fnv1a(label) % UInt32(tokens.count))]
    }

    /// 32-bit FNV-1a over UTF-8, the same on both platforms.
    static func fnv1a(_ text: String) -> UInt32 {
        text.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }
}
