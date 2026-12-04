import MuxaV2
import SwiftUI

/// "Codex" beside a Task whose agent runs Codex (ADR 0113); nothing for
/// Claude Code, the usual agent, or a host that does not say.
struct AgentTag: View {
    let terminal: MuxaV2.Terminal

    var body: some View {
        if terminal.agentProgram == "codex" {
            StateTag(text: "Codex")
                .lineLimit(1)
                .fixedSize()
                .help(reason ?? "This Task's agent is Codex.")
                .accessibilityLabel(reason.map { "Codex. \($0)" } ?? "Codex")
                .accessibilityIdentifier("task.agent.\(terminal.id)")
        }
    }

    /// Why it started on Codex, when Claude was full.
    private var reason: String? {
        terminal.fallbackUntil.map { "Claude logins were full until \($0.formatted(date: .omitted, time: .shortened))." }
    }
}
