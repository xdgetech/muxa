import Foundation

/// The rules for images in a message to an agent (ADR 0133). Kotlin has the same.
public enum MessageImages {
    /// The text and its uploaded images as one message. Claude Code and Codex
    /// both open an image from its path (docs/findings/agent-images.md).
    public static func message(_ text: String, paths: [String]) -> String {
        let lines = paths.map { "Image: \($0)" }.joined(separator: "\n")
        return [text, lines].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The name an image gets on the host. macOS puts a narrow no-break space in
    /// a screenshot's name, which looks like a plain one in a path, so no space stays.
    /// `given` is nil for an image without a file; `number` tells several apart.
    public static func name(_ given: String?, ext: String, at date: Date, number: Int, in zone: TimeZone = .current) -> String {
        let stem = ((given ?? "") as NSString).deletingPathExtension
        let words = stem.split { $0.isWhitespace || $0 == "/" || $0 == "\\" || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
        let plain = String(words.joined(separator: "-").drop { $0 == "." || $0 == "-" })
        if !plain.isEmpty { return "\(plain.prefix(maxStem)).\(ext)" }
        let format = Date.ISO8601FormatStyle(timeZone: zone).year().month().day().time(includingFractionalSeconds: false)
        let stamp = date.formatted(format).replacingOccurrences(of: ":", with: "-")
        return "image-\(stamp)\(number > 1 ? "-\(number)" : "").\(ext)"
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
