import Foundation
import Testing

@testable import MuxaV2

/// Inbox categories and Protect (ADR 0118): the wire, and the demo server.
struct InboxProtectTests {
    func wire(_ r: V2Request) throws -> String { String(decoding: try r.json(id: 1), as: UTF8.self) }

    func open() async throws -> V2Client {
        try await V2Client.open(DemoChannel(), name: "test")
    }

    @Test func theRequestsMatchTheSpec() throws {
        #expect(try wire(.inboxProtect(item: "i1")) == #"{"id":1,"item":"i1","type":"inbox-protect"}"#)
        #expect(try wire(.inboxUnprotect(item: "i1")) == #"{"id":1,"item":"i1","type":"inbox-unprotect"}"#)
        #expect(try wire(.inboxDeleteCategory(days: 3, category: "News"))
            == #"{"category":"News","days":3,"id":1,"type":"inbox-delete-category"}"#)
        #expect(try wire(.inboxDeleteCategory(days: 7, category: ""))
            == #"{"category":"","days":7,"id":1,"type":"inbox-delete-category"}"#)
    }

    @Test func anItemDecodesWithAndWithoutCategoryAndProtected() throws {
        let wire = #"{"inbox":{"revision":1,"items":[{"id":"i1","kind":"read","title":"n","created":1,"source":"routine","category":"News","protected":1764000600},{"id":"i2","kind":"todo","title":"c","created":1,"source":"capture"}],"done":[]}}"#
        let items = try (field("inbox", of: Data(wire.utf8)) as Inbox).items
        #expect(items[0].category == "News" && items[0].protected == 1_764_000_600)
        #expect(items[1].category == nil && items[1].protected == nil)
        let back = try JSONSerialization.jsonObject(with: JSONEncoder().encode(items[1])) as? [String: Any]
        #expect(back?["category"] == nil && back?["protected"] == nil)
    }

    @Test func aRoutineSpecKeepsOrRemovesItsCategory() throws {
        let keep = RoutineSpec(name: "r", instructions: "r.md")
        #expect(keep.category(after: "News") == "News")
        #expect(RoutineSpec(name: "r", instructions: "r.md", category: "").category(after: "News") == nil)
        #expect(RoutineSpec(name: "r", instructions: "r.md", category: "Work").category(after: "News") == "Work")
        let json = String(decoding: try JSONEncoder().encode(keep), as: UTF8.self)
        #expect(!json.contains("category"))
    }

    @Test(.timeLimit(.minutes(1)))
    func aProtectedItemOutlivesDeleteOlderUntilUnprotected() async throws {
        let c = try await open()
        let protected = try await c.inbox(.inboxProtect(item: "d1"))
        #expect(protected.items.first { $0.id == "d1" }?.protected != nil)
        let kept = try await c.inbox(.inboxDeleteOlder(days: 1))
        #expect(Set(kept.items.map(\.id)) == ["d1", "d6"])
        let open = try await c.inbox(.inboxUnprotect(item: "d1"))
        #expect(open.items.first { $0.id == "d1" }?.protected == nil)
        #expect(try await c.inbox(.inboxDeleteOlder(days: 1)).items.map(\.id) == ["d6"])
        await #expect(throws: (any Error).self) { try await c.inbox(.inboxProtect(item: "nope")) }
    }

    @Test(.timeLimit(.minutes(1)))
    func deleteCategoryTakesOnlyItsScope() async throws {
        let c = try await open()
        let before = try await c.inbox()
        let news = try await c.inbox(.inboxDeleteCategory(days: 1, category: "News"))
        #expect(!news.items.contains { $0.category == "News" })
        #expect(news.items.count == before.items.count - 2)
        #expect(news.items.contains { $0.category == "Work" })
        let none = try await c.inbox(.inboxDeleteCategory(days: 1, category: ""))
        // d6 is protected; the Work and Chief of Staff items have a category.
        #expect(Set(none.items.map(\.id)) == ["d4", "d6", "d16"])
        await #expect(throws: (any Error).self) { try await c.inbox(.inboxDeleteCategory(days: 0, category: "News")) }
    }

    @Test(.timeLimit(.minutes(1)))
    func aRoutineUpdateWithoutACategoryKeepsIt() async throws {
        let c = try await open()
        func category(_ s: Settings) -> String? {
            s.workspaces[0].routines.first { $0.name == "dependency-digest" }?.spec.category
        }
        let spec = RoutineSpec(name: "dependency-digest", at: "09:00", instructions: "routines/dependency-digest.md")
        let kept = try await c.settingsUpdate(revision: "1", ops: [.routineUpdate(workspace: "app", routine: spec)])
        #expect(category(kept) == "Work")
        var removing = spec
        removing.category = ""
        let removed = try await c.settingsUpdate(revision: kept.revision,
                                                 ops: [.routineUpdate(workspace: "app", routine: removing)])
        #expect(category(removed) == nil)
    }
}
