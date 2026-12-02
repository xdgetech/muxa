import Foundation

extension DemoContent {
    /// A second demo host, `Studio` (ADR 0109): a Workspace also named `app`
    /// and one named `site`, three Tasks (one waits on the user) and two Inbox
    /// items. Its ids are the standard demo's on purpose (`t1`, `d1`), as two
    /// real hosts' ids collide. `t3` works in `old-site`, a Workspace removed
    /// since, so `workspaces` does not list it. Its Bots are `pr-watch` in
    /// `app`, named as the standard demo's on purpose, and `copy-review` in
    /// `site`; `link-check` is a Routine without a Bot.
    public static let second: DemoContent = {
        let now = TaskOrder.nowMs()
        func agent(_ id: String, _ workspace: String, _ branch: String, _ state: String, minutesAgo: Int64) -> Terminal {
            Terminal(
                id: id, name: branch, live: true, status: TerminalStatus(state: state, app: "claude-code"),
                labels: ["muxa.kind": "task", "muxa.role": "agent", "muxa.branch": branch, "muxa.workspace": workspace,
                         "muxa.repo": "/studio/\(workspace)", "muxa.dir": "/studio/\(workspace)-\(branch)"],
                cols: 80, rows: 24, stateSinceMs: now - minutesAgo * 60_000)
        }
        func item(_ id: String, _ kind: ItemKind, _ title: String, workspace: String, terminal: String? = nil) -> InboxItem {
            InboxItem(id: id, kind: kind, title: title, note: nil, workspace: workspace, due: nil,
                      created: 1_764_000_000, source: terminal == nil ? "capture" : "task", terminal: terminal, routine: nil)
        }
        var content = DemoContent(
            terminals: [
                agent("t1", "app", "release-build", "working", minutesAgo: 5),
                agent("t2", "site", "pricing-page", "waiting", minutesAgo: 1),
                agent("t3", "old-site", "archive-cleanup", "working", minutesAgo: 30),
            ],
            screens: [
                "t1": "● Building the release bundle\r\n",
                "t2": "● The pricing table needs a yearly column. Add it? (y/n) ",
                "t3": "● Removing the old site's assets\r\n",
            ],
            inbox: [
                item("d1", .review, "Review pricing-page", workspace: "site", terminal: "t2"),
                item("d2", .todo, "Check the release notes", workspace: "app"),
            ],
            routines: [
                Routine(workspace: "site", name: "link-check", enabled: true, at: "08:00", timezone: "Europe/Berlin",
                        schedule: nil, nextDue: nil, runningSince: nil, last: nil),
                Routine(workspace: "app", name: "nightly-build", enabled: true, at: "03:00", timezone: "Europe/Berlin",
                        schedule: nil, nextDue: nil, runningSince: nil,
                        last: RoutineLast(at: 1_764_000_000, ok: true, reason: nil, published: 1), bot: "pr-watch"),
            ],
            workspaces: ["app", "site"],
            taskWorkspaces: [
                Workspace(name: "app", root: "/studio", repos: ["app"], agent: "claude", branches: ["app": "main"]),
                Workspace(name: "site", root: "/studio/site", agent: "claude"),
            ],
            settings: Settings(revision: "1", workspaces: [
                SettingsWorkspace(
                    name: "app", root: "/studio", repos: ["app"], agent: SettingsAgent(command: "claude"), routinesEnabled: true,
                    routines: [SettingsRoutine(
                        spec: RoutineSpec(name: "nightly-build", at: "03:00", timezone: "Europe/Berlin",
                                          instructions: "routines/nightly-build.md", bot: "pr-watch"),
                        instructionsText: "Build the release bundle and say what broke.\n")],
                    bots: [SettingsBot(
                        spec: BotSpec(name: "pr-watch", description: "Watches the studio's release PRs"),
                        soulText: "I watch the release PRs of the studio.\n", memoryText: "")]),
                SettingsWorkspace(
                    name: "site", root: "/studio/site", agent: SettingsAgent(command: "claude"), routinesEnabled: true,
                    routines: [SettingsRoutine(
                        spec: RoutineSpec(name: "link-check", at: "08:00", timezone: "Europe/Berlin",
                                          instructions: "routines/link-check.md"),
                        instructionsText: "List the broken links of the site.\n")],
                    bots: [SettingsBot(
                        spec: BotSpec(name: "copy-review", description: "Reviews the site's copy"),
                        soulText: "I review the site's copy for tone and typos.\n", memoryText: "")]),
            ]))
        content.host = HostInfo(id: "de300000000000000000000000000002", name: "Studio")
        content.botCounts = [BotCount(workspace: "app", bot: "pr-watch", done: 1, deleted: 0, added: 0)]
        return content
    }()
}
