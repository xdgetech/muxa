import MuxaV2
import SwiftUI

extension ThreadPlan {
    /// The button that lets it go on; nil when it does not wait for the user.
    var answer: String? {
        if isProposed { return "Approve Plan" }
        return isAsking ? "Continue" : nil
    }

    var stateTitle: String {
        switch state {
        case "proposed": "Waits for your approval"
        case "active": "Running"
        case "asking": "Asks you"
        case "stopped": "Stopped"
        case "done": "All steps accepted"
        default: state
        }
    }
}

extension PlanStep {
    var stateTitle: String {
        switch state {
        case "waiting": "waiting"
        case "working": "working"
        case "review": "Bot reviews"
        case "failed": "failed"
        case "user": "your review"
        case "accepted": "accepted"
        default: state
        }
    }

    var color: Color {
        switch state {
        case "working", "review": Theme.connected
        case "failed": Theme.failure
        case "user": Palette.accent
        case "accepted": Theme.done
        default: Palette.textTertiary
        }
    }

    var placeTitle: String {
        guard let repo = place.repo else { return "reads every repo" }
        return place.branch.map { "\(repo) · \($0)" } ?? "reads \(repo)"
    }
}

/// A Thread's plan (ADR 0125): why it waits, and its steps with their goals.
struct PlanSteps: View {
    let plan: ThreadPlan
    @State private var open: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(plan.stateTitle)
                .font(.system(size: 13))
                .foregroundStyle(Palette.textSecondary)
                .accessibilityIdentifier("plan.state")
            if let why = plan.why { markdown(why) }
            if let summary = plan.summary { markdown(summary) }
            ForEach(Array(plan.steps.enumerated()), id: \.element.id) { step($0.offset + 1, $0.element) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ number: Int, _ s: PlanStep) -> some View {
        let shown = open.contains(s.id)
        return VStack(alignment: .leading, spacing: 6) {
            Button { open.formSymmetricDifference([s.id]) } label: {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(number).").foregroundStyle(Palette.textTertiary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.title).foregroundStyle(Palette.text).multilineTextAlignment(.leading)
                        Text(subtitle(s)).font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
                    }
                    Spacer(minLength: 8)
                    Text(s.stateTitle).font(.system(size: 12.5)).foregroundStyle(s.color)
                }
                .frame(minHeight: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint(shown ? "Hides the goal" : "Shows the goal")
            .accessibilityIdentifier("plan.step.\(s.id)")
            if shown {
                markdown(s.goal).accessibilityIdentifier("plan.goal.\(s.id)")
                if let note = s.report?.note, !note.isEmpty { said("Report", note) }
                if let why = s.accepted { said("Accepted", why) }
            }
        }
    }

    private func said(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12)).foregroundStyle(Palette.textTertiary)
            markdown(text)
        }
    }

    private func markdown(_ text: String) -> some View { MarkdownText(text: text, size: 14, lineBreaks: true) }

    /// Where it works, and what it waits for.
    private func subtitle(_ s: PlanStep) -> String {
        let after = plan.steps.filter { s.after?.contains($0.id) == true }.map(\.title)
        let images = s.images?.count ?? 0
        let given = images == 0 ? [] : [images == 1 ? "1 image" : "\(images) images"]
        let agent = s.agent.map { ["on " + (AgentKind(rawValue: $0)?.name ?? $0)] } ?? []
        return ([s.placeTitle] + agent + given + (after.isEmpty ? [] : ["after " + after.joined(separator: ", ")])).joined(separator: " · ")
    }
}

/// The plan behind an Inbox item; the item's own buttons answer it.
struct ItemPlan: View {
    @Environment(NextModel.self) private var model
    @Environment(NextNavigation.self) private var nav
    let item: InboxItem

    var body: some View {
        if let thread = item.thread.flatMap({ model.thread($0) }), let plan = thread.plan {
            VStack(alignment: .leading, spacing: 10) {
                PlanSteps(plan: plan)
                Button("Show Thread", systemImage: "text.bubble") { nav.thread = ThreadLink(id: thread.id) }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityIdentifier("detail.thread")
            }
            .padding(14)
            .card(radius: 12, border: true)
        }
    }
}
