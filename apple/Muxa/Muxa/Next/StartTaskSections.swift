import MuxaV2
import SwiftUI

/// The agent, plan mode, Claude in Chrome for Claude Code, and the Task Loop
/// when the Workspace allows one.
struct TaskAgentSection: View {
    @Environment(NextModel.self) private var model
    @Binding var draft: TaskDraft
    let workspace: Workspace
    /// The Thread the Task joins.
    var thread: WorkThread?

    var body: some View {
        Section {
            // An older host lists no agents and takes no pick (ADR 0135).
            if !workspace.agents.isEmpty {
                Picker("Agent", selection: $draft.agent) {
                    Text(defaultTitle).tag(AgentKind?.none)
                    ForEach(workspace.agents.filter { $0.why == nil }.compactMap(\.kind)) { Text($0.name).tag(Optional($0)) }
                }
                .accessibilityIdentifier("task.agent")
                ForEach(workspace.agents.filter { $0.why != nil }, id: \.agent) { a in
                    Text(a.why ?? "")
                        .font(.footnote)
                        .foregroundStyle(Palette.textSecondary)
                        .accessibilityIdentifier("task.agent.why.\(a.agent)")
                }
            }
            Toggle("Plan mode", isOn: $draft.plan)
                .accessibilityIdentifier("task.plan")
            if draft.kind(in: workspace, thread: thread) == .claude {
                Toggle("Claude in Chrome", isOn: $draft.chrome)
                    .accessibilityIdentifier("task.chrome")
            }
            if let checks = workspace.loop?.checks {
                Toggle("Task Loop", isOn: $draft.loop)
                    .accessibilityIdentifier("task.loop")
                if draft.loop { loop(checks) }
            }
        } header: {
            Text("Agent")
        } footer: {
            if workspace.loop != nil, draft.loop {
                Text("After each finished turn the host runs the check in the Task's folder.")
            }
        }
    }

    /// Names what the host picks when the user picks nothing.
    private var defaultTitle: String {
        if let kept = thread?.agent.flatMap(AgentKind.init(rawValue:)) { return "The Thread’s (\(kept.name))" }
        let fallback = TaskToolsSection.fallback(for: workspace, settings: model.settings, draft: draft, thread: thread, ignoringChoice: true)
        let name = (fallback?.target ?? workspace.primary)?.name ?? workspace.agent ?? AgentKind.claude.name
        return "Default (\(name))"
    }

    @ViewBuilder
    private func loop(_ checks: LoopChecks) -> some View {
        switch checks {
        case .any:
            TextField("Check, e.g. make test", text: $draft.check)
                .monospaced()
                .plainEntry()
                .accessibilityIdentifier("task.check")
        case .list(let list):
            Picker("Check", selection: $draft.check) {
                ForEach(list, id: \.self) { Text($0).monospaced().tag($0) }
            }
            .accessibilityIdentifier("task.check")
        }
        Stepper("Stop after \(draft.attempts) failed checks", value: $draft.attempts, in: 1...10)
            .accessibilityIdentifier("task.attempts")
    }
}

/// Where the agent works: one repo, as a branch or read only, or no repo,
/// where it reads every repo (ADR 0077).
struct TaskPlacesSection: View {
    @Binding var draft: TaskDraft
    let workspace: Workspace

