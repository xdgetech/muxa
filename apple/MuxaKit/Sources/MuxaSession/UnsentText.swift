/// What a message field holds after its message went, or did not. The user may
/// have written more while the host answered.
public enum UnsentText {
    /// The part of `now` that was not in the message that went.
    public static func left(of now: String, after sent: String) -> String {
        guard now.hasPrefix(sent) else { return now }
        return String(now.dropFirst(sent.count).drop(while: \.isWhitespace))
    }

    /// A message that did not go comes back before what was written since.
    public static func restored(_ message: String, before now: String) -> String {
        now.allSatisfy(\.isWhitespace) || now == message ? message : message + "\n" + now
    }
}
