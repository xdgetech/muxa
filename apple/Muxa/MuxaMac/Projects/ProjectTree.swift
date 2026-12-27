import Foundation
import MuxaV2
import SwiftUI

/// The rows of the Projects sidebar from top to bottom, and what the arrow
/// keys do on them. Pure, from the Projects and the ones the user closed.
struct ProjectTree {
    enum Row: Hashable {
        case project(ProjectPlace)
        case thread(String, in: ProjectPlace)
    }

    enum Step: Equatable {
        case pick(Row)
        case setOpen(ProjectPlace, Bool)
    }

    let groups: [ProjectGroup]
    let folds: ProjectFolds

    func isOpen(_ group: ProjectGroup) -> Bool { !group.threads.isEmpty && !folds.isClosed(group.place) }

    var rows: [Row] {
        groups.flatMap { g in
            [Row.project(g.place)] + (isOpen(g) ? g.threads.map { .thread($0.id, in: g.place) } : [])
        }
    }

    /// The row of a Thread in `place`, or its Project's while the tree does not
    /// list the Thread: the Project is closed, or the Thread is done.
    func row(thread: String?, in place: ProjectPlace?) -> Row? {
        guard let place, let group = groups.first(where: { $0.place == place }) else { return nil }
        guard let thread, isOpen(group), group.threads.contains(where: { $0.id == thread }) else { return .project(place) }
        return .thread(thread, in: place)
    }

    /// `↑` `↓` move; `→` opens a Project, then goes into it; `←` goes to a
    /// Thread's Project, then closes it. The keys of every macOS outline.
    func step(_ direction: MoveCommandDirection, from picked: Row?) -> Step? {
        let rows = rows
        guard let picked, let at = rows.firstIndex(of: picked) else {
            switch direction {
            case .down: return rows.first.map(Step.pick)
            case .up: return rows.last.map(Step.pick)
            default: return nil
            }
        }
        switch (direction, picked) {
        case (.up, _): return at > 0 ? .pick(rows[at - 1]) : nil
        case (.down, _): return at + 1 < rows.count ? .pick(rows[at + 1]) : nil
        case (.left, .thread(_, let place)): return .pick(.project(place))
        case (.left, .project(let place)): return group(place).map(isOpen) == true ? .setOpen(place, false) : nil
        case (.right, .project(let place)):
            guard let group = group(place), let first = group.threads.first else { return nil }
            return isOpen(group) ? .pick(.thread(first.id, in: place)) : .setOpen(place, true)
        default: return nil
        }
    }

    private func group(_ place: ProjectPlace) -> ProjectGroup? { groups.first { $0.place == place } }
}

/// The Projects the user closed in the sidebar, kept on this Mac. The others are open.
struct ProjectFolds {
    private static let key = "projects.closed"
    private let defaults: UserDefaults
    private var closed: Set<String>

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        closed = Set(defaults.stringArray(forKey: Self.key) ?? [])
    }

    func isClosed(_ place: ProjectPlace) -> Bool { closed.contains(name(place)) }

    mutating func set(_ place: ProjectPlace, open: Bool) {
        if open { closed.remove(name(place)) } else { closed.insert(name(place)) }
        defaults.set(closed.sorted(), forKey: Self.key)
    }

    private func name(_ place: ProjectPlace) -> String { "\(place.at.key)/\(place.project ?? "")" }
}
