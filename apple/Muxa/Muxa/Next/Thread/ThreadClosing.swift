import MuxaV2
import SwiftUI

/// Mark Done from a Thread's page. The host closes the Thread's Tasks (ADR 0131);
/// when that would stop an agent or lose work, it says what and the user picks.
@MainActor
@Observable
final class ThreadClosing {
    private(set) var closing = false
    fileprivate var wouldLoseWork: String?

    func markDone(_ thread: WorkThread, _ model: NextModel, force: Bool = false) {
        closing = true
        Task {
            wouldLoseWork = await model.setThread(thread.id, done: true, force: force)
            closing = false
        }
    }
}

extension View {
    /// The question before work is lost. Not on the button: a phone has it in a menu, which closes.
    func asksBeforeClosing(_ thread: WorkThread, _ closing: ThreadClosing, _ model: NextModel) -> some View {
        dialog(
            "Close its Tasks anyway?",
            isPresented: Binding(get: { closing.wouldLoseWork != nil }, set: { if !$0 { closing.wouldLoseWork = nil } }),
            message: closing.wouldLoseWork.map {
                $0 + "\n\nThe agents stop. Uncommitted changes and commits that are not merged are deleted."
            },
            actions: [DialogAction("Close and Remove", role: .destructive, id: "thread.done.force") {
                closing.markDone(thread, model, force: true)
            }]
        )
    }
}
