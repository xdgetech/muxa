import MuxaV2
import SwiftUI

/// Protect (ADR 0118): bulk deletes skip the item; a single Delete asks first.
enum InboxProtect {
    static let help = "Delete Older skips protected items. A done item still leaves after 100 newer done items."
}

/// Protect or Unprotect, for a More menu or a row's context menu. No confirmation.
struct ItemProtectButton: View {
    @Environment(NextModel.self) private var model
    let item: InboxItem

    var body: some View {
        if item.protected == nil {
            Button("Protect", systemImage: Icon.protect) { Task { await model.inbox(.inboxProtect(item: item.id)) } }
                .help(InboxProtect.help)
                .accessibilityIdentifier("detail.protect")
        } else {
            Button("Unprotect", systemImage: Icon.unprotect) {
                Task { await model.inbox(.inboxUnprotect(item: item.id)) }
            }
            .help(InboxProtect.help)
            .accessibilityIdentifier("detail.unprotect")
        }
    }
}

/// The detail's line for a protected item, with what Protect keeps.
struct ItemProtectedLine: View {
    let item: InboxItem

    var body: some View {
        if item.protected != nil {
            Label("Protected. \(InboxProtect.help)", systemImage: Icon.protected)
                .foregroundStyle(Palette.textSecondary)
                .accessibilityIdentifier("detail.protected")
        }
    }
}

/// A row's small marks: its category and a lock when protected.
struct ItemMarks: View {
    let item: InboxItem

    var body: some View {
        if let category = item.category {
            Text(category)
                .font(.system(size: 11))
                .foregroundStyle(Palette.textMid)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 5))
                .accessibilityLabel("Category \(category)")
                .accessibilityIdentifier("item.\(item.id).category")
        }
        if item.protected != nil {
            Image(systemName: Icon.protected)
                .font(.system(size: 10))
                .accessibilityLabel("Protected")
                .accessibilityIdentifier("item.\(item.id).protected")
        }
    }
}

private struct ProtectedDeleteConfirm: ViewModifier {
    @Binding var item: InboxItem?
    let delete: (InboxItem) -> Void

    func body(content: Content) -> some View {
        // Taken now: the dialog may clear `item` before its action runs.
        let pending = item
        return content.dialog(
            "This item is protected. Delete it?",
            isPresented: Binding(get: { item != nil }, set: { if !$0 { item = nil } }),
            actions: [DialogAction("Delete", role: .destructive, id: "detail.delete.confirm") {
                if let pending { delete(pending) }
            }]
        )
    }
}

extension View {
    /// Asks before deleting a protected `item`; `delete` runs on Delete.
    func protectedDelete(_ item: Binding<InboxItem?>, delete: @escaping (InboxItem) -> Void) -> some View {
        modifier(ProtectedDeleteConfirm(item: item, delete: delete))
    }
}
