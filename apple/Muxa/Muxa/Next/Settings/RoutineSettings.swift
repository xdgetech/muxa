import MuxaV2
import SwiftUI

/// The Routines of the Workspace's `.muxa/routines.toml`, also while the
/// Routines gate is off.
struct WorkspaceRoutinesForm: View {
    let workspace: SettingsWorkspace
    @State private var editing: RoutineDraft?

    var body: some View {
        SettingsPage { sections }
            .sheet(item: $editing) { RoutineEditor(workspace: workspace.name, draft: $0) }
    }

    @ViewBuilder
    private var sections: some View {
        if let problem = workspace.routinesProblem {
            Section {
                Text("routines.toml cannot be used as it is: \(problem)")
                    .font(.callout)
                    .foregroundStyle(Theme.failure)
            }
        }
        Section {
            ForEach(workspace.routines) { r in
                Button { editing = RoutineDraft(r) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(r.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
                            Spacer()
                            if !r.spec.enabled { StateTag(text: "off") }
                        }
                        Text(Self.when(r.spec) + (r.spec.bot.map { " · \($0)" } ?? ""))
                            .font(.caption)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.routine.\(r.name)")
            }
            Button("Add Routine", systemImage: "plus") { editing = RoutineDraft() }
                .accessibilityIdentifier("routine.add")
        } header: {
            Text("Routines")
        } footer: {
            if !workspace.routinesEnabled { Text("Routines are not allowed in this Workspace: none runs. Allow them in General.") }
        }
    }

    static func when(_ r: RoutineSpec) -> String {
        if r.on == "review" { return "On review" }
        let zone = r.timezone.map { " · \($0)" } ?? ""
        if let at = r.at { return "Daily at \(at)\(zone)" }
        if let cron = r.schedule { return "\(cron)\(zone)" }
        return "Only on Run now"
    }
}

struct RoutineDraft: Identifiable {
    enum Timing: String, CaseIterable, Identifiable {
        case manual = "Run now only", daily = "Daily at", cron = "Cron"
        /// Each time a Task of the Workspace asks for review (ADR 0084).
        case review = "On review"
        var id: Self { self }
    }

    var existing: RoutineSpec?
    var name = ""
    var timing = Timing.daily
    var at = "09:00"
    var cron = "0 8 * * 1-5"
    var timezone = TimeZone.current.identifier
    var worker = ""
    var file = ""
    var text = ""
    /// The file's content as read; nil when it could not be read.
    var readText: String?
    var enabled = true
    var items = ""
    /// Empty: no Bot.
    var bot = ""
    var readOnly = false
    /// The label its Inbox items carry (ADR 0118). Empty: none.
    var category = ""
    var id: String { existing?.name ?? "+" }

    init() {}

    init(_ r: SettingsRoutine) {
        let s = r.spec
        existing = s
        name = s.name
        timing = s.on == "review" ? .review : s.at != nil ? .daily : s.schedule != nil ? .cron : .manual
        at = s.at ?? at
        cron = s.schedule ?? cron
        timezone = s.timezone ?? timezone
        worker = s.worker ?? ""
        file = s.instructions
        text = r.instructionsText ?? ""
        readText = r.instructionsText
        enabled = s.enabled
        items = s.items.map(String.init) ?? ""
        bot = s.bot ?? ""
        readOnly = s.readOnly
        category = s.category ?? ""
    }

    func spec() -> RoutineSpec? {
        guard let name = Lines.optional(name) else { return nil }
        let file = Lines.optional(file) ?? "routines/\(name).md"
        var s = existing ?? RoutineSpec(name: name, instructions: file)
        s.name = name
        s.instructions = file
        s.at = timing == .daily ? Lines.optional(at) : nil
        s.schedule = timing == .cron ? Lines.optional(cron) : nil
        s.timezone = [.manual, .review].contains(timing) ? nil : Lines.optional(timezone)
        s.on = timing == .review ? "review" : nil
        s.worker = Lines.optional(worker)
        s.enabled = enabled
        s.items = UInt32(Lines.trimmed(items))
        s.bot = Lines.optional(bot)
        s.readOnly = readOnly
        // `""` removes a category the host has; nil sends none.
        s.category = Lines.optional(category) ?? (existing?.category == nil ? nil : "")
        return s
    }
}

/// Adds or changes a Routine: when it runs, who runs it, and its instructions.
struct RoutineEditor: View {
    @Environment(NextModel.self) private var nextModel
    @Environment(\.settingsHost) private var settingsHost
    private var settings: SettingsModel { nextModel.settings(on: settingsHost) }
    let workspace: String
    @State private var draft: RoutineDraft

    init(workspace: String, draft: RoutineDraft) {
        self.workspace = workspace
        _draft = State(initialValue: draft)
    }

