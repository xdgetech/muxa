import MuxaV2
import SwiftUI

/// A Workspace's part of the Library (ADR 0112): its folder there, whether
/// Claude's memory is shared, and the instructions only its agents get.
struct WorkspaceLibrarySection: View {
    @Environment(NextModel.self) private var model
    let workspace: SettingsWorkspace
    @State private var folder: String
    @State private var error: String?

    init(workspace: SettingsWorkspace) {
        self.workspace = workspace
        _folder = State(initialValue: workspace.library ?? "")
    }

    var body: some View {
        let lib = model.settings.settings?.library
        Section {
            HStack {
                TextField("Folder in the Library", text: $folder, prompt: Text(workspace.name))
                    .monospaced()
                    .plainEntry()
                    .accessibilityIdentifier("ws.library.folder")
                if Lines.optional(folder) != workspace.library {
                    Button("Save") {
                        let name = Lines.optional(folder)
                        let change = name == nil || name == workspace.name ? FieldChange<String>.clear : .set(name ?? "")
                        save([.workspaceUpdate(workspace: workspace.name, library: change)])
                    }
                    .accessibilityIdentifier("ws.library.folder.save")
                }
            }
            // A closure, not `set: save`: see ClaudeConnectorsToggle.
            Toggle("Shared memory", isOn: Binding(
                get: { workspace.sharedMemory },
                set: { on in save([.workspaceUpdate(workspace: workspace.name, sharedMemory: on)]) }))
                .disabled(model.settings.readOnly || model.settings.saving)
                .accessibilityIdentifier("ws.library.memory")
            if lib?.exists == true {
                LibraryInstructionsEditor(
                    // No part in the Library yet reads as empty; an unreadable file stays nil.
                    saved: lib?.workspace(workspace.name).map(\.instructions) ?? "",
                    ops: { [.libraryInstructionsSet(workspace: workspace.name, text: $0)] },
                    id: "ws.library.instructions")
            }
            SaveError(text: error, id: "ws.library.error")
        } header: {
            Text("Library")
        } footer: {
            Text(footer(lib))
        }
        .onChange(of: workspace.library) { _, new in folder = new ?? "" }
    }

    private func footer(_ lib: SettingsLibrary?) -> String {
        guard lib?.exists == true else { return "The host has no Library yet. Create it in Settings › Library." }
        let memory = workspace.sharedMemory
            ? "Claude's memory of this Workspace is in the Library, the same on every login."
            : "Each login keeps its own memory of this Workspace."
        return "Its folder is workspaces/\(workspace.libraryFolder). \(memory) "
            + "The instructions above go only to this Workspace's agents, after yours."
    }

    private func save(_ ops: [SettingsOp]) {
        Task { error = await model.settings.save(ops) }
    }
}

/// The fallback of ADR 0113: new Tasks start on Codex while every Claude
/// login of the Workspace is full. Also says where its Bots run (ADR 0114).
struct WorkspaceFallbackSection: View {
    @Environment(NextModel.self) private var model
    let workspace: SettingsWorkspace
    @State private var command: String
    @State private var error: String?

    let primary: AgentKind

    init(workspace: SettingsWorkspace, primary: AgentKind) {
        self.workspace = workspace
        self.primary = primary
        _command = State(initialValue: workspace.agent.fallbackCommand ?? "")
    }

    var body: some View {
        let target = primary.other
        let on = workspace.agent.fallback == target.id
        let primaryName = primary == .claude ? "Claude" : primary.name
        Section {
            // A closure, not `set: save`: see ClaudeConnectorsToggle.
            Toggle("Fall back to \(target.name)", isOn: Binding(
                get: { on },
                set: { new in
                    save([.workspaceUpdate(workspace: workspace.name,
                                           fallback: new ? .set(target.id) : .clear, fallbackCommand: new ? .keep : .clear)])
                }))
                .disabled(model.settings.readOnly || model.settings.saving)
                .accessibilityIdentifier("ws.fallback")
            if on {
                HStack {
                    TextField("\(target.name) command", text: $command, prompt: Text(target.command))
                        .monospaced()
                        .plainEntry()
                        .accessibilityIdentifier("ws.fallback.command")
                    if Lines.optional(command) != workspace.agent.fallbackCommand {
                        Button("Save") {
                            let change = Lines.optional(command).map(FieldChange.set) ?? .clear
                            save([.workspaceUpdate(workspace: workspace.name, fallbackCommand: change)])
                        }
                        .accessibilityIdentifier("ws.fallback.command.save")
                    }
                }
            }
            if (primary == .codex || on), let bots = workspace.botsOnCodex { botsLines(bots) }
            SaveError(text: error, id: "ws.fallback.error")
        } header: {
            Text("Agent fallback")
        } footer: {
            Text(hasLogin(target)
                ? "When eligible \(primaryName) logins reach 95%, new tasks can use \(target.name)."
                : "Needs a \(target.name) subscription in this Workspace’s list.")
        }
        .onChange(of: workspace.agent.fallbackCommand) { _, new in command = new ?? "" }
    }

    @ViewBuilder
    private func botsLines(_ bots: BotsOnCodex) -> some View {
        let onCodex = primary == .codex ? "New Bot chats use Codex." : "Its Bots fall back to Codex too."
        Label(bots.runs ? onCodex : "Its Bots stay on Claude: \(bots.why ?? "the host says so").",
              systemImage: bots.runs ? "checkmark.circle" : "info.circle")
            .font(.callout)
            .foregroundStyle(Palette.textSecondary)
            .accessibilityIdentifier("ws.fallback.bots")
        if !bots.notApplied.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                Text("Bot rules Codex does not apply").font(.caption.weight(.semibold)).foregroundStyle(Theme.attention)
                ForEach(bots.notApplied, id: \.self) { Text($0).font(.caption).foregroundStyle(Palette.textSecondary) }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("ws.fallback.notapplied")
        }
    }

    private func hasLogin(_ target: AgentKind) -> Bool {
        let subs = model.settings.settings?.subscriptions ?? []
        return workspace.subscriptions.contains { n in subs.contains { $0.name == n && $0.agent == target.id } }
    }

    private func save(_ ops: [SettingsOp]) {
        Task { error = await model.settings.save(ops) }
    }
}
