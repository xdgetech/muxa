import MuxaV2
import SwiftUI

/// How the Library's facts read on its page, a Workspace's page and the index.
enum LibraryText {
    /// `on`, `off`, or the count of problems.
    static func summary(_ lib: SettingsLibrary) -> String {
        guard lib.exists else { return "off" }
        switch lib.problems.count {
        case 0: return "on"
        case 1: return "1 problem"
        default: return "\(lib.problems.count) problems"
        }
    }

    /// Claude Code always loads a skill; Codex lists it or finds it by an index.
    static func agents(_ skill: LibrarySkill) -> String {
        skill.codex == "index" ? "Claude, and Codex: by index" : "Claude and Codex"
    }

    static func scope(_ skill: LibrarySkill) -> String {
        skill.workspace.map { "\($0) only" } ?? "Yours, every Workspace"
    }

    /// `5 files · 14 KB · MEMORY.md 186 of 200 lines`.
    static func memory(_ w: LibraryWorkspace) -> String {
        let files = w.memoryFiles == 1 ? "1 file" : "\(w.memoryFiles) files"
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: w.memoryBytes), countStyle: .file)
        return "\(files) · \(size) · MEMORY.md \(w.memoryLines) of \(SettingsLibrary.memoryLinesRead) lines"
    }

    /// `Synced 10 min ago · 1 to push · 0 to pull`, or that it never synced.
    static func sync(_ lib: SettingsLibrary, now: Date = .now) -> String {
        let when = lib.lastSync.map { "Synced " + RelativeDateTimeFormatter().localizedString(for: $0, relativeTo: now) }
            ?? "Not synced yet"
        return "\(when) · \(lib.ahead) to push · \(lib.behind) to pull"
    }
}

/// One instruction file of the Library: the user's or a Workspace's. Save
/// replaces the whole file; the host takes at most 16 KiB.
struct LibraryInstructionsEditor: View {
    @Environment(NextModel.self) private var model
    /// The file as the host read it; nil when it cannot be read.
    let saved: String?
    /// The ops that save `text`.
    let ops: (String) -> [SettingsOp]
    let id: String
    @State private var text = ""
    @State private var error: String?

    private var bytes: Int { text.utf8.count }
    private var tooLong: Bool { bytes > SettingsLibrary.instructionsLimit }

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.callout, design: .monospaced))
            .frame(minHeight: 120)
            .scrollContentBackground(.hidden)
            .accessibilityIdentifier(id)
            .task(id: saved) { text = saved ?? "" }
        HStack {
            Text(saved == nil ? "The file cannot be read. Save replaces it."
                : "\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .memory)) of 16 KiB")
                .font(.caption)
                .foregroundStyle(tooLong ? Theme.failure : Palette.textTertiary)
                .monospacedDigit()
            Spacer()
            if text != (saved ?? "") {
                Button("Save") { Task { error = await model.settings.save(ops(text)) } }
                    .disabled(tooLong || model.settings.saving || model.settings.readOnly)
                    .accessibilityIdentifier("\(id).save")
            }
        }
        SaveError(text: error, id: "\(id).error")
    }
}

/// What a login shares through the Library and what stays its own (ADR 0112),
/// and the one-time import of what it has.
struct SubscriptionLibrarySection: View {
    @Environment(NextModel.self) private var model
    let name: String
    @State private var error: String?
    @State private var imported = false

    var body: some View {
        let lib = model.settings.settings?.library
        Section {
            Label("Shared from the Library: instructions, skills, memory", systemImage: "books.vertical")
            Label("Only in this login: sign-in, connectors, MCP, settings, hooks, history", systemImage: "person.crop.circle")
            Button("Bring In Memory and Skills", systemImage: "square.and.arrow.down") { bringIn() }
                .disabled(lib?.exists != true || model.settings.saving || model.settings.readOnly)
                .accessibilityIdentifier("sub.library.import")
            if imported {
                Text("Copied into the Library. The login is unchanged.")
                    .foregroundStyle(Palette.textSecondary)
                    .accessibilityIdentifier("sub.library.imported")
            }
            SaveError(text: error, id: "sub.library.error")
        } header: {
            Text("Library")
        } footer: {
            Text(lib?.exists == true
                ? "Copies this login's memory, skills, rules and instructions into the Library, once. "
                    + "A name the Library has already gets -\(name). Credentials, settings, hooks and plugins stay in the login."
                : "Create the Library in Settings first.")
        }
        .font(.callout)
        .accessibilityIdentifier("sub.library")
    }

    private func bringIn() {
        Task {
            error = await model.settings.save([.libraryImport(subscription: name)])
            imported = error == nil
        }
    }
}
