import MuxaV2
import SwiftUI

/// Opens an empty Start Task sheet.
struct NewTaskButton: View {
    @Environment(NextNavigation.self) private var nav
    let id: String
    /// The Workspace the sheet starts with.
    var workspace: String?
    /// The Workspace's host; nil lets Start Task pick (ADR 0109).
    var host: HostRef?

    var body: some View {
        Button("New Task", systemImage: "plus") { nav.newTask = TaskSeed(workspace: workspace, host: host) }
            .accessibilityIdentifier(id)
    }
}

/// Start Task (ADR 0068): a Workspace, a title and a goal, the places, plan
/// mode and a Task Loop, and what the Workspace's agents get. The user
/// stays where they are (ADR 0127).
struct StartTaskSheet: View {
    @Environment(NextModel.self) private var model
    let seed: TaskSeed
    /// The started Task's agent, or nil when the user cancelled.
    var onClose: (MuxaV2.Terminal?) -> Void
    @State private var workspaces: [Workspace]?
    @State private var draft: TaskDraft
    @State private var error: String?
    @State private var starting = false
    /// The host the Task starts on (ADR 0109).
    @State private var host: HostRef?

    init(seed: TaskSeed, onClose: @escaping (MuxaV2.Terminal?) -> Void) {
        self.seed = seed
        self.onClose = onClose
        _draft = State(initialValue: TaskDraft(seed: seed))
    }

    var body: some View {
        NavigationStack {
            PaletteForm {
                if model.showsMarks { hostSection }
                if let ws = current {
                    task(ws)
                    TaskAgentSection(draft: $draft, workspace: ws, thread: joined(ws))
                    TaskPlacesSection(draft: $draft, workspace: ws)
                    TaskToolsSection(draft: $draft, workspace: ws, thread: joined(ws))
                } else if workspaces?.isEmpty == true {
                    Text("The host has no Workspaces. Add one in Get started on the Inbox, or in Settings.")
                        .foregroundStyle(Palette.textSecondary)
                } else if workspaces == nil, error == nil {
                    ProgressView()
                }
                if let error {
                    Text(error).foregroundStyle(Theme.failure).accessibilityIdentifier("task.error")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Task")
            .inlineTitle()
            .toolbar { toolbar }
            .task { await load() }
            .onChange(of: host) { Task { await load() } }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    private var current: Workspace? { workspaces?.first { $0.name == draft.workspace } }

    private func task(_ ws: Workspace) -> some View {
        Section {
            Picker("Workspace", selection: workspaceChoice) {
                ForEach(workspaces ?? []) { Text($0.name).tag($0.name) }
            }
            .accessibilityIdentifier("task.workspace")
            if let thread = joined(ws) {
                LabeledContent("Thread", value: thread.title).accessibilityIdentifier("task.thread")
            } else if !ws.projects.isEmpty {
                Picker("Project", selection: $draft.project) {
                    Text(ws.project(of: draft.repo).map { "\($0.name) (from the repo)" } ?? "None").tag(String?.none)
                    ForEach(ws.projects) { Text($0.name).tag(Optional($0.name)) }
                }
                .accessibilityIdentifier("task.project")
            }
            TextField("Title", text: $draft.title)
                .accessibilityIdentifier("task.title")
            goal
        } footer: {
            if let missing = draft.missing(in: ws) { Text(missing) }
        }
    }

    private var goal: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 12) {
            Text("Goal").accessibilityHidden(true)
            // Return does nothing here, as in the Title: Start starts the Task.
            MessageField("", text: $draft.goal, lines: 1...4) {}
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("Goal")
                .accessibilityIdentifier("task.goal")
        }
        #else
        TextField("Goal", text: $draft.goal, axis: .vertical)
            .lineLimit(1...4)
            .accessibilityIdentifier("task.goal")
        #endif
    }

    private var workspaceChoice: Binding<String> {
        Binding(
            get: { draft.workspace },
            set: { name in
                if let ws = workspaces?.first(where: { $0.name == name }) { draft.choose(ws) }
            })
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { onClose(nil) }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Start") { Task { await start() } }
                .disabled(starting || current.map { draft.missing(in: $0) != nil } ?? true)
                .accessibilityIdentifier("task.start")
        }
    }

    /// The host row: shown while several hosts are connected.
    private var hostSection: some View {
        Section {
            Picker("Host", selection: $host) {
                ForEach(model.shown.filter(\.isConnected), id: \.key) { c in
                    Text(model.title(c.key)).tag(Optional(c.key))
                }
            }
            .accessibilityIdentifier("task.host")
        }
    }

    private func load() async {
        if host == nil { host = seed.host ?? model.lastStartHost ?? model.scope?.key }
        workspaces = nil
        error = nil
        do {
            let list = try await model.workspaces(on: host)
            workspaces = list
            let pick = list.first { $0.name.lowercased() == seed.workspace?.lowercased() } ?? list.first
            if let pick { draft.choose(pick) }
            if let project = seed.project, pick?.projects.contains(where: { $0.name == project }) == true { draft.project = project }
        } catch {
            self.error = NextModel.describe(error)
        }
    }

    /// The seed's Thread, while the form still points at its host and Workspace.
    private func joined(_ ws: Workspace) -> WorkThread? {
        guard let thread = seed.thread, thread.workspace == ws.name, seed.host == nil || host == seed.host else { return nil }
        return thread
    }

    private func start() async {
        guard let ws = current else { return }
        starting = true
        defer { starting = false }
        do {
            error = nil
            var request = draft.request(in: ws, thread: joined(ws))
            request.host = host
            if request.thread == nil { request.project = draft.project }
            onClose(try await model.startTask(request))
        } catch {
            self.error = NextModel.describe(error)
        }
    }
}
