import Foundation

/// The order of every Task list (ADR 0106): Needs you, then Recent (opened
/// lately, the last opened first), then the rest by their newest state change.
/// Android's `TaskOrder` follows the same rules.
public enum TaskOrder {
    /// How far back Recent looks, in ms.
    public static let recentWindowMs: Int64 = 8 * 60 * 60 * 1000
    public static let recentMax = 5

    public struct Parts: Equatable, Sendable {
        public var needsYou: [Terminal]
        public var recent: [Terminal]
        public var rest: [Terminal]
    }

    /// The newest `stateSinceMs` first. Tasks without one come last, in the
    /// order given (the server's).
    public static func newestFirst(_ tasks: [Terminal]) -> [Terminal] {
        tasks.enumerated().sorted { a, b in
            switch (a.element.stateSinceMs, b.element.stateSinceMs) {
            case let (x?, y?) where x != y: x > y
            case (.some, nil): true
            case (nil, .some): false
            default: a.offset < b.offset
            }
        }.map(\.element)
    }

    /// Each Task once: Needs you takes it before Recent.
    public static func parts(_ tasks: [Terminal], nowMs: Int64, needsYou: (Terminal) -> Bool) -> Parts {
        let urgent = tasks.filter(needsYou)
        let others = tasks.filter { !needsYou($0) }
        let recent = others
            .filter { t in t.openedMs.map { nowMs - $0 <= recentWindowMs } ?? false }
            .sorted { ($0.openedMs ?? 0) > ($1.openedMs ?? 0) }
            .prefix(recentMax)
        let recentIDs = Set(recent.map(\.id))
        return Parts(
            needsYou: newestFirst(urgent),
            recent: Array(recent),
            rest: newestFirst(others.filter { !recentIDs.contains($0.id) }))
    }

    /// Now, in the Unix ms the server's times use.
    public static func nowMs(_ date: Date = Date()) -> Int64 {
        Int64(date.timeIntervalSince1970 * 1000)
    }
}
