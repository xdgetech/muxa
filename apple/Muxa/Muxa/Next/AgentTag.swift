import MuxaV2
import SwiftUI

/// Shows Codex tasks and tasks that fell back to Claude Code.
struct AgentTag: View {
    let terminal: MuxaV2.Terminal

    var body: some View {
        if let kind = terminal.agentProgram.flatMap(AgentKind.init(rawValue:)),
           kind == .codex || terminal.fallbackUntil != nil {
            StateTag(text: kind.name)
                .lineLimit(1)
                .fixedSize()
                .help(reason(for: kind) ?? "This Task’s agent is \(kind.name).")
                .accessibilityLabel(reason(for: kind).map { "\(kind.name). \($0)" } ?? kind.name)
                .accessibilityIdentifier("task.agent.\(terminal.id)")
        }
    }

    private func reason(for kind: AgentKind) -> String? {
        terminal.fallbackUntil.map { "\(kind.other.name) logins were full until \($0.formatted(date: .omitted, time: .shortened))." }
    }
}