    var body: some View {
        Section {
            Picker("Repo", selection: $draft.repo) {
                Text("No repo").tag(String?.none)
                ForEach(workspace.repos, id: \.self) { Text($0).tag(Optional($0)) }
            }
            .accessibilityIdentifier("task.repo")
            if let repo = draft.repo {
                Picker("Use", selection: $draft.mode) {
                    ForEach(TaskDraft.RepoMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("task.mode")
                if draft.mode == .branch {
                    TextField("Branch in \(repo)", text: $draft.branch)
                        .plainEntry()
                        .accessibilityIdentifier("task.branch")
                }
            }
        } header: {
            Text("Repo")
        } footer: {
            Text(footer)
        }
    }

    private var footer: String {
        switch (draft.repo, draft.mode) {
        case (nil, _): "The agent works in a new folder and can read every repo of \(workspace.name)."
        case (_, .branch): "The agent works in a new worktree on this branch."
        case (_, .read): "The agent works in a new folder and reads this repo. Read only is a rule for the agent."
        }
    }
}

/// What every agent of the Workspace gets (ADR 0075); Settings changes it.
struct TaskToolsSection: View {
    @Environment(NextModel.self) private var model
    @Binding var draft: TaskDraft
    let workspace: Workspace
    /// The Thread the Task joins.
    var thread: WorkThread?

    private var kind: AgentKind { draft.kind(in: workspace, thread: thread) ?? .claude }

    var body: some View {
        let fallback = Self.fallback(for: workspace, settings: model.settings, draft: draft, thread: thread)
        let login = fallback.map { Self.line($0, usage: model.settings.limits($0.login)) }
            ?? Self.login(for: workspace, kind: kind, settings: model.settings)
        if Self.line(for: workspace) != nil || login != nil {
            Section {
                if let line = Self.line(for: workspace) {
                    Text(line)
                        .font(.callout)
                        .foregroundStyle(Palette.textSecondary)
                        .accessibilityIdentifier("task.tools")
                }
                if let login {
                    HStack {
                        Text(login)
                            .font(.callout)
                            .foregroundStyle(Palette.textSecondary)
                            .accessibilityIdentifier("task.subscription")
                        Spacer()
                        change(fallback)
                    }
                }
            } footer: {
                Text("Change them in Settings.")
            }
        }
    }

    /// The Workspace's other logins of this agent's kind. Picking one makes
    /// it Current for this Task and the next ones (ADR 0103 §4). Where the
    /// Task would fall back to Codex, Claude can still be picked (ADR 0113).
    @ViewBuilder
    private func change(_ fallback: AgentFallback.Pick?) -> some View {
        let names = Self.names(for: workspace, kind: kind, settings: model.settings)
        let available = Self.fallback(for: workspace, settings: model.settings, draft: draft, thread: thread, ignoringChoice: true)
        // Only the user who kept the primary agent is offered the way back.
        let availableFallback = available.flatMap { fallback != nil || draft.agent == $0.primary ? $0 : nil }
        if availableFallback != nil || names.count > 1, let all = model.settings.workspace(workspace.name)?.subscriptions {
            Menu("Change") {
                if let fallback {
                    Button("Start on \(Self.name(fallback.primary)) anyway") { draft.agent = fallback.primary }
                        .accessibilityIdentifier("task.subscription.\(fallback.primary.command)")
                } else {
                    if let availableFallback {
                        Button("Start on \(Self.name(availableFallback.target))") { draft.agent = nil }
                            .accessibilityIdentifier("task.subscription.\(availableFallback.target.command)")
                    }
                    ForEach(names.dropFirst(), id: \.self) { name in
                        Button(name) {
                            let op = SettingsOp.workspaceUpdate(workspace: workspace.name,
                                                                subscriptions: SubscriptionOrder.first(name, in: all))
                            Task { _ = await model.settings.save([op]) }
                        }
                        .accessibilityIdentifier("task.subscription.use.\(name)")
                    }
                }
            }
            .disabled(model.settings.readOnly || model.settings.saving)
            .accessibilityIdentifier("task.subscription.change")
        }
    }

    /// The fallback login the host would pick for a new Task; none where the
    /// user or the Thread picked the agent (ADR 0135).
    static func fallback(for ws: Workspace, settings: SettingsModel, draft: TaskDraft, thread: WorkThread? = nil,
                         ignoringChoice: Bool = false) -> AgentFallback.Pick? {
        guard !draft.chrome, thread?.agent == nil, ignoringChoice || draft.agent == nil,
              let s = settings.settings, let sw = settings.workspace(ws.name) else { return nil }
        let pick = AgentFallback.pick(for: sw, in: s, usage: settings.planUsage)
        return pick?.primary == (AgentKind.of(command: sw.agent.command ?? ws.agent) ?? .claude) ? pick : nil
    }

    /// "Codex · chatgpt 12% — Claude logins full until 14:00" (ADR 0113 §4).
    static func line(_ pick: AgentFallback.Pick, usage: SubscriptionUsage?, now: Date = Date()) -> String {
        let window = usage?.windows.first.flatMap { $0.hasReset(now: now) ? nil : $0 }
        let login = window.map { "\(pick.login) \($0.usedPercent)%" } ?? pick.login
        let until = pick.primaryFullUntil.formatted(PlanMeter.resetStyle(pick.primaryFullUntil, now: now))
        return "\(name(pick.target)) · \(login) — \(name(pick.primary)) logins full until \(until)"
    }

    static func name(_ agent: AgentKind) -> String { agent == .claude ? "Claude" : "Codex" }

    /// The Workspace's subscriptions of `kind`, in order.
    static func names(for ws: Workspace, kind: AgentKind, settings: SettingsModel) -> [String] {
        let names = settings.workspace(ws.name)?.subscriptions ?? []
        let subs = settings.settings?.subscriptions ?? []
        return names.filter { n in subs.contains { $0.name == n && $0.agent == kind.id } }
    }

    /// "Runs on claude-work · 82% of 5 h" (ADR 0103 §7): the first of the
    /// Workspace's subscriptions for the Task's agent, as the host picks it.
    static func login(for ws: Workspace, kind: AgentKind, settings: SettingsModel) -> String? {
        guard let name = names(for: ws, kind: kind, settings: settings).first else { return nil }
        return "Runs on \(name) · \(PlanWindow.line(settings.limits(name)))"
    }

    /// "This Workspace's agents get: github, linear · MCP: docs", or nil when it has neither.
    static func line(for ws: Workspace) -> String? {
        var parts: [String] = []
        if !ws.connections.isEmpty { parts.append(ws.connections.map(\.name).joined(separator: ", ")) }
        if !ws.mcp.isEmpty { parts.append("MCP: " + ws.mcp.map(\.name).joined(separator: ", ")) }
        return parts.isEmpty ? nil : "This Workspace's agents get: " + parts.joined(separator: " · ")
    }
}
