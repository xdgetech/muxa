import Foundation

/// The rules for images and other files in a message to an agent (ADR 0133,
/// 0136). Kotlin has the same.
public enum MessageImages {
    /// The text and its uploaded files as one message. Claude Code and Codex
    /// both open a file from its path (docs/findings/agent-images.md).
    public static func message(_ text: String, paths: [String]) -> String {
        let lines = paths.map { "\(isImage($0) ? "Image" : "File"): \($0)" }.joined(separator: "\n")
        return [text, lines].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Whether an agent looks at the file as a picture. The host has the same list.
    public static func isImage(_ name: String) -> Bool {
        guard let dot = name.lastIndex(of: ".") else { return false }
        return ["png", "jpg", "jpeg", "gif", "webp"].contains(name[dot...].dropFirst().lowercased())
    }

    /// "1 image" or "2 files", for a line about a message; nil without any.
    public static func count(_ names: [String]) -> String? {
        if names.isEmpty { return nil }
        let word = names.allSatisfy(isImage) ? "image" : "file"
        return names.count == 1 ? "1 \(word)" : "\(names.count) \(word)s"
    }

    /// The name a file that is no image gets on the host: it keeps its extension.
    public static func fileName(_ given: String?, at date: Date, number: Int, in zone: TimeZone = .current) -> String {
        let given = given ?? ""
        guard let parts = given.wholeMatch(of: /(.+)\.([A-Za-z0-9]{1,10})/.dotMatchesNewlines()) else {
            return plain(given) ?? stamped("file", date, number, zone)
        }
        return "\(plain(String(parts.1)) ?? stamped("file", date, number, zone)).\(parts.2)"
    }

    /// The name an image gets on the host. macOS puts a narrow no-break space in
    /// a screenshot's name, which looks like a plain one in a path, so no space stays.
    /// `given` is nil for an image without a file; `number` tells several apart.
    public static func name(_ given: String?, ext: String, at date: Date, number: Int, in zone: TimeZone = .current) -> String {
        let stem = ((given ?? "") as NSString).deletingPathExtension
        return "\(plain(stem) ?? stamped("image", date, number, zone)).\(ext)"
    }

    /// Without spaces, folders and a leading dot, and not too long; nil when nothing is left.
    private static func plain(_ stem: String) -> String? {
        let words = stem.split { $0.isWhitespace || $0 == "/" || $0 == "\\" || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        let plain = words.joined(separator: "-").drop { $0 == "." || $0 == "-" }
        return plain.isEmpty ? nil : String(plain.prefix(maxStem))
    }

    private static func stamped(_ word: String, _ date: Date, _ number: Int, _ zone: TimeZone) -> String {
        let format = Date.ISO8601FormatStyle(timeZone: zone).year().month().day().time(includingFractionalSeconds: false)
        let stamp = date.formatted(format).replacingOccurrences(of: ":", with: "-")
        return "\(word)-\(stamp)\(number > 1 ? "-\(number)" : "")"
    }

    /// Whether a paste takes the clipboard's image and not its text. Office apps
    /// put a picture beside copied text, so text wins. A browser puts the web
    /// address beside a copied image, and a copied file its name: there the
    /// image is what the user copied.
    public static func wins(files: Bool, text: String?) -> Bool {
        let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if files || text.isEmpty { return true }
        return text.wholeMatch(of: /https?:\/\/\S+/) != nil
    }

    /// Characters, so the name stays under the host's 255 bytes in any script.
    private static let maxStem = 60
}
