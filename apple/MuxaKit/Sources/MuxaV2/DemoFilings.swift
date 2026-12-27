import Foundation

/// The demo's messages without a place (ADR 0128): a fixed rule in place of
/// the model. A name in the text is the place, "somewhere" asks, and
/// anything else goes to the first Workspace.
struct DemoFilings {
    private(set) var list: [Filing] = []

    mutating func add(_ text: String, images: [String] = []) -> Filing {
        let filing = Filing(id: "m\(list.count + 1)", at: Int64(Date.now.timeIntervalSince1970), state: "finding", text: text,
                            images: images.isEmpty ? nil : images)
        list.append(filing)
        return filing
    }

    mutating func edit(_ id: String, _ change: (inout Filing) -> Void) -> Filing? {
        guard let at = list.firstIndex(where: { $0.id == id }) else { return nil }
        change(&list[at])
        return list[at]
    }

    mutating func drop(_ id: String) { list.removeAll { $0.id == id } }

    /// The place; nil when the user picks.
    static func place(of text: String, in all: [Workspace]) -> FilingPlace? {
        let words = Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if words.contains("somewhere") { return nil }
        for w in all {
            if let p = w.projects.first(where: { words.contains($0.name.lowercased()) }) {
                return FilingPlace(workspace: w.name, project: p.name)
            }
        }
        let named = all.first { words.contains($0.name.lowercased()) } ?? all.first
        return named.map { FilingPlace(workspace: $0.name) }
    }
}