    var body: some View {
        SettingsEditor(
            title: draft.existing?.name ?? "New Routine", ops: ops,
            remove: draft.existing.map {
                (.routineRemove(workspace: workspace, name: $0.name), "Its instruction file stays in .muxa/.")
            }
        ) {
            Section {
                if draft.existing == nil {
                    TextField("Name, e.g. morning-brief", text: $draft.name)
                        .plainEntry()
                        .accessibilityIdentifier("routine.name")
                }
                Toggle("Enabled", isOn: $draft.enabled)
                    .accessibilityIdentifier("routine.enabled")
            }
            schedule
            Section {
                // A Bot's Routine runs with its Workspace's access; its worker is ignored (ADR 0087).
                if draft.bot.isEmpty {
                    Picker("Worker", selection: $draft.worker) {
                        Text("The Workspace's agent").tag("")
                        ForEach(settings.settings?.workers ?? []) { Text($0.name).tag($0.name) }
                    }
                    .accessibilityIdentifier("routine.worker")
                } else {
                    LabeledContent("Runs with", value: "\(workspace)'s access")
                        .accessibilityIdentifier("routine.access")
                }
                TextField("Items per run, 1 to 50 (default 10)", text: $draft.items)
                    .numberEntry()
                    .accessibilityIdentifier("routine.items")
                category
            }
            Section {
                Picker("Bot", selection: $draft.bot) {
                    Text("None").tag("")
                    ForEach(settings.workspace(workspace)?.bots ?? []) { Text($0.name).tag($0.name) }
                }
                .accessibilityIdentifier("routine.bot")
                Toggle("Read only", isOn: $draft.readOnly)
                    .accessibilityIdentifier("routine.readonly")
            } footer: {
                Text("A Bot's Routine starts from the Bot's soul and memory. Read only: Claude Code may not edit files in this Workspace's repos.")
            }
            instructions
        }
    }

    private var schedule: some View {
        Section {
            Picker("Runs", selection: $draft.timing) {
                ForEach(RoutineDraft.Timing.allCases) { Text($0.rawValue).tag($0) }
            }
            .accessibilityIdentifier("routine.timing")
            switch draft.timing {
            case .manual, .review: EmptyView()
            case .daily:
                TextField("HH:MM", text: $draft.at)
                    .monospaced()
                    .plainEntry()
                    .accessibilityIdentifier("routine.at")
            case .cron:
                TextField("minute hour day month weekday", text: $draft.cron)
                    .monospaced()
                    .plainEntry()
                    .accessibilityIdentifier("routine.cron")
            }
            if ![.manual, .review].contains(draft.timing) {
                TextField("Time zone, e.g. Europe/Berlin", text: $draft.timezone)
                    .plainEntry()
                    .accessibilityIdentifier("routine.timezone")
            }
        } header: {
            Text("Schedule")
        } footer: {
            switch draft.timing {
            case .cron: Text("*/30 9-18 * * 1-5 runs every 30 minutes on weekdays. Runs are at least 15 minutes apart. Sunday is 0 or 7.")
            case .review: Text("Runs each time a Task of this Workspace asks for review.")
            case .manual, .daily: EmptyView()
            }
        }
    }

    /// A free label; the ones already in use are offered (ADR 0118).
    private var category: some View {
        HStack {
            TextField("Category, e.g. News", text: $draft.category)
                .plainEntry()
                .accessibilityIdentifier("routine.category")
            if !usedCategories.isEmpty {
                Menu {
                    ForEach(usedCategories, id: \.self) { c in Button(c) { draft.category = c } }
                } label: {
                    Image(systemName: "chevron.down.circle").accessibilityLabel("Categories in use")
                }
                .fixedSize()
                .accessibilityIdentifier("routine.category.used")
            }
        }
    }

    private var usedCategories: [String] {
        let routines = (settings.settings?.workspaces ?? []).flatMap(\.routines).compactMap(\.spec.category)
        let items = (nextModel.inbox.items + nextModel.inbox.done).compactMap(\.category)
        return Array(Set(routines + items)).filter { $0 != Lines.trimmed(draft.category) }.sorted()
    }

    private var instructions: some View {
        Section {
            TextField("routines/\(Lines.optional(draft.name) ?? "name").md", text: $draft.file)
                .monospaced()
                .plainEntry()
                .accessibilityIdentifier("routine.file")
            TextEditor(text: $draft.text)
                .font(.system(.callout, design: .monospaced))
                .frame(minHeight: 180)
                .scrollContentBackground(.hidden)
                .accessibilityIdentifier("routine.instructions")
        } header: {
            Text("Instructions")
        } footer: {
            Text("A Markdown file in .muxa/, read on every run. At most 12 KiB.")
        }
    }

    private func ops() -> [SettingsOp]? {
        guard let spec = draft.spec() else { return nil }
        // An unchanged text is not sent, so a file the host could not read stays as it is.
        let text = draft.existing != nil && draft.text == (draft.readText ?? "") ? nil : draft.text
        return draft.existing == nil
            ? [.routineAdd(workspace: workspace, routine: spec, instructionsText: text)]
            : [.routineUpdate(workspace: workspace, routine: spec, instructionsText: text)]
    }
}
