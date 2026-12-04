import MuxaV2
import SwiftUI

/// Plan mode, Claude in Chrome for Claude Code, and the Task Loop when the
/// Workspace allows one.
struct TaskAgentSection: View {
    @Binding var draft: TaskDraft
    let workspace: Workspace

    var body: some View {
        Section {
            Toggle("Plan mode", isOn: $draft.plan)
                .accessibilityIdentifier("task.plan")
            if workspace.takesChrome {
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

    var body: some View {
        let fallback = Self.fallback(for: workspace, settings: model.settings, draft: draft)
        let login = fallback.map { Self.line($0, usage: model.settings.limits($0.codex)) }
            ?? Self.login(for: workspace, settings: model.settings)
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
    private func change(_ fallback: CodexFallback.Pick?) -> some View {
        let names = Self.names(for: workspace, settings: model.settings)
        let canFallBack = Self.fallback(for: workspace, settings: model.settings, draft: draft, ignoringChoice: true) != nil
        if canFallBack || names.count > 1, let all = model.settings.workspace(workspace.name)?.subscriptions {
            Menu("Change") {
                if fallback != nil {
                    Button("Start on Claude anyway") { draft.onClaude = true }
                        .accessibilityIdentifier("task.subscription.claude")
                } else {
                    if canFallBack {
                        Button("Start on Codex") { draft.onClaude = false }
                            .accessibilityIdentifier("task.subscription.codex")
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

    /// The Codex login a new Task would start on, by the host's rule. Claude
    /// in Chrome and "Start on Claude anyway" keep it on Claude.
    static func fallback(for ws: Workspace, settings: SettingsModel, draft: TaskDraft,
                         ignoringChoice: Bool = false) -> CodexFallback.Pick? {
        guard !draft.chrome, ignoringChoice || !draft.onClaude, ws.agent?.hasSuffix("codex") != true,
              let s = settings.settings, let sw = settings.workspace(ws.name) else { return nil }
        return CodexFallback.pick(for: sw, in: s, usage: settings.planUsage)
    }

    /// "Codex · chatgpt 12% — Claude logins full until 14:00" (ADR 0113 §4).
    static func line(_ pick: CodexFallback.Pick, usage: SubscriptionUsage?, now: Date = Date()) -> String {
        let window = usage?.windows.first.flatMap { $0.hasReset(now: now) ? nil : $0 }
        let login = window.map { "\(pick.codex) \($0.usedPercent)%" } ?? pick.codex
        let until = pick.claudeFullUntil.formatted(PlanMeter.resetStyle(pick.claudeFullUntil, now: now))
        return "Codex · \(login) — Claude logins full until \(until)"
    }

    /// The Workspace's subscriptions of its agent's kind, in order.
    static func names(for ws: Workspace, settings: SettingsModel) -> [String] {
        let names = settings.workspace(ws.name)?.subscriptions ?? []
        let kind = ws.agent?.hasSuffix("codex") == true ? "codex" : "claude-code"
        let subs = settings.settings?.subscriptions ?? []
        return names.filter { n in subs.contains { $0.name == n && $0.agent == kind } }
    }

    /// "Runs on claude-work · 82% of 5 h" (ADR 0103 §7): the first of the
    /// Workspace's subscriptions for its agent, as the host picks it.
    static func login(for ws: Workspace, settings: SettingsModel) -> String? {
        guard let name = names(for: ws, settings: settings).first else { return nil }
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
