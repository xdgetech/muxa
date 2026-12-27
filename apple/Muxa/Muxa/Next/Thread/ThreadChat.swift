import MuxaV2
import SwiftUI

/// The conversation with a Task's agent beside or over its Thread (ADR 0132). The
/// text goes through the host, so no terminal need be on screen.
struct ThreadChat: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let thread: WorkThread
    let start: String?
    let close: () -> Void
    @State private var picked: String?
    @State private var chat: UInt32?
    @State private var draft = ""
    @State private var images = ComposerImages()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Chat").font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.text)
                Spacer()
                if agents.count > 1 { tasks }
                Button("Close", action: close).buttonStyle(.plain).foregroundStyle(Palette.accent)
                    .frame(minHeight: minTouch)
                    .accessibilityIdentifier("thread.chat.close")
            }
            .padding(.horizontal, 14)
            Divider()
            if let agent {
                ChatView(terminal: agent, chat: $chat, draft: $draft, images: images,
                         deliver: { text, _ in await model.tellTask(text, agent.id) },
                         openTerminal: {
                             close()
                             nav.taskView = .terminal
                             nav.leaveThread(.open(agent))
                         })
                    .chatLink(agent.id, chat: $chat)
                    .id(agent.id)
            } else {
                ContentUnavailableView("No agent runs", systemImage: "bubble.left.and.bubble.right",
                                       description: Text("The History of the Thread keeps what was said."))
            }
        }
        .background(Palette.ground)
    }

    /// The host reads a conversation only while its agent runs.
    private var agents: [MuxaV2.Terminal] {
        thread.tasks.compactMap { t in model.terminals.first { $0.id == t.terminal && $0.live } }
    }

    private var agent: MuxaV2.Terminal? {
        agents.first { $0.id == picked } ?? agents.first { $0.id == start } ?? agents.last
    }

    private var tasks: some View {
        Menu {
            ForEach(agents) { a in Button(title(a)) { picked = a.id } }
        } label: {
            Text(agent.map(title) ?? "").font(.system(size: 13)).lineLimit(1)
        }
        .fixedSize()
        .accessibilityIdentifier("thread.chat.task")
    }

    private func title(_ a: MuxaV2.Terminal) -> String {
        thread.tasks.first { $0.terminal == a.id }?.title ?? a.title
    }
}
