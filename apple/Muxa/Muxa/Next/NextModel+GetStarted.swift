import Foundation
import MuxaV2

/// Get started (ADR 0111) on the first shown host that needs it: a host with
/// no Workspace or no terminal engine.
extension NextModel {
    var getStartedHost: HostConnection? { shown.first { $0.getStarted } }

    /// Closing the card closes it for that host only.
    var getStarted: Bool {
        get { getStartedHost != nil }
        set { if !newValue { getStartedHost?.getStarted = false } }
    }

    var hostCheck: HostCheck? { getStartedHost?.hostCheck }
    var engineMissing: Bool { getStartedHost?.engineMissing ?? false }
    var getStartedWorkspaces: [Workspace] { getStartedHost?.workspaceList ?? [] }

    /// Reads the host check again, after the user fixed something on the host.
    func checkHostAgain() async {
        await getStartedHost?.checkHostAgain()
    }

    /// Get started's second step: the Workspace, then the check without its warning.
    func addFirstWorkspace(name: String, root: String) async -> String? {
        guard let c = getStartedHost else { return "Not connected." }
        if let error = await c.settings.save([.workspaceAdd(name: name, root: root)]) { return error }
        await run(c.key) { c, client in c.workspaceList = try await client.workspaces() }
        await c.checkHostAgain()
        return nil
    }

    /// The agent `workspace`'s Tasks run.
    func pickAgent(_ kind: AgentKind, for workspace: String) async -> String? {
        guard let c = getStartedHost else { return "Not connected." }
        let current = c.settings.workspace(workspace)?.agent.command
        guard AgentKind.of(command: current) != kind || current == nil else { return nil }
        let error = await c.settings.save([.workspaceUpdate(workspace: workspace, agentCommand: .set(kind.command))])
        if error == nil { await run(c.key) { c, client in c.workspaceList = try await client.workspaces() } }
        return error
    }

    /// The agent's login terminal on its default login (ADR 0103 §7), which first
    /// becomes a subscription when none names that folder.
    func logIn(_ kind: AgentKind) async -> Terminal? {
        guard let c = getStartedHost else { return nil }
        let subs = c.settings.settings?.subscriptions ?? []
        var name = subs.first { $0.agent == kind.rawValue && $0.home == kind.home }?.name
        if name == nil {
            let free = kind.command
            let taken = subs.contains { $0.name == free }
            let spec = SubscriptionSpec(name: taken ? "\(free)-default" : free, agent: kind.rawValue, home: kind.home)
            if let error = await c.settings.save([.subscriptionAdd(subscription: spec)]) {
                requestError = error
                return nil
            }
            name = spec.name
        }
        guard let name else { return nil }
        var started: Terminal?
        await run(c.key) { c, client in
            let (t, _) = try await client.loginStart(name)
            Self.keep(t, in: c)
            started = self.qualify(t, c)
        }
        return started
    }

    /// Opens Start Task on `workspace` of the Get started host and closes the card.
    func startFirstTask(in workspace: String, nav: NextNavigation) {
        let key = getStartedHost?.key
        getStarted = false
        nav.newTask = TaskSeed(workspace: workspace, host: key)
    }
}
