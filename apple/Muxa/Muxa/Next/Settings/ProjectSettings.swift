import MuxaV2
import SwiftUI

/// The Workspace's Projects (ADR 0126). A repo without one starts a Project with one tap.
struct ProjectsSection: View {
    @Environment(NextModel.self) private var model
    let workspace: SettingsWorkspace
    @Binding var editing: ProjectDraft?
    let save: (SettingsOp) -> Void

    var body: some View {
        Section {
            ForEach(workspace.projects) { p in
                Button { editing = ProjectDraft(p) } label: { row(p) }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("project.\(p.name)")
            }
            ForEach(freeRepos, id: \.self) { repo in
                Button("New Project from \(repo)", systemImage: "folder.badge.plus") {
                    save(.projectAdd(workspace: workspace.name, project: ProjectSpec(name: ProjectDraft.name(of: repo), repos: [repo])))
                }
                .accessibilityIdentifier("project.from.\(repo)")
            }
            Button("New Project", systemImage: "plus") { editing = ProjectDraft() }
                .accessibilityIdentifier("project.add")
        } header: {
            Text("Projects")
        } footer: {
            Text("A Project groups Threads and keeps its own memory. Its agents read the Workspace's memory too, but no other Project's.")
        }
    }

    /// Repos without a Project whose name is free.
    private var freeRepos: [String] {
        let taken = Set(workspace.projects.flatMap(\.repos)), names = Set(workspace.projects.map { $0.name.lowercased() })
        return (model.settings.usage[workspace.name]?.repos ?? [])
            .filter { !taken.contains($0) && !names.contains(ProjectDraft.name(of: $0).lowercased()) }
    }

    private func row(_ p: ProjectSpec) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(p.name).font(.body.weight(.semibold)).foregroundStyle(Palette.text)
            if let text = p.description {
                Text(text).font(.callout).foregroundStyle(Palette.textSecondary).lineLimit(2)
            }
            Text(p.repos.isEmpty ? "No repo" : p.repos.joined(separator: ", "))
                .font(.caption).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

struct ProjectDraft: Identifiable {
    var existing: String?
    var name = ""
    var description = ""
    var repos: Set<String> = []
    var id: String { existing ?? "+" }

    init() {}

    init(_ p: ProjectSpec) {
        existing = p.name
        name = p.name
        description = p.description ?? ""
        repos = Set(p.repos)
    }

    /// A Project's name holds no slash: it is a folder in the Library.
    static func name(of repo: String) -> String { repo.replacingOccurrences(of: "/", with: "-") }

    func spec() -> ProjectSpec? {
        guard let name = Lines.optional(name) else { return nil }
        return ProjectSpec(name: name, description: Lines.optional(description), repos: repos.sorted())
    }
}

struct ProjectEditor: View {
    @Environment(NextModel.self) private var model
    let workspace: SettingsWorkspace
    @State private var draft: ProjectDraft

    init(workspace: SettingsWorkspace, draft: ProjectDraft) {
        self.workspace = workspace
        _draft = State(initialValue: draft)
    }

    var body: some View {
        SettingsEditor(
            title: draft.existing ?? "New Project", ops: ops,
            remove: draft.existing.map {
                (.projectRemove(workspace: workspace.name, name: $0),
                 "Its Threads and its memory stay. Agents started later use the Workspace's memory.")
            }
        ) {
            Section {
                if draft.existing == nil {
                    TextField("Name, e.g. Accounting", text: $draft.name).accessibilityIdentifier("project.name")
                }
                TextField("What it is about", text: $draft.description, axis: .vertical)
                    .lineLimit(1...4)
                    .accessibilityIdentifier("project.description")
            } footer: {
                Text("The Workspace Bot reads the description to choose a Project.")
            }
            if !repos.isEmpty {
                Section("Repos") {
                    ForEach(repos, id: \.self) { repo in
                        Toggle(repo, isOn: Binding(
                            get: { draft.repos.contains(repo) },
                            set: { on in if on { draft.repos.insert(repo) } else { draft.repos.remove(repo) } }))
                            .accessibilityIdentifier("project.repo.\(repo)")
                    }
                }
            }
        }
    }

    /// The Project's own repos, and those no other Project has.
    private var repos: [String] {
        let others = Set(workspace.projects.filter { $0.name != draft.existing }.flatMap(\.repos))
        let own = workspace.projects.first { $0.name == draft.existing }?.repos ?? []
        let known = model.settings.usage[workspace.name]?.repos ?? []
        return (known + own.filter { !known.contains($0) }).filter { !others.contains($0) }
    }

    private func ops() -> [SettingsOp]? {
        guard let spec = draft.spec() else { return nil }
        return [draft.existing == nil
            ? .projectAdd(workspace: workspace.name, project: spec)
            : .projectUpdate(workspace: workspace.name, project: spec)]
    }
}
