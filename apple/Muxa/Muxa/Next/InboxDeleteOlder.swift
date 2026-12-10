import MuxaV2
import SwiftUI

/// "Delete older than N days" (ADR 0095): the user's one step to clear the
/// Inbox, now that Bots have no daily limit (ADR 0094). It takes every item
/// or one category, and skips protected items (ADR 0116).
enum InboxDeleteOlder {
    static let choices = [1, 3, 5, 7, 30]

    /// Every item, or one category's.
    enum Scope: Hashable {
        case all
        case category(InboxCategory)

        init(_ filter: InboxCategory?) { self = filter.map(Scope.category) ?? .all }

        func contains(_ item: InboxItem) -> Bool {
            switch self {
            case .all: true
            case let .category(c): c.contains(item)
            }
        }

        /// "items", "News items" or "items with no category".
        var items: String { noun("items") }

        func noun(_ items: String) -> String {
            switch self {
            case .all: items
            case .category(.none): "\(items) with no category"
            case let .category(.label(c)): "\(c) \(items)"
            }
        }

        func request(days: Int) -> V2Request {
            switch self {
            case .all: .inboxDeleteOlder(days: days)
            case let .category(.label(c)): .inboxDeleteCategory(days: days, category: c)
            case .category(.none): .inboxDeleteCategory(days: days, category: "")
            }
        }
    }

    /// The age the user picked, and the scope; a nil scope follows the
    /// Category filter.
    struct Pick {
        var days: Int?
        var scope: Scope?
    }

    static func title(_ days: Int) -> String { days == 1 ? "1 day" : "\(days) days" }

    /// The listed open and done items the host would remove, and the
    /// protected ones it keeps. The host may hold a few more done ones than it lists.
    static func count(_ inbox: Inbox, days: Int, scope: Scope, now: Int64) -> (delete: Int, protected: Int) {
        let cutoff = now - Int64(days) * 86_400
        let old = (inbox.items + inbox.done).filter { $0.created < cutoff && scope.contains($0) }
        let protected = old.filter { $0.protected != nil }.count
        return (old.count - protected, protected)
    }
}

/// The choices, as a submenu of an Inbox menu: the scope when the Inbox has
/// categories, then the ages. Picking an age asks first.
struct InboxDeleteOlderMenu: View {
    @Environment(NextModel.self) private var model
    @Binding var pick: InboxDeleteOlder.Pick
    /// The Category filter, the scope until the user picks another.
    let filter: InboxCategory?

    var body: some View {
        Menu {
            if !labels.isEmpty {
                Picker("Scope", selection: scope) {
                    Text("All Items").tag(InboxDeleteOlder.Scope.all)
                    ForEach(labels, id: \.self) { Text($0).tag(InboxDeleteOlder.Scope.category(.label($0))) }
                    Text(InboxCategory.none.title).tag(InboxDeleteOlder.Scope.category(.none))
                }
                .accessibilityIdentifier("inbox.deleteOlder.scope")
            }
            ForEach(InboxDeleteOlder.choices, id: \.self) { d in
                Button(InboxDeleteOlder.title(d), role: .destructive) { pick.days = d }
                    .accessibilityIdentifier("inbox.deleteOlder.\(d)")
            }
        } label: {
            Label("Delete Older Than", systemImage: "trash")
        }
        .accessibilityIdentifier("inbox.deleteOlder")
    }

    private var labels: [String] { InboxCategory.labels(in: model.inbox.items + model.inbox.done) }

    private var scope: Binding<InboxDeleteOlder.Scope> {
        Binding(get: { pick.scope ?? .init(filter) }, set: { pick.scope = $0 })
    }
}

private struct InboxDeleteOlderConfirm: ViewModifier {
    @Environment(NextModel.self) private var model
    @Binding var pick: InboxDeleteOlder.Pick
    let filter: InboxCategory?

    func body(content: Content) -> some View {
        let d = pick.days ?? 1
        let scope = pick.scope ?? .init(filter)
        let (count, protected) = InboxDeleteOlder.count(
            model.inbox, days: d, scope: scope, now: Int64(Date.now.timeIntervalSince1970))
        let older = "older than \(InboxDeleteOlder.title(d))"
        let kept = protected == 0 ? nil : "\(protected == 1 ? "1 protected item stays" : "\(protected) protected items stay")."
        let what = count == 1 ? "1 \(scope.noun("item"))" : "\(count) \(scope.items)"
        // ADR 0093: the app's one popup, muxa's card on the Mac.
        content.dialog(
            count == 0 ? "No \(scope.items) are \(older)." : "Delete \(what) \(older)?\(kept.map { " \($0)" } ?? "")",
            isPresented: Binding(get: { pick.days != nil }, set: { if !$0 { pick.days = nil } }),
            message: count > 0 ? "Open and Done items both go. This cannot be undone." : kept,
            cancel: count > 0 ? "Cancel" : "OK",
            actions: count > 0 ? [
                DialogAction("Delete", role: .destructive, id: "inbox.deleteOlder.confirm") {
                    Task { await model.inbox(scope.request(days: d)) }
                },
            ] : []
        )
        // A new Category filter is the scope again.
        .onChange(of: filter) { pick.scope = nil }
    }
}

extension View {
    /// Asks before deleting the items older than the picked age, in its scope,
    /// then sends it. `filter` is the Category filter, the default scope.
    func inboxDeleteOlder(_ pick: Binding<InboxDeleteOlder.Pick>, filter: InboxCategory?) -> some View {
        modifier(InboxDeleteOlderConfirm(pick: pick, filter: filter))
    }
}
