import MuxaV2
import SwiftUI

/// Settings › Library (ADR 0112): the folder every login and both agents
/// read their instructions, skills and memory from, and its git sync. Shown
/// only when the host sends it; an older host sends none.
struct LibrarySettings: View {
    @Environment(NextModel.self) private var model
    @State private var path = ""
    @State private var error: String?

    var body: some View {
        let lib = model.settings.settings?.library ?? SettingsLibrary()
        SettingsPage {
            folder(lib)
            if lib.exists {
                sync(lib)
                Section {
                    LibraryInstructionsEditor(saved: lib.instructions, ops: { [.libraryInstructionsSet(text: $0)] },
                                              id: "library.instructions")
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Every agent of every Workspace gets these, on every login. A Workspace adds its own on its Agent page.")
                }
                skills(lib)
                memory(lib)
            }
            SaveError(text: error, id: "library.error")
        }
        .navigationTitle("Library")
        .inlineTitle()
        .task(id: model.settings.settings?.revision) { path = model.settings.settings?.library?.path ?? "" }
    }

    private func folder(_ lib: SettingsLibrary) -> some View {
        Section {
            HStack {
                TextField("Folder", text: $path, prompt: Text(SettingsLibrary.defaultPath))
                    .labelsHidden()
                    .monospaced()
                    .plainEntry()
                    .accessibilityIdentifier("library.path")
                if Lines.trimmed(path) != lib.path {
                    Button("Save") {
                        let change = Lines.optional(path).map(FieldChange.set) ?? .clear
                        save([.libraryUpdate(path: change)])
                    }
                    .accessibilityIdentifier("library.path.save")
                }
            }
            if !lib.exists {
                Label("The folder does not exist. The Library is off until it does.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Theme.attention)
                    .accessibilityIdentifier("library.missing")
                Button("Create Folder", systemImage: "folder.badge.plus") { save([.libraryUpdate(create: true)]) }
                    .disabled(model.settings.saving || model.settings.readOnly)
                    .accessibilityIdentifier("library.create")
            }
        } header: {
            Text("Folder")
        } footer: {
            Text("One folder of instructions, rules, skills and memory. Every login and both Claude Code and Codex read it. "
                + "Empty goes back to the default.")
        }
    }

    private func sync(_ lib: SettingsLibrary) -> some View {
        Section {
            // A closure, not `set: save`: see ClaudeConnectorsToggle.
            Toggle("Sync with remote", isOn: Binding(
                get: { lib.remoteSync },
                set: { on in save([.libraryUpdate(remoteSync: on)]) }))
                .disabled(model.settings.saving || model.settings.readOnly)
                .accessibilityIdentifier("library.sync")
            LabeledContent("Remote", value: lib.remote ?? "none")
                .accessibilityIdentifier("library.remote")
            if lib.remote != nil {
                Text(LibraryText.sync(lib))
                    .font(.callout)
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("library.syncstate")
                Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { save([.librarySync]) }
                    .disabled(model.settings.saving || model.settings.readOnly)
                    .accessibilityIdentifier("library.syncnow")
            }
            ForEach(lib.problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(Theme.attention)
                    .accessibilityIdentifier("library.problem")
            }
        } header: {
            Text("Sync")
        } footer: {
            Text("The host commits memory, pulls and pushes every 15 minutes. "
                + "The remote must be private: memory holds what agents learned about your work.")
        }
    }

    private func skills(_ lib: SettingsLibrary) -> some View {
        Section {
            if lib.skills.isEmpty {
                Text("No skills yet.").foregroundStyle(Palette.textSecondary)
            }
            ForEach(lib.skills) { skill in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(skill.name).monospaced().foregroundStyle(Palette.text)
                        Spacer()
                        StateTag(text: LibraryText.scope(skill))
                    }
                    if !skill.description.isEmpty {
                        Text(skill.description).font(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    Text(LibraryText.agents(skill)).font(.caption).foregroundStyle(Palette.textTertiary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("library.skill.\(skill.name)")
            }
        } header: {
            Text("Skills")
        } footer: {
            Text("Add a skill as a folder with a SKILL.md in the Library, on the host.")
        }
    }

    private func memory(_ lib: SettingsLibrary) -> some View {
        Section {
            if lib.workspaces.isEmpty {
                Text("No memory yet.").foregroundStyle(Palette.textSecondary)
            }
            ForEach(lib.workspaces) { w in
                VStack(alignment: .leading, spacing: 3) {
                    Text(w.workspace).foregroundStyle(Palette.text)
                    Text(LibraryText.memory(w))
                        .font(.caption)
                        .foregroundStyle(w.memoryLines > SettingsLibrary.memoryLinesRead ? Theme.attention : Palette.textSecondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("library.memory.\(w.workspace)")
            }
        } header: {
            Text("Memory")
        } footer: {
            Text("What Claude's agents remember, by Workspace. Agents read the first 200 lines of MEMORY.md.")
        }
    }

    private func save(_ ops: [SettingsOp]) {
        Task { error = await model.settings.save(ops) }
    }
}
