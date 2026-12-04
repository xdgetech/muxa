import Foundation

/// Whether a new Task falls back from Claude to Codex (ADR 0113), by the
/// host's rule, so Start Task can say so before the host decides.
public enum CodexFallback {
    /// A login takes no new agents from this percent of a window (ADR 0103).
    public static let fullPercent: UInt32 = 95

    /// The Codex login a new Task would take, and when Claude has room again.
    public struct Pick: Equatable, Sendable {
        public var codex: String
        public var claudeFullUntil: Date

        public init(codex: String, claudeFullUntil: Date) {
            self.codex = codex
            self.claudeFullUntil = claudeFullUntil
        }
    }

    /// Until when a login takes no new agents: the latest reset among its
    /// windows at or above 95% that have not reset. Nil below it or without data.
    public static func fullUntil(_ usage: SubscriptionUsage?, now: Date = Date()) -> Date? {
        usage?.windows
            .filter { !$0.hasReset(now: now) && $0.usedPercent >= fullPercent }
            .map(\.resetsAt)
            .max()
    }

    /// Every Claude login in `names` is full, each with current data, and a
    /// Codex login in `names` has room. Nil: the Task stays on Claude.
    public static func pick(names: [String], subscriptions: [SubscriptionSpec], usage: [SubscriptionUsage],
                            now: Date = Date()) -> Pick? {
        func ofKind(_ agent: String) -> [String] {
            names.filter { n in subscriptions.contains { $0.name == n && $0.agent == agent } }
        }
        func until(_ name: String) -> Date? { fullUntil(usage.first { $0.name == name }, now: now) }
        let claude = ofKind("claude-code")
        let full = claude.compactMap(until)
        guard !claude.isEmpty, full.count == claude.count, let earliest = full.min() else { return nil }
        guard let codex = ofKind("codex").first(where: { until($0) == nil }) else { return nil }
        return Pick(codex: codex, claudeFullUntil: earliest)
    }

    /// The pick for a new Task of `workspace`, or nil when it has no fallback.
    public static func pick(for workspace: SettingsWorkspace, in settings: Settings, usage: [SubscriptionUsage],
                            now: Date = Date()) -> Pick? {
        guard workspace.agent.fallsBackToCodex else { return nil }
        return pick(names: workspace.subscriptions, subscriptions: settings.subscriptions, usage: usage, now: now)
    }
}
