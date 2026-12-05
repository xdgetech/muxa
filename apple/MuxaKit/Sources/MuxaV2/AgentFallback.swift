import Foundation

/// Whether a new Task falls back to the other agent (ADR 0115), by the
/// host's rule, so Start Task can say so before the host decides.
public enum AgentFallback {
    /// A login takes no new agents from this percent of a window (ADR 0103).
    public static let fullPercent: UInt32 = 95

    /// The fallback login and the earliest primary login reset.
    public struct Pick: Equatable, Sendable {
        public let login: String
        public let target: AgentKind
        public var primary: AgentKind { target.other }
        public let primaryFullUntil: Date

        public init(login: String, target: AgentKind, primaryFullUntil: Date) {
            self.login = login
            self.target = target
            self.primaryFullUntil = primaryFullUntil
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

    public static func pick(names: [String], subscriptions: [SubscriptionSpec], usage: [SubscriptionUsage],
                            target: AgentKind, switchSubscriptions: Bool = true, now: Date = Date()) -> Pick? {
        func ofKind(_ agent: AgentKind) -> [String] {
            let matches = names.filter { n in subscriptions.contains { $0.name == n && $0.agent == agent.id } }
            return switchSubscriptions ? matches : Array(matches.prefix(1))
        }
        func until(_ name: String) -> Date? { fullUntil(usage.first { $0.name == name }, now: now) }
        let primary = ofKind(target.other)
        let full = primary.compactMap(until)
        guard full.count == primary.count, let earliest = full.min(),
              let login = ofKind(target).first(where: { until($0) == nil }) else { return nil }
        return Pick(login: login, target: target, primaryFullUntil: earliest)
    }

    public static func pick(for workspace: SettingsWorkspace, in settings: Settings, usage: [SubscriptionUsage],
                            now: Date = Date()) -> Pick? {
        guard let target = workspace.agent.fallback.flatMap(AgentKind.init(rawValue:)) else { return nil }
        return pick(names: workspace.subscriptions, subscriptions: settings.subscriptions, usage: usage,
                    target: target, switchSubscriptions: workspace.switchSubscriptions, now: now)
    }
}
