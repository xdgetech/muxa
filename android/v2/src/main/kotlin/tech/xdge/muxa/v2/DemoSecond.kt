package tech.xdge.muxa.v2

/**
 * Studio, the demo's second host: a Workspace `app` of its own clone, and `site`. `t4` works in `old-site`,
 * a Workspace removed since, so `workspaces` does not list it. Its Bots are `pr-watch` in `app`, named as
 * the standard demo's on purpose, and `copy-review` in `site`; `link-check` is a Routine without a Bot.
 * The Apple demo has the same.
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
        routines = listOf(
            Routine("site", "link-check", enabled = true, at = "08:00", timezone = "Europe/Berlin"),
            Routine(
                "app", "nightly-build", enabled = true, at = "03:00", timezone = "Europe/Berlin",
                last = RoutineLast(1_764_000_000, ok = true, published = 1), bot = "pr-watch",
            ),
        ),
        workspaces = listOf(
            Workspace("app", "/studio", listOf("app"), agent = "claude", branches = mapOf("app" to "main")),
            Workspace("site", "/studio/site", listOf("site"), agent = "claude", branches = mapOf("site" to "main")),
        ),
        settings = Settings(
            "1",
            workspaces = listOf(
                SettingsWorkspace(
                    "app", "/studio", repos = listOf("app"), agent = SettingsAgent("claude"), routinesEnabled = true,
                    routines = listOf(
                        SettingsRoutine(
                            "nightly-build", at = "03:00", timezone = "Europe/Berlin", instructions = "routines/nightly-build.md",
                            instructionsText = "Build the release bundle and say what broke.\n", bot = "pr-watch",
                        ),
                    ),
                    bots = listOf(
                        SettingsBot("pr-watch", "Watches the studio's release PRs", soulText = "I watch the release PRs of the studio.\n", memoryText = ""),
                    ),
                ),
                SettingsWorkspace(
                    "site", "/studio/site", repos = listOf("site"), agent = SettingsAgent("claude"), routinesEnabled = true,
                    routines = listOf(
                        SettingsRoutine(
                            "link-check", at = "08:00", timezone = "Europe/Berlin", instructions = "routines/link-check.md",
                            instructionsText = "List the broken links of the site.\n",
                        ),
                    ),
                    bots = listOf(
                        SettingsBot("copy-review", "Reviews the site's copy", soulText = "I review the site's copy for tone and typos.\n", memoryText = ""),
                    ),
                ),
            ),
        ),
        // Its own pr-watch's counts, not the standard demo's.
        botCounts = listOf(BotCount("app", "pr-watch", done = 1, deleted = 0)),
        host = HostInfo("de300000000000000000000000000002", "Studio"),
    )
}
