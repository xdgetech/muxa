/// What goes with a message, by its recipient: a Task's agent takes any file, and
/// the Workspace Bot what its host can hand on (ADR 0134, 0136). Kotlin has the same.
public enum BotTakes: Sendable, Equatable {
    /// A host before ADR 0134.
    case nothing
    /// A host before ADR 0136 would call another file an image.
    case images
    case files

    /// Why files with these names cannot go; nil when they can.
    public func refusal(of names: [String]) -> String? {
        switch self {
        case .files: return nil
        case .images where names.allSatisfy(MessageImages.isImage): return nil
        case .images: return "This host can give the Bot only images. Update muxa on the host, or add the file in a Task's Chat."
        case .nothing: return names.isEmpty ? nil : "This host cannot give the Bot a file. Update muxa on the host, or add the file in a Task's Chat."
        }
    }
}
