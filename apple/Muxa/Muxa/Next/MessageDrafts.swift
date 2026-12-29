import Foundation
import MuxaSession
import MuxaV2
import Observation

/// Whom an unsent message is for. A place names its host, and the ids of Threads,
/// Tasks and items are qualified, so equal names on two hosts stay apart.
enum DraftTarget: Hashable {
    /// The host finds the place (ADR 0128).
    case anywhere
    /// The field under a Project's Threads.
    case project(ProjectPlace)
    /// The Bot's Chat on a Project's page.
    case projectChat(ProjectPlace)
    /// The Workspace Bot's sheet; nil: any Thread.
    case bot(WorkspaceBotPlace, thread: String?)
    case thread(String)
    /// The Chat of a Task's agent, wherever it shows.
    case task(String)
    /// The line under a Task's Reader and terminal.
    case line(String)
    /// The comment on an Inbox item.
    case item(String)
    /// The first message of a new talk with a Bot.
    case talk(BotPick)
}

/// The unsent text and files for one target. A send holds on to it, so it ends in
/// the right field when the user has moved on.
@MainActor
@Observable
final class MessageDraft {
    /// The card of a Thread that the text is about, and its agent.
    struct Topic: Equatable {
        var card: String
        var agent: String?
    }

    var text = ""
    let images = ComposerImages()
    private(set) var sending = false
    /// Why the last send failed.
    var error: String?
    /// Set while a Thread's field has something in it.
    var topic: Topic?
    /// The text Chat just sent: an input method that commits it again after the clear is undone.
    @ObservationIgnored var committed: (text: String, at: Date)?

    var line: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isEmpty: Bool { line.isEmpty && images.isEmpty }

    /// Clears what went, and keeps what `deliver` did not send or the user added since.
    func send(_ deliver: () async -> Bool) async -> Bool {
        guard !sending else { return false }
        let message = text
        sending = true
        defer { sending = false }
        guard await deliver() else { return false }
        text = UnsentText.left(of: text, after: message)
        return true
    }

    /// For a field that empties at once: a message that did not go comes back.
    func restore(_ message: String) {
        committed = nil
        text = UnsentText.restored(message, before: text)
    }
}

/// The unsent messages of this run of the app (ADR 0146). They outlive the screens
/// that show them, and stay in memory only.
@MainActor
final class MessageDrafts {
    private var kept: [DraftTarget: MessageDraft] = [:]

    subscript(_ target: DraftTarget) -> MessageDraft {
        if let draft = kept[target] { return draft }
        let draft = MessageDraft()
        kept[target] = draft
        return draft
    }

    /// The user picked whom the message is for after writing it. A message that waits there stays.
    func move(_ from: DraftTarget, to: DraftTarget) {
        let (old, new) = (self[from], self[to])
        guard !old.isEmpty, new.isEmpty, !old.sending, !old.images.busy, !new.images.busy else { return }
        new.text = old.text
        new.images.take(from: old.images)
        old.text = ""
    }
}
