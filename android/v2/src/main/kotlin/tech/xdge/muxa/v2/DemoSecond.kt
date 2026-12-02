package tech.xdge.muxa.v2

/**
 * Studio, the demo's second host: a Workspace `app` of its own clone, and `site`. `t4` works in `old-site`,
 * a Workspace removed since, so `workspaces` does not list it.
 */
internal fun secondContent(): DemoContent {
    val startMs = System.currentTimeMillis()
    fun minutesAgo(m: Long) = startMs - m * 60_000

    fun agent(id: String, workspace: String, branch: String, title: String, state: String, since: Long) = Terminal(
        id, branch, live = true, status = TerminalStatus(state, "claude-code"), cols = 80, rows = 24, stateSinceMs = since,
        labels = mapOf(
            "muxa.kind" to "task", "muxa.role" to "agent", "muxa.workspace" to workspace, "muxa.branch" to branch,
            "muxa.repo" to "/studio/$workspace", "muxa.dir" to "/studio/$workspace-$branch", "muxa.title" to title,
        ),
    )

    fun item(id: String, kind: ItemKind, title: String, workspace: String, source: String, terminal: String? = null) =
        InboxItem(id, kind, title, workspace = workspace, created = 1_764_000_000, source = source, terminal = terminal)

    return DemoContent(
        terminals = listOf(
            agent("t1", "app", "android-release", "Android release build", "working", minutesAgo(8)),
            agent("t2", "site", "pricing-page", "Update the pricing page", "blocked", minutesAgo(2)),
            agent("t3", "app", "pr-412", "Review PR #412", "done", minutesAgo(40)),
            agent("t4", "old-site", "archive-cleanup", "Remove the old site", "working", minutesAgo(30)),
        ),
        screens = mapOf(
            "t1" to "● Running ./gradlew bundleRelease\r\n",
            "t2" to "● The page lists the old prices.\r\n\r\n  Allow edits to pricing.html? (y/n) ",
            "t3" to "● The PR looks good. Two comments left.\r\n",
            "t4" to "● Removing the old site's assets\r\n",
        ),
        inbox = listOf(
            item("d1", ItemKind.REVIEW, "Review pr-412", "app", "task", terminal = "t3"),
            item("d2", ItemKind.TODO, "Renew the site's certificate", "site", "capture"),
        ),
        routines = emptyList(),
        workspaces = listOf(
            Workspace("app", "/studio", listOf("app"), agent = "claude", branches = mapOf("app" to "main")),
            Workspace("site", "/studio/site", listOf("site"), agent = "claude", branches = mapOf("site" to "main")),
        ),
        settings = Settings(
            "1",
            workspaces = listOf(
                SettingsWorkspace("app", "/studio", repos = listOf("app"), agent = SettingsAgent("claude")),
                SettingsWorkspace("site", "/studio/site", repos = listOf("site"), agent = SettingsAgent("claude")),
            ),
        ),
        host = HostInfo("de300000000000000000000000000002", "Studio"),
    )
}
