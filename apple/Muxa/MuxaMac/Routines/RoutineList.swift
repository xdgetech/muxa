import MuxaV2
import SwiftUI

/// The left column: the Routines in Failed, Running and Paused, then the
/// Workspaces whose Routines are turned off, and what cannot be read.
struct RoutineList: View {
    @Environment(NextModel.self) private var model
    @Binding var selected: String?
    let current: Routine?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(RoutineGroup.allCases, id: \.self) { group in
                    let rows = model.routines.filter { $0.group == group }
                    if !rows.isEmpty {
                        SectionLabel(title: group.title, count: rows.count, color: group.color)
                            .padding(.horizontal, 8)
                            .padding(.top, 8)
                            .padding(.bottom, 4)
                        ForEach(rows) { r in
                            RoutineListRow(routine: r, selected: r.id == current?.id) { selected = r.id }
                        }
                    }
                }
                if model.routines.isEmpty && model.routinesOff.isEmpty && model.routineProblems.isEmpty {
                    empty
                }
                RoutinesOffSection()
                problems
                if let error = model.requestError {
                    Text(error).font(.system(size: 12)).foregroundStyle(Palette.late).padding(8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
        }
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("No Routines").font(.system(size: 13, weight: .semibold))
            Text("Add one to a Workspace in Settings (\(Shortcut.settings.display)).")
                .font(.system(size: 12))
                .foregroundStyle(Palette.textTertiary)
        }
        .padding(8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("routines.empty")
    }

    @ViewBuilder
    private var problems: some View {
        if !model.routineProblems.isEmpty {
            SectionLabel(title: "Cannot read", count: model.routineProblems.count, color: Palette.late)
                .padding(.horizontal, 8)
                .padding(.top, 14)
                .padding(.bottom, 4)
            ForEach(model.routineProblems, id: \.workspace) { p in
                VStack(alignment: .leading, spacing: 2) {
                    Text(p.workspace).fontWeight(.medium)
                    Text(p.reason).font(.system(size: 12)).foregroundStyle(Palette.late)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// A 48 pt row: the name over `workspace · when`.
struct RoutineListRow: View {
    let routine: Routine
    /// Its host, in the Bots list of every host: the row carries its mark.
    var hosted: HostRoutine?
    let selected: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(routine.name).font(.system(size: 13.5, weight: .medium)).foregroundStyle(Palette.text)
                    RowHostMark(id: hosted?.id)
                }
                Text("\(routine.owner) · \(routine.timing)")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textTertiary)
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .selectableRow(selected)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(routine.group == .paused ? 0.6 : 1)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(RoutineElement(routine: routine, hosted: hosted))
    }
}

private struct RoutineElement: ViewModifier {
    let routine: Routine
    let hosted: HostRoutine?

    func body(content: Content) -> some View {
        if let hosted { content.routineElement(hosted) } else { content.routineElement(routine) }
    }
}

/// `TURNED OFF`: Workspaces whose `.muxa/routines.toml` has Routines but
/// whose gate is off, so none runs. Turn on opens the gate.
struct RoutinesOffSection: View {
    @Environment(NextModel.self) private var model
    @State private var turning: String?
    /// Every shown host's, each with its mark (ADR 0109, addendum 2); else the scope host's.
    var everyHost = false

    var body: some View {
        let offs = everyHost
            ? model.shown.flatMap { c in c.routinesOff.map { (id: "\(c.key.stable)|\($0.workspace)", host: Optional(c.key), off: $0) } }
            : model.routinesOff.map { (id: $0.workspace, host: model.scope?.key, off: $0) }
        if !offs.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(title: "Turned off", count: offs.count)
                    .padding(.horizontal, 8)
                    .padding(.bottom, 2)
                ForEach(offs, id: \.id) { card($0.off, host: $0.host) }
            }
            .padding(.top, 10)
            .overlay(alignment: .top) { Rectangle().fill(Palette.border).frame(height: 1) }
            .padding(.top, 10)
        }
    }

    private func card(_ off: RoutinesOff, host: HostRef?) -> some View {
        let id = host.map { model.qualify(off.workspace, $0) } ?? off.workspace
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(off.workspace).fontWeight(.medium)
                    if let host, everyHost, model.showsMarks { HostMark(text: model.mark(host)) }
                }
                Text("\(off.count) \(off.count == 1 ? "Routine" : "Routines") in .muxa/routines.toml · none run")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.textTertiary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button("Turn on") {
                turning = id
                Task {
                    await model.turnOnRoutines(in: off.workspace, on: host)
                    turning = nil
                }
            }
            .buttonStyle(ActionButtonStyle(kind: .primary, compact: true))
            .disabled(turning != nil || model.isStaleHost(host))
            .accessibilityIdentifier("routines.on.\(id)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .frame(minHeight: 48)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Palette.border))
    }
}
