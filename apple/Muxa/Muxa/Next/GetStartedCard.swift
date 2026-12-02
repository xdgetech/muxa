import MuxaV2
import SwiftUI

/// Get started on the Inbox (ADR 0111): what the host still needs, the first
/// Workspace, its agent, then Start Task. The phone, the tablet and the Mac's
/// Home show it in place of the empty Inbox.
struct GetStartedCard: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    @Environment(\.openWindow) private var openWindow
    @State private var name = ""
    @State private var root = ""
    @State private var error: String?

    private var check: HostCheck? { model.hostCheck }
    private var workspace: Workspace? { model.getStartedWorkspaces.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Get started").font(.title3.weight(.semibold)).foregroundStyle(Palette.text)
                Spacer()
                Button("Close", systemImage: "xmark") { model.getStarted = false }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("getstarted.close")
            }
            step(1, "Check the host", done: check.map { $0.setup.isEmpty } ?? false) { hostStep }
            step(2, "Add a Workspace", done: workspace != nil) { workspaceStep }
            step(3, "Pick the agent", done: false) { agentStep }
            Button("Start Your First Task") {
                if let workspace { model.startFirstTask(in: workspace.name, nav: nav) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(workspace == nil || model.engineMissing)
            .accessibilityIdentifier("getstarted.start")
            if let error {
                Text(error).font(.caption).foregroundStyle(Theme.failure).accessibilityIdentifier("getstarted.error")
            }
        }
        .padding(18)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("getstarted")
        // Back from a login terminal or a shell on the host: read the check again.
        .task { await model.checkHostAgain() }
    }

    private func step(_ n: Int, _ title: String, done: Bool, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                    .foregroundStyle(done ? Theme.connected : Palette.textSecondary)
                Text(title).font(.headline).foregroundStyle(Palette.text)
            }
            content()
        }
    }

    // MARK: Steps

    @ViewBuilder
    private var hostStep: some View {
        if let check {
            if check.setup.isEmpty {
                Text("The host is ready.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            ForEach(check.setup) { CheckRow(item: $0) }
        } else {
            Text("Checking the host…").font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        Button("Check Again") { Task { await model.checkHostAgain() } }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("getstarted.recheck")
    }

    @ViewBuilder
    private var workspaceStep: some View {
        if let workspace {
            Text("\(workspace.name) · \(workspace.root)")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
                .accessibilityIdentifier("getstarted.workspace")
        } else {
            Text("A Workspace is a folder of repos your agents work in.")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
            ForEach(check?.suggestedRoots ?? []) { s in
                Button {
                    root = s.path
                    name = Self.name(of: s.path)
                } label: {
                    Label("\(s.path) · \(s.repos == 1 ? "1 repo" : "\(s.repos) repos")",
                          systemImage: root == s.path ? "largecircle.fill.circle" : "circle")
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("getstarted.root.\(s.path)")
            }
            TextField("Folder on the host, e.g. ~/Projects", text: $root)
                .plainEntry()
                .accessibilityIdentifier("getstarted.rootField")
            TextField("Name", text: $name)
                .plainEntry()
                .accessibilityIdentifier("getstarted.name")
            Button("Add Workspace") {
                Task {
                    error = await model.addFirstWorkspace(name: Lines.trimmed(name), root: Lines.trimmed(root))
                }
            }
            .disabled(Lines.optional(name) == nil || Lines.optional(root) == nil || (model.getStartedHost?.settings.saving ?? false))
            .accessibilityIdentifier("getstarted.add")
        }
    }

    @ViewBuilder
    private var agentStep: some View {
        let agents = check?.agents ?? []
        if agents.isEmpty {
            Text("The host did not report its agents. Pick one in the Workspace's settings.")
                .font(.subheadline)
                .foregroundStyle(Palette.textSecondary)
        }
        ForEach(agents) { agent in
            AgentRow(agent: agent, picked: workspace != nil && picked == agent.kind,
                     pick: workspace == nil || agent.state == .missing ? nil : { pick(agent.kind) },
                     logIn: { logIn(agent.kind) })
        }
    }

    /// The Workspace's agent; unset runs Claude Code.
    private var picked: AgentKind? {
        guard let workspace else { return nil }
        let command = model.getStartedHost?.settings.workspace(workspace.name)?.agent.command
        return command == nil ? .claude : AgentKind.of(command: command)
    }

    private func pick(_ kind: AgentKind) {
        guard let workspace else { return }
        Task { error = await model.pickAgent(kind, for: workspace.name) }
    }

    private func logIn(_ kind: AgentKind) {
        Task {
            if let t = await model.logIn(kind) {
                OpenInFocus.show(t, nav: nav, openWindow: openWindow)
            } else {
                error = model.requestError ?? "The login terminal did not start."
            }
        }
    }

    /// `~/Projects` is named "Projects".
    static func name(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }
}

/// One open check: what is wrong, and the fix to run on the host.
private struct CheckRow: View {
    let item: HostCheckItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(item.title, systemImage: item.state == .fail ? "xmark.octagon" : "exclamationmark.triangle")
                .foregroundStyle(item.state == .fail ? Theme.failure : Theme.attention)
            if let detail = item.detail {
                Text(detail).font(.caption).foregroundStyle(Palette.textSecondary)
            }
            if let fix = item.fix { FixLine(fix: fix, id: item.id) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("getstarted.check.\(item.id)")
    }
}

/// A fix's text, and its command with Copy.
private struct FixLine: View {
    let fix: CheckFix
    let id: String

    var body: some View {
        Text(fix.text).font(.caption).foregroundStyle(Palette.text)
        if let command = fix.command {
            HStack {
                Text(command)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .foregroundStyle(Palette.text)
                Spacer()
                Button("Copy") { Clipboard.copy(command) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("getstarted.copy.\(id)")
            }
        }
    }
}

/// Claude Code or Codex: picked or not, and its login.
private struct AgentRow: View {
    let agent: AgentCheck
    let picked: Bool
    /// Nil when it cannot be picked: no Workspace yet, or not installed.
    let pick: (() -> Void)?
    let logIn: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { pick?() } label: {
                    Label(agent.kind.name, systemImage: picked ? "largecircle.fill.circle" : "circle")
                }
                .buttonStyle(.borderless)
                .disabled(pick == nil)
                .accessibilityIdentifier("getstarted.agent.\(agent.kind.command)")
                Spacer()
                status
            }
            if agent.state == .missing, let fix = agent.item.fix { FixLine(fix: fix, id: agent.kind.command) }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch agent.state {
        case .ready:
            Text("Logged in").font(.caption).foregroundStyle(Theme.connected)
        case .loggedOut:
            Button("Log In", action: logIn)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("getstarted.login.\(agent.kind.command)")
        case .missing:
            Text("Not installed").font(.caption).foregroundStyle(Palette.textSecondary)
        }
    }
}
