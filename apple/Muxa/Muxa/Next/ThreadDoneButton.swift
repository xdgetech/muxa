import MuxaV2
import SwiftUI

/// Mark Done, or Open Again. The host closes the Thread's Tasks (ADR 0131);
/// when that would stop an agent or lose work, it says what and the user picks.
struct ThreadDoneButton: View {
    @Environment(NextModel.self) private var model
    let thread: WorkThread
    @State private var closing = false
    @State private var wouldLoseWork: String?

    var body: some View {
        Button(title) { set(done: !thread.isDone) }
            .buttonStyle(QuietButtonStyle())
            .disabled(closing)
            .accessibilityIdentifier("thread.done")
            .dialog(
                "Close its Tasks anyway?",
                isPresented: Binding(get: { wouldLoseWork != nil }, set: { if !$0 { wouldLoseWork = nil } }),
                message: wouldLoseWork.map {
                    $0 + "\n\nThe agents stop. Uncommitted changes and commits that are not merged are deleted."
                },
                actions: [DialogAction("Close and Remove", role: .destructive, id: "thread.done.force") {
                    set(done: true, force: true)
                }]
            )
    }

    private var title: String {
        if closing { return "Closing…" }
        return thread.isDone ? "Open Again" : "Mark Done"
    }

    private func set(done: Bool, force: Bool = false) {
        closing = done
        Task {
            wouldLoseWork = await model.setThread(thread.id, done: done, force: force)
            closing = false
        }
    }
}
