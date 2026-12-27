import MuxaV2
import SwiftUI

/// A Thread over another place, such as the Inbox or Focus.
struct ThreadSheet: View {
    @Environment(\.dismiss) private var dismiss
    let id: String

    var body: some View {
        NavigationStack {
            ThreadPage(id: id).toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }.accessibilityIdentifier("thread.close")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}

extension ThreadEntry {
    /// The entry's kind in words; a kind a newer host added stays as it is.
    var heading: String {
        switch kind {
        case "task": "Task started"
        case "review": "Review asked"
        case "reply": "You replied"
        case "message": "You wrote to the Bot"
        case "bot-reply": "The Bot replied"
        case "plan": "The Bot proposed a plan"
        case "plan-approved": "You approved the plan"
        case "plan-stopped": "You stopped the plan"
        case "accepted": "Step accepted"
        case "failed": "Step failed"
        case "asked": "The Bot asked you"
        case "approved": "Approved"
        case "closed": "Closed"
        default: kind
        }
    }
}

/// Opens the Thread of a Task's agent, from a menu; nothing on a host without Threads.
struct ThreadButton: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let terminal: String

    var body: some View {
        if let thread = model.thread(of: terminal) {
            Button("Show Thread", systemImage: "text.bubble") { nav.thread = ThreadLink(id: thread.id) }
        }
    }
}

/// The title over a Thread's Tasks in a list; it opens the Thread.
struct ThreadHeader: View {
    @Environment(NextNavigation.self) private var nav
    let thread: WorkThread
    var size: CGFloat = 13.5

    var body: some View {
        Button { nav.thread = ThreadLink(id: thread.id) } label: {
            HStack(spacing: 7) {
                Image(systemName: "text.bubble").font(.system(size: size - 2))
                Text(thread.title).font(.system(size: size, weight: .medium)).lineLimit(1)
                Spacer(minLength: 4)
            }
            .foregroundStyle(Palette.textSecondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Thread \(thread.title)")
        .accessibilityIdentifier("thread.\(thread.id)")
    }
}
