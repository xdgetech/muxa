package tech.xdge.muxa.app

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentValues
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.SystemClock
import android.provider.MediaStore
import android.view.KeyEvent
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsNode
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.getBoundsInRoot
import androidx.compose.ui.test.assertIsNotDisplayed
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.pressKey
import androidx.compose.ui.test.withKeyDown
import androidx.compose.ui.test.assertIsNotSelected
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertTextContains
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasScrollToNodeAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.isOff
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.ComposeTestRule
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextInputSelection
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.longClick
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.TextRange
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import androidx.test.uiautomator.By
import androidx.test.uiautomator.UiDevice
import androidx.test.uiautomator.Until
import java.io.File
import org.junit.After
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import kotlin.random.Random
import tech.xdge.muxa.app.next.HostConnections

/** The app against its in-app v2 demo server (`--ez demo true`), as the iOS `NextTests`. */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class NextTest {
    @get:Rule
    val compose = createEmptyComposeRule()
    private var scenario: ActivityScenario<MainActivity>? = null

    @After
    fun close() {
        scenario?.close()
        ApplicationProvider.getApplicationContext<MuxaApplication>().windows.main.drafts.clear()
    }

    private fun launch(demo: String = MainActivity.EXTRA_DEMO) {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(demo, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
    }

    /** The demo with agents waiting on questions (`--ez demo-asking true`). */
    private fun launchAsking() {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DEMO_ASKING, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
    }

    /** docs-audit's Task, from its Blocked item. */
    private fun openWaiting() {
        compose.onNodeWithTag("item.d0").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.open"), TIMEOUT)
        compose.onNodeWithTag("detail.open").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.chat"), TIMEOUT)
    }

    /** Both demo hosts (`--ez demo2 true`); the second host's ordinal, which qualifies its ids. */
    private fun launchTwoHosts(): Int {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DEMO2, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
        var ordinal = -1
        scenario?.onActivity { ordinal = context.connections.connection(HostConnections.DEMO_SECOND)?.ordinal ?: -1 }
        // Neither host's items have a place on this device yet: Studio's come after the Demo's,
        // below the fold of the lazy list.
        compose.waitUntil(TIMEOUT) {
            runCatching {
                compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d1@$ordinal"))
            }.isSuccess
        }
        compose.onNodeWithTag("inbox.list").performScrollToIndex(0)
        return ordinal
    }

    /** Two ways to one host open at once (`--ez demo_twice true`): the second steps back. */
    @Test
    fun oneHostReachedTwiceShowsOnce() {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DEMO_TWICE, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
        compose.waitUntil(TIMEOUT) { context.connections.connection(HostConnections.DEMO_TWICE)?.sameAs != null }
        assertFalse("one host shown: no marks", context.connections.several)
    }

    /** Projects lists every host's Workspaces (ADR 0128), each with the host's name; the field names the host that finds the place. */
    @Test
    fun twoHostsWorkspacesOfOneNameAreTwoRowsInProjects() {
        val studio = launchTwoHosts()
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.thread.th1"), TIMEOUT)
        // A tablet's sidebar shows the host once the user writes (ADR 0140).
        compose.onNodeWithTag("work.field").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.host"), TIMEOUT)
        compose.onNodeWithTag("work.host").assert(hasText("On Demo", substring = true)).performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.host.Studio"), TIMEOUT)
        compose.onNodeWithTag("work.host.Studio").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.host") and hasText("On Studio", substring = true), TIMEOUT)
        compose.onNodeWithTag("work.project.none.app").assert(hasText("app · Demo"))
        compose.onNodeWithTag("work.project.none.app@$studio").assert(hasText("app · Studio")).performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.thread.th1@$studio"), TIMEOUT)
        compose.onNodeWithTag("project.thread.th1").assertDoesNotExist()
    }

    /** ADR 0140: on a tablet the list gets most of the height, and the field's hint fits. */
    @Test
    fun aTabletsSidebarGivesItsHeightToTheList() {
        launchTwoHosts()
        val window = compose.onRoot().fetchSemanticsNode().size
        val density = context().resources.displayMetrics.density
        assumeTrue("a landscape tablet of 1000 x 650 dp or more", window.width / density >= 1000 && window.height / density >= 650)
        for ((part, list) in listOf("mode.work" to "work.list", "home.part.Bots" to "bots.list")) {
            compose.onNodeWithTag(part).performClick()
            compose.waitUntilAtLeastOneExists(hasTestTag(list), TIMEOUT)
            val height = compose.onNodeWithTag(list).fetchSemanticsNode().boundsInRoot.height
            assertTrue("$list has $height of ${window.height}", height >= window.height * 0.6)
        }
        compose.onNodeWithTag("mode.work").performClick()
        val hint = mutableListOf<TextLayoutResult>()
        compose.onNodeWithText("Write what you want done", useUnmergedTree = true)
            .performSemanticsAction(SemanticsActions.GetTextLayoutResult) { it(hint) }
        val line = hint.single()
        val shown = "${line.getLineEnd(0)} of ${line.layoutInput.text.length} letters, ${line.getLineRight(0)} of ${line.size} px"
        assertTrue("the hint is cut: $shown", line.getLineEnd(0) == line.layoutInput.text.length && line.getLineRight(0) <= line.size.width)
    }

    private fun context() = ApplicationProvider.getApplicationContext<MuxaApplication>()

    // ADR 0109 addendum 2: Bots mix every host, as Focus does; no Host picker.
    @Test
    fun botsListEveryHostsBotsByWorkspaceThenHostWithTheirMarks() {
        val studio = launchTwoHosts()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.app.pr-watch"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.app.pr-watch@$studio"), TIMEOUT)
        compose.onNode(hasTestTag("bots.workspace.app.mark"), useUnmergedTree = true).assert(hasText("Demo"))
        compose.onNode(hasTestTag("bots.workspace.app@$studio.mark"), useUnmergedTree = true).assert(hasText("Studio"))
        compose.onNodeWithTag("scope.host").assertDoesNotExist()
        compose.onNodeWithTag("bots.list").performScrollToNode(hasTestTag("bot.site.copy-review@$studio"))
        compose.onNodeWithTag("bots.list").performScrollToNode(hasTestTag("routine.link-check@$studio"))
        compose.onNode(hasTestTag("routine.link-check@$studio.mark"), useUnmergedTree = true).assert(hasText("Studio"))
    }

    @Test
    fun aSecondHostsBotOpensItsOwnPageWithItsMark() {
        val studio = launchTwoHosts()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.app.pr-watch@$studio"), TIMEOUT)
        compose.onNodeWithTag("bot.app.pr-watch@$studio").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.page"), TIMEOUT)
        compose.onNode(hasTestTag("bot.host"), useUnmergedTree = true).assert(hasText("Studio"))
        // Its Routines are Studio's, not the Demo's pr-watch's.
        compose.onNodeWithTag("bot.tab.routines").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.routine.nightly-build"), TIMEOUT)
        compose.onNodeWithTag("bot.routine.scan").assertDoesNotExist()
    }

    @Test
    fun newBotOffersAHostAndThatHostsWorkspaces() {
        launchTwoHosts()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bots.new"), TIMEOUT)
        compose.onNodeWithTag("bots.new").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("newbot.host") and hasText("Host: Demo"), TIMEOUT)
        compose.onNodeWithTag("newbot.host").performClick()
        compose.onNodeWithTag("newbot.host.Studio").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("newbot.host") and hasText("Host: Studio"), TIMEOUT)
        compose.onNodeWithTag("newbot.workspace").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("newbot.workspace.site"), TIMEOUT)
    }

    @Test
    fun startTaskOffersTheHostOfItsItemAndThatHostsWorkspaces() {
        val studio = launchTwoHosts()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d2@$studio"))
        compose.onNodeWithTag("item.d2@$studio").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.starttask"), TIMEOUT)
        compose.onNodeWithTag("detail.starttask").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.host") and hasText("Host: Studio"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("task.workspace") and hasText("Workspace: site"), TIMEOUT)
        compose.onNodeWithTag("task.host").performClick()
        compose.onNodeWithTag("task.host.Demo").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.host") and hasText("Host: Demo"), TIMEOUT)
        // The demo host has no site: its first Workspace.
        compose.waitUntilAtLeastOneExists(hasTestTag("task.workspace") and hasText("Workspace: app"), TIMEOUT)
    }

    @Test
    fun homeShowsTheInboxAndWhoNeedsYou() {
        launch()
        // The host summary in the sidebar's footer leaves room for about five items on a tablet.
        for (id in listOf("d1", "d2", "d3", "d4", "d5", "d6")) {
            compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.$id"))
            compose.waitUntilAtLeastOneExists(hasTestTag("item.$id"), TIMEOUT)
        }
        compose.onNodeWithTag("needsyou.t2").assertExists()
    }

    @Test
    fun theHostSummaryOpensHostResources() {
        launch()
        compose.waitUntilAtLeastOneExists(hasTestTag("host.summary"), TIMEOUT)
        compose.onNodeWithTag("host.summary").assert(hasContentDescription("memory 96 percent used, warning", substring = true))
        compose.onNodeWithTag("host.summary").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.host.page"), TIMEOUT)
        compose.onNodeWithTag("host.tile.memory").assert(hasContentDescription("pressure warn, warning", substring = true))
        compose.onNodeWithTag("host.group.t1").performScrollTo().assert(hasText("fix-login", substring = true))
        compose.onNodeWithTag("host.task.t1.open").assertExists()
        compose.onNodeWithTag("host.group.simulator").performScrollTo().assert(hasText("Booted by Xcode or a test", substring = true))
        compose.onNodeWithTag("host.scan").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("host.disk.task.t1"), TIMEOUT)
        compose.onNodeWithTag("host.disk.leftover.claude-worktree").performScrollTo().assert(hasText("1 cleanable", substring = true))
    }

    @Test
    fun aCaptureShowsItsFieldsAndGoesOnTop() {
        launch()
        compose.onNodeWithTag("capture.field").performTextInput("reply Sam about the launch #personal due today")
        compose.waitUntilAtLeastOneExists(hasContentDescription("#Personal, remove"), TIMEOUT)
        compose.onNodeWithTag("capture.add").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Sam about the launch"), TIMEOUT)
        // The new item is first in the list.
        compose.waitUntil(TIMEOUT) { compose.nodeText(compose.onAllNodes(isItem).onFirst().fetchSemanticsNode().id).contains("Sam about the launch") }
    }

    @Test
    fun approveTakesTheReviewOutOfTheList() {
        launch()
        compose.onNodeWithTag("item.d1").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.title"), TIMEOUT)
        compose.onNodeWithTag("detail.title").assertTextEquals("Review fix-login")
        compose.onNodeWithTag("detail.main").performClick()
        compose.backToList()
        compose.waitUntilDoesNotExist(hasTestTag("item.d1"), TIMEOUT)
    }

    /** ADR 0118: Protect from the item's More menu, then Delete Older leaves the item. */
    @Test
    fun aProtectedItemStaysAfterDeleteOlder() {
        launch()
        compose.onNodeWithTag("item.d2").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.more"), TIMEOUT)
        compose.onNodeWithTag("detail.more").performScrollTo().performClick()
        compose.onNodeWithTag("detail.protect").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.protected"), TIMEOUT)
        compose.backToList()
        compose.waitUntil(TIMEOUT) {
            compose.onAllNodes(hasTestTag("item.d2.protected"), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithTag("inbox.more").performClick()
        compose.onNodeWithTag("inbox.older.1").performClick()
        // d2 and the demo's protected d14 stay out of the count.
        compose.waitUntilAtLeastOneExists(hasTestTag("inbox.older.dialog"), TIMEOUT)
        compose.onNode(hasText("2 protected items stay.", substring = true)).assertExists()
        compose.onNodeWithTag("inbox.older.confirm").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("item.d1"), TIMEOUT)
        compose.onNodeWithTag("item.d2").assertExists()
    }

    /** ADR 0118: the bar shows the picked category; All brings back every item. */
    @Test
    fun theCategoryBarFiltersTheInbox() {
        launch()
        compose.waitUntilAtLeastOneExists(hasTestTag("inbox.category.News"), TIMEOUT)
        compose.onAllNodes(hasTestTag("item.d16.category"), useUnmergedTree = true).assertCountEquals(1)
        compose.onAllNodes(hasTestTag("item.d17.category"), useUnmergedTree = true).assertCountEquals(0)
        compose.onNodeWithTag("inbox.category.News").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("item.d1"), TIMEOUT)
        compose.onNodeWithTag("item.d15").assertExists()
        compose.onNodeWithTag("item.d16").assertDoesNotExist()
        compose.onNodeWithTag("inbox.filter.strip").assertExists()
        compose.onNodeWithText("Inbox · News").assertExists()
        compose.onNodeWithTag("inbox.category.all").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
    }

    @Test
    fun removeAnywayClosesAReviewThatWouldLoseWork() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d8"))
        compose.onNodeWithTag("item.d8").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.title"), TIMEOUT)
        compose.onNodeWithTag("detail.title").assertTextEquals("Review docs-audit")
        compose.onNodeWithTag("detail.main").performClick()
        // The demo refuses the first Approve with would-lose-work; the dialog shows its message.
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.loss"), TIMEOUT)
        compose.onNodeWithTag("detail.loss").assert(hasText("has uncommitted changes", substring = true))
        compose.onNodeWithTag("detail.force").assert(hasText("Remove Anyway")).performClick()
        compose.waitUntilDoesNotExist(hasTestTag("detail.loss"), TIMEOUT)
        compose.backToList()
        compose.waitUntilDoesNotExist(hasTestTag("item.d8"), TIMEOUT)
    }

    // ADR 0091: the theme is the device's, picked in Settings › Appearance.
    @Test
    fun theThemeIsPickedOnThisDeviceAndMarked() {
        launch()
        compose.openSettings()
        compose.onNodeWithTag("settings.terminal").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("terminal.theme.dracula"), TIMEOUT)
        compose.onNodeWithTag("terminal.theme.dracula").performScrollTo().performClick()
        compose.onNodeWithTag("terminal.theme.dracula").assertIsSelected()
        compose.onNodeWithTag("terminal.theme.muxa-dark").assertIsNotSelected()
        // Back to the default, so the other tests see the usual colors.
        compose.onNodeWithTag("terminal.theme.muxa-dark").performScrollTo().performClick()
        compose.onNodeWithTag("terminal.theme.muxa-dark").assertIsSelected()
    }

    // ADR 0091 Amendment 1: Automatic is a pick of its own, and an edit becomes `<id>-custom`.
    @Test
    fun automaticAndAnEditedThemeAreMarked() {
        launch()
        compose.openSettings()
        compose.onNodeWithTag("settings.terminal").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("terminal.theme.automatic"), TIMEOUT)
        compose.onNodeWithTag("terminal.theme.automatic").performScrollTo().performClick()
        compose.onNodeWithTag("terminal.theme.automatic").assertIsSelected()
        compose.onNodeWithTag("terminal.theme.muxa-dark").assertIsNotSelected()

        compose.onNodeWithTag("terminal.theme.dracula").performScrollTo().performClick()
        compose.onNodeWithTag("appearance.edit").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("edit.token.accent"), TIMEOUT)
        compose.onNodeWithTag("edit.token.accent").performScrollTo().performTextReplacement("#ff79c6")
        compose.onNodeWithTag("edit.save").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("terminal.theme.dracula-custom"), TIMEOUT)
        compose.onNodeWithTag("terminal.theme.dracula-custom").performScrollTo().assertIsSelected()
        compose.onNodeWithTag("terminal.theme.dracula").assertIsNotSelected()

        // Remove the edit: the pick goes back to the default, so other tests and the next run start clean.
        compose.onNodeWithTag("terminal.theme.dracula-custom.remove").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("terminal.theme.dracula-custom"), TIMEOUT)
        compose.onNodeWithTag("terminal.theme.muxa-dark").performScrollTo().assertIsSelected()
    }

    // Settings reads the host's settings since ADR 0074, and ADR 0075 gives every agent all its
    // Workspace's connections: the demo's settings have no linear connection, and nothing is "Default".
    @Test
    fun settingsShowsWhoUsesEachConnectionAndMcpServer() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.CONNECTIONS").performClick()
        compose.onNodeWithTag("settings.tools.app").assert(hasText("gets all its connections and MCP servers that are on", substring = true))
        compose.onNodeWithTag("settings.connection.app.github").performScrollTo()
        compose.waitUntil(TIMEOUT) {
            val text = compose.nodeText(compose.onNodeWithTag("settings.connection.app.github").fetchSemanticsNode().id)
            // A Task by its title, from the terminal list; a Routine by its name.
            "Tasks: fix-login, docs-audit" in text && "dependency-digest" in text && "last used" in text
        }
        compose.onNodeWithTag("settings.connection.app.github.secret", useUnmergedTree = true).assert(hasText("set"))
        compose.onNodeWithTag("settings.tab.MCP").performScrollTo().performClick()
        compose.onNodeWithTag("settings.mcp.app.docs").performScrollTo()
        compose.onNodeWithTag("settings.strict.app").performScrollTo().assert(hasText("only the MCP servers that are on", substring = true))
        compose.onNodeWithTag("settings.back").performScrollTo().performClick()
        compose.openWorkspaceSettings("Personal")
        compose.onNodeWithTag("settings.tab.MCP").performClick()
        compose.onNodeWithTag("settings.strict.Personal").assertDoesNotExist()
    }

    @Test
    fun aWorkspaceIsAdded() {
        launch()
        compose.openSettings()
        compose.onNodeWithTag("settings.workspace.add").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("workspace.name"), TIMEOUT)
        compose.onNodeWithTag("workspace.name").performTextInput("Lab")
        compose.onNodeWithTag("workspace.root").performTextInput("/demo/lab")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.workspace.Lab"), TIMEOUT)
        compose.onNodeWithTag("settings.workspace.Lab").assert(hasText("/demo/lab", substring = true))
    }

    @Test
    fun aConnectionWithASecretShowsSet() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.CONNECTIONS").performClick()
        compose.onNodeWithTag("settings.connection.add").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("connection.name"), TIMEOUT)
        compose.onNodeWithTag("connection.name").performTextInput("linear")
        compose.onNodeWithTag("connection.env").performTextInput("LINEAR_API_KEY")
        compose.onNodeWithTag("connection.secret").performScrollTo().performTextInput("s3cret-value")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.connection.app.linear"), TIMEOUT)
        compose.onNodeWithTag("settings.connection.app.linear.secret", useUnmergedTree = true).assert(hasText("set"))
        // The secret is write-only: nothing shows it.
        check(compose.onAllNodes(hasText("s3cret-value", substring = true), useUnmergedTree = true).fetchSemanticsNodes().isEmpty())
    }

    @Test
    fun anMcpServerIsAdded() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.MCP").performClick()
        compose.onNodeWithTag("settings.mcp.add").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("mcp.name"), TIMEOUT)
        compose.onNodeWithTag("mcp.name").performTextInput("search")
        compose.onNodeWithTag("mcp.command").performTextInput("npx")
        compose.onNodeWithTag("mcp.args").performTextInput("search-mcp")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.mcp.app.search"), TIMEOUT)
        compose.onNodeWithTag("settings.mcp.app.search").assert(hasText("npx search-mcp", substring = true))
    }

    /** ADR 0126: one tap makes a repo a Project, and its description is edited. */
    @Test
    fun aRepoStartsAProject() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.project.from.app"), TIMEOUT)
        compose.onNodeWithTag("settings.project.from.app").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.project.app"), TIMEOUT)
        compose.onNodeWithTag("settings.project.from.app").assertDoesNotExist()
        compose.onNodeWithTag("settings.project.app").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.description"), TIMEOUT)
        compose.onNodeWithTag("project.description").performTextInput("The web shop")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.project.app") and hasText("The web shop", substring = true), TIMEOUT)
    }

    // ADR 0117: the row's switch turns a server off, and editing it keeps it off.
    @Test
    fun anMcpServerIsTurnedOffAndStaysOffWhenEdited() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.MCP").performClick()
        val toggle = compose.onNodeWithTag("settings.mcp.app.docs.enabled", useUnmergedTree = true)
        toggle.performScrollTo().assertIsOn().performClick()
        compose.waitUntil(TIMEOUT) {
            compose.onAllNodes(hasTestTag("settings.mcp.app.docs.enabled") and isOff(), useUnmergedTree = true)
                .fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithTag("settings.mcp.app.docs").assert(hasText("off", substring = true))
        compose.onNodeWithTag("settings.mcp.app.docs").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("mcp.name"), TIMEOUT)
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("mcp.name"), TIMEOUT)
        compose.onNodeWithTag("settings.mcp.app.docs.enabled", useUnmergedTree = true).assertIsOff()
    }

    @Test
    fun aRoutinesInstructionsAreEdited() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.ROUTINES").performClick()
        compose.onNodeWithTag("settings.routine.app.dependency-digest").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("routine.instructions"), TIMEOUT)
        compose.onNodeWithTag("routine.instructions").assert(hasText("List the dependency updates", substring = true))
        compose.onNodeWithTag("routine.instructions").performScrollTo().performTextReplacement("Only the security fixes.")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("routine.instructions"), TIMEOUT)
        compose.onNodeWithTag("settings.routine.app.dependency-digest").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("routine.instructions"), TIMEOUT)
        compose.onNodeWithTag("routine.instructions").assert(hasText("Only the security fixes."))
    }

    @Test
    fun aBotsDecideItemShowsItsLinkProposalAndBot() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d10"))
        compose.onNodeWithTag("item.d10.bot", useUnmergedTree = true).assert(hasText("from pr-watch"))
        compose.onNodeWithTag("item.d10").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.proposal"), TIMEOUT)
        compose.onNodeWithTag("detail.bot", useUnmergedTree = true).assert(hasText("from pr-watch"))
        compose.onNodeWithTag("detail.link.0").performScrollTo().assert(hasText("PR #57: bump vite to 6.1"))
        compose.onNodeWithTag("detail.proposal.action", useUnmergedTree = true).assert(hasText("review-approve"))
        compose.onNodeWithTag("detail.proposal.target", useUnmergedTree = true).assert(hasText("example/app#57"))
        compose.onNodeWithTag("detail.proposal.content", useUnmergedTree = true).assert(hasText("Approving.", substring = true))
        compose.onNodeWithTag("detail.starttask").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.goal"), TIMEOUT)
        compose.onNodeWithTag("task.goal").assert(hasText("review-approve on example/app#57:", substring = true))
    }

    // ADR 0086: Bots replace the Routines tab; a Bot's Routines are on its page, the rest in their own section.
    @Test
    fun botsListBotsByWorkspaceThenRoutinesWithoutABot() {
        launch()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.app.pr-watch"), TIMEOUT)
        compose.onNodeWithTag("bots.workspace.app").assertExists()
        compose.onNodeWithTag("bot.app.pr-watch.count", useUnmergedTree = true).assert(hasText("3"))
        compose.onNodeWithTag("bots.list").performScrollToNode(hasTestTag("bots.routines"))
        // A failed Routine comes first.
        compose.onNodeWithTag("bots.list").performScrollToNode(hasTestTag("routine.nightly-backup"))
        compose.onNodeWithTag("routine.scan").assertDoesNotExist()
    }

    @Test
    fun aBotsHomeShowsWhatNeedsYouRunsAndIsPlanned() {
        launch()
        compose.openBot("pr-watch")
        compose.onNodeWithTag("bot.home.needsyou").assert(hasText("Needs you · 3"))
        compose.onNodeWithTag("bot.item.d10").assertExists()
        compose.onNodeWithTag("bot.terminal.t8").performScrollTo().assert(hasText("run of scan", substring = true))
        compose.onNodeWithTag("bot.planned.scan").performScrollTo()
        // An item opens on the Bot's page, with the Inbox's actions.
        compose.onNodeWithTag("bot.item.d10").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.proposal"), TIMEOUT)
        compose.onNodeWithTag("bot.item.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.home.needsyou"), TIMEOUT)
    }

    @Test
    fun aBotChatOffersFileUpload() {
        launch()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.onNodeWithTag("bot.app.pr-watch").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.conversation"), TIMEOUT)
        compose.onNodeWithTag("focus.upload").assertIsDisplayed().performClick()
    }

    // Opening a Bot's chat, or coming back to Chat from Terminal, puts the keyboard in its message field.
    @Test
    fun aBotChatOpensWithItsMessageFieldFocused() {
        launch()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.onNodeWithTag("bot.app.pr-watch").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.field"), TIMEOUT)
        val field = compose.onNodeWithTag("chat.field")
        field.assertIsFocused()
        field.performTextInput("Draft")
        compose.onNodeWithTag("bot.view.terminal").performClick()
        field.assertDoesNotExist()
        compose.onNodeWithTag("bot.view.chat").performClick()
        field.assertIsFocused().assert(hasText("Draft"))
    }

    // A Bot without a live talk lands on Home; its talk field starts a chat with the text as the first message.
    @Test
    fun aBotWithoutALiveTalkOpensOnHomeAndItsTalkFieldStartsAChat() {
        launch()
        compose.openBot("pr-watch")
        compose.onNodeWithTag("bot.tab.home").assertIsSelected()
        compose.onNodeWithTag("bot.home.talk.send").assertIsNotEnabled()
        compose.onNodeWithTag("bot.home.talk").performTextInput("Also watch the docs repo")
        compose.onNodeWithTag("bot.home.talk").performImeAction()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.conversation"), TIMEOUT)
        compose.onNodeWithTag("bot.conversation.bot", useUnmergedTree = true).assert(hasText("with pr-watch"))
        compose.waitUntilAtLeastOneExists(screenContains("Starting the agent for Talk to pr-watch · "), TIMEOUT)
        compose.onNodeWithTag("bot.conversation.back").performClick()
        compose.onNodeWithTag("bot.tab.chats").assertIsSelected()
    }

    // A Bot with a live talk lands on that talk's conversation, the first time the user picks it.
    @Test
    fun aBotWithALiveTalkOpensOnItsConversation() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d13"))
        compose.onNodeWithTag("item.d13").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("suggestion.ask"), TIMEOUT)
        compose.onNodeWithTag("suggestion.ask").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.conversation"), TIMEOUT)
        // Out to the list, then pick the Bot there.
        compose.onNodeWithTag("bot.conversation.back").performClick()
        if (compose.onAllNodesWithTag("bots.back").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("bots.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.app.pr-watch"), TIMEOUT)
        compose.onNodeWithTag("bot.app.pr-watch").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.conversation"), TIMEOUT)
        compose.onNode(hasText("Ask pr-watch: Look at the flaky login test", substring = true)).assertExists()
    }

    @Test
    fun aProposalIsAppliedFromItsChat() {
        launch()
        compose.openBot("pr-watch")
        compose.onNodeWithTag("bot.tab.chats").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.chat.t7"), TIMEOUT)
        compose.onNodeWithTag("bot.chat.t7").assert(hasText("proposal waiting", substring = true)).performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.proposal"), TIMEOUT)
        compose.onNodeWithTag("chat.list").assertExists()
        compose.onNodeWithTag("bot.proposal.apply").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("bot.proposal"), TIMEOUT)
        compose.onNodeWithTag("bot.conversation.back").performClick()
        compose.onNodeWithTag("bot.tab.routines").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.routine.nightly-sweep"), TIMEOUT)
        compose.onNodeWithTag("bot.routine.nightly-sweep.enabled").assertIsOff()
    }

    @Test
    fun aNewBotOpensItsFirstChatOnItsPage() {
        launch()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bots.new"), TIMEOUT)
        compose.onNodeWithTag("bots.new").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("newbot.name"), TIMEOUT)
        compose.onNodeWithTag("newbot.name").performTextInput("pr-watch")
        compose.onNodeWithTag("newbot.hint").assert(hasText("has a Bot named pr-watch", substring = true))
        compose.onNodeWithTag("newbot.create").assertIsNotEnabled()
        compose.onNodeWithTag("newbot.name").performTextReplacement("deps")
        compose.onNodeWithTag("newbot.description").performTextInput("Keeps the dependencies up to date")
        compose.onNodeWithTag("newbot.create").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.conversation"), TIMEOUT)
        compose.onNodeWithTag("bot.conversation.bot", useUnmergedTree = true).assert(hasText("with deps"))
        compose.onNodeWithTag("bot.conversation.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.title") and hasText("deps"), TIMEOUT)
    }

    @Test
    fun aBotWithASoulIsAdded() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.BOTS").performClick()
        compose.onNodeWithTag("settings.bot.app.pr-watch").performScrollTo().assert(hasText("4 done · 1 deleted", substring = true))
        compose.onNodeWithTag("settings.bot.add").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.name"), TIMEOUT)
        compose.onNodeWithTag("bot.name").performTextInput("issue-triage")
        compose.onNodeWithTag("bot.description").performTextInput("Sorts new issues")
        compose.onNodeWithTag("bot.soul").performScrollTo().performTextInput("You sort the new issues of example/app.")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.bot.app.issue-triage"), TIMEOUT)
        compose.onNodeWithTag("settings.bot.app.issue-triage").performScrollTo().assert(hasText("Sorts new issues", substring = true))
        compose.onNodeWithTag("settings.bot.app.issue-triage").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.soul"), TIMEOUT)
        compose.onNodeWithTag("bot.soul").assert(hasText("You sort the new issues of example/app."))
    }

    @Test
    fun aRoutinesBotAndReadOnlyAreSaved() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.ROUTINES").performClick()
        compose.onNodeWithTag("settings.routine.app.dependency-digest").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("routine.bot"), TIMEOUT)
        compose.onNodeWithTag("routine.bot").performScrollTo().performClick()
        compose.onNodeWithTag("routine.bot.pr-watch").performClick()
        compose.onNodeWithTag("routine.readonly").performScrollTo().performClick()
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("routine.bot"), TIMEOUT)
        compose.onNodeWithTag("settings.routine.app.dependency-digest").performScrollTo()
            .assert(hasText("Bot pr-watch", substring = true))
            .assert(hasText("read only", substring = true))
    }

    @Test
    fun applyingABotsSettingsProposalAddsItsRoutineAndEndsTheItem() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d12"))
        compose.onNodeWithTag("item.d12").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.settingsproposal"), TIMEOUT)
        compose.onNodeWithTag("detail.settingsproposal.0", useUnmergedTree = true).assert(hasText("Add Routine nightly-sweep (off)"))
        compose.onNodeWithTag("detail.apply").performScrollTo().performClick()
        compose.waitUntilDoesNotExist(hasTestTag("detail.settingsproposal"), TIMEOUT)
        compose.backToList()
        compose.waitUntil(TIMEOUT) {
            runCatching { compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d12")) }.isFailure
        }
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.ROUTINES").performClick()
        compose.onNodeWithTag("settings.routine.app.nightly-sweep").performScrollTo().assert(hasText("off", substring = true))
    }

    @Test
    fun acceptingTheAssistantsSuggestionChangesTheItem() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d13"))
        compose.onNodeWithTag("item.d13").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.suggestion"), TIMEOUT)
        compose.onNodeWithTag("suggestion.workspace", useUnmergedTree = true).assert(hasText("app"))
        compose.onNodeWithTag("suggestion.ask").performScrollTo().assert(hasText("Ask pr-watch"))
        compose.onNodeWithTag("suggestion.accept").performScrollTo().performClick()
        compose.waitUntilDoesNotExist(hasTestTag("detail.suggestion"), TIMEOUT)
        // The note is Markdown: its text is in the note's children.
        compose.waitUntil(TIMEOUT) { "It failed twice on CI this week." in compose.nodeText(compose.onNodeWithTag("detail.note").fetchSemanticsNode().id) }
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.title") and hasText("Look at the flaky login test"), TIMEOUT)
    }

    @Test
    fun aRoutineRunOnReviewIsSaved() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.ROUTINES").performClick()
        compose.onNodeWithTag("settings.routine.app.dependency-digest").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("routine.timing.review"), TIMEOUT)
        compose.onNodeWithTag("routine.timing.review").performClick()
        compose.onNodeWithTag("routine.timezone").assertDoesNotExist()
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("routine.timing.review"), TIMEOUT)
        compose.onNodeWithTag("settings.routine.app.dependency-digest").performScrollTo().assert(hasText("On review", substring = true))
    }

    @Test
    fun theCaptureAssistantsSettingsAreSaved() {
        launch()
        compose.openSettings()
        compose.onNodeWithTag("settings.assistant").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("assistant.enabled"), TIMEOUT)
        compose.onNodeWithTag("assistant.memory", useUnmergedTree = true).performScrollTo().assert(hasText("login go to app", substring = true))
        compose.onNodeWithTag("assistant.enabled").performScrollTo().performClick()
        compose.onNodeWithTag("assistant.soul").performScrollTo().performTextReplacement("Only name a Workspace.")
        compose.onNodeWithTag("settings.form.save").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("assistant.enabled"), TIMEOUT)
        compose.onNodeWithTag("settings.assistant").performScrollTo().assert(hasText("off", substring = true)).performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("assistant.soul"), TIMEOUT)
        compose.onNodeWithTag("assistant.soul").assert(hasText("Only name a Workspace."))
    }

    @Test
    fun talkingToABotOpensItOnTheBotsPage() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.BOTS").performClick()
        compose.onNodeWithTag("settings.bot.app.pr-watch").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.talk"), TIMEOUT)
        compose.onNodeWithTag("bot.talk").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Starting the agent for Talk to pr-watch"), TIMEOUT)
        // A talk opens on its Bot's page, not in Focus (ADR 0086).
        compose.onNodeWithTag("bot.conversation.bot", useUnmergedTree = true).assert(hasText("with pr-watch"))
    }

    @Test
    fun aBotIsSetUpByTalking() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.tab.BOTS").performClick()
        compose.onNodeWithTag("settings.bot.talk").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bot.setup.name"), TIMEOUT)
        compose.onNodeWithTag("bot.setup.name").performTextInput("Issue Triage")
        compose.onNodeWithTag("bot.setup.start").assertIsNotEnabled()
        compose.onNodeWithTag("bot.setup.name").performTextReplacement("issue-triage")
        compose.onNodeWithTag("bot.setup.start").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Starting the agent for Talk to issue-triage"), TIMEOUT)
    }

    @Test
    fun requestChangesTypesTheCommentToTheAgent() {
        launch()
        compose.onNodeWithTag("item.d1").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.changes"), TIMEOUT)
        compose.onNodeWithTag("detail.changes").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.comment"), TIMEOUT)
        compose.onNodeWithTag("detail.comment").performTextInput("Use a 30 s margin")
        compose.onNodeWithTag("detail.comment.send").performClick()
        compose.backToList()
        compose.waitUntilDoesNotExist(hasTestTag("item.d1"), TIMEOUT)
        openTask("t1")
        compose.waitUntilAtLeastOneExists(screenContains("Use a 30 s margin"), TIMEOUT)
    }

    @Test
    fun retryRunsTheFailedRoutineAgain() {
        launch()
        compose.onNodeWithTag("item.d5").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.main"), TIMEOUT)
        compose.onNodeWithTag("detail.main").assertTextEquals("Retry")
        compose.onNodeWithTag("detail.main").performClick()
        compose.backToList()
        compose.waitUntilDoesNotExist(hasTestTag("item.d5"), TIMEOUT)
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bots.list"), TIMEOUT)
        compose.onNodeWithTag("bots.list").performScrollToNode(hasTestTag("routine.nightly-backup"))
        compose.onNodeWithTag("routine.nightly-backup").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Running since"), TIMEOUT)
    }

    @Test
    fun aFoundLoginBecomesASubscription() {
        launch()
        compose.openSettings()
        compose.onNodeWithTag("settings.found.add.claude-app").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.sub.claude-app"), TIMEOUT)
        compose.onNodeWithTag("settings.found.add.claude-app").assertDoesNotExist()
        compose.onNodeWithTag("settings.sub.claude-personal").performScrollTo().assert(hasText("82% of 5 h", substring = true))
    }

    @Test
    fun usageShowsEachSubscriptionsLastReport() {
        launch()
        compose.openSettings()
        compose.onNodeWithTag("usage.claude-personal").performScrollTo()
        // Each window's meter is its own element inside the card.
        compose.onNode(hasContentDescription("82% of 5 h", substring = true) and hasAnyAncestor(hasTestTag("usage.claude-personal"))).assertExists()
        compose.onNodeWithTag("usage.claude-spare").performScrollTo()
            .assert(hasText("No data yet. It shows after the first agent on this login answers."))
        // Today's tokens: a Task whose agent still runs goes by its name.
        compose.onNodeWithTag("usage.workspaces").performScrollTo().assert(hasText("1.2M in · 84k out · 9.4M cached", substring = true))
        compose.onNodeWithTag("usage.task.app-fix-login").performScrollTo().assert(hasText("fix-login"))
        // Its row opens the Task.
        compose.onNodeWithTag("usage.task.app-fix-login").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.terminal.t1"), TIMEOUT)
    }

    /** ADR 0103 §4: Use makes a login Current for the next Tasks; switching when full is the Workspace's choice. */
    @Test
    fun useMakesASubscriptionCurrentForNextTasks() {
        launch()
        compose.openWorkspaceSettings("Personal")
        compose.onNodeWithTag("settings.subs.current.claude-personal").performScrollTo()
        compose.onNodeWithTag("settings.subs.use.claude-spare").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.subs.current.claude-spare"), TIMEOUT)
        compose.onNodeWithTag("settings.subs.use.claude-personal").assertExists()
        compose.onNodeWithTag("settings.subs.switch").performScrollTo().assertIsOn().performClick()
        compose.waitUntil(TIMEOUT) {
            compose.onAllNodes(hasTestTag("settings.subs.switch") and isOff()).fetchSemanticsNodes().isNotEmpty()
        }
    }

    @Test
    fun startTaskNamesTheSubscriptionItRunsOn() {
        launch()
        // app lists no subscription until its env login is adopted.
        compose.openSettings()
        compose.onNodeWithTag("settings.found.add.claude-app").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.sub.claude-app"), TIMEOUT)
        // A tablet's Settings is a sheet over Home.
        if (compose.onAllNodesWithTag("settings.close").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("settings.close").performClick()
        openNewTask()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.subscription"), TIMEOUT)
        compose.onNodeWithTag("task.subscription").performScrollTo().assert(hasText("Runs on claude-app · no data yet"))
    }

    /** ADR 0137. */
    @Test
    fun aTaskStartsOnThePickedAgent() {
        launch()
        openNewTask()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.agent"), TIMEOUT)
        compose.onNodeWithTag("task.agent").performScrollTo().assert(hasText("Agent: Default (Claude Code)"))
        compose.onNodeWithTag("task.chrome").assertExists()
        compose.onNodeWithTag("task.agent").performClick()
        compose.onNodeWithTag("task.agent.pick.codex").performClick()
        compose.onNodeWithTag("task.agent").assert(hasText("Agent: Codex"))
        compose.onNodeWithTag("task.chrome").assertDoesNotExist()
        compose.onNodeWithTag("task.title").performTextInput("Add rate limits")
        compose.onNodeWithTag("task.start").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("started.open"), TIMEOUT)
    }

    @Test
    fun aTaskStartsFromTheSheetWithALoop() {
        launch()
        openNewTask()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.repo"), TIMEOUT)
        compose.onNodeWithTag("task.title").performTextInput("Add rate limits")
        compose.onNodeWithTag("task.repo").performScrollTo().performClick()
        compose.onNodeWithTag("task.repo.app").performClick()
        compose.onNodeWithTag("task.branch").performScrollTo().performTextInput("rate-limits")
        compose.onNodeWithTag("task.loop").performScrollTo().performClick()
        compose.onNodeWithTag("task.check.make lint").performScrollTo().performClick()
        compose.onNodeWithTag("task.start").performClick()
        // The user stays in Projects; the notice opens the Task (ADR 0127).
        compose.waitUntilAtLeastOneExists(hasTestTag("started.open"), TIMEOUT)
        compose.onNodeWithTag("task.sheet").assertDoesNotExist()
        compose.onNodeWithTag("focus.pane").assertDoesNotExist()
        compose.onNodeWithTag("started.open").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Starting the agent for Add rate limits"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasText("Loop 0/3"), TIMEOUT)
    }

    @Test
    fun startTaskSaysWhatTheWorkspacesAgentsGet() {
        launch()
        openNewTask()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.tools"), TIMEOUT)
        compose.onNodeWithTag("task.tools").performScrollTo().assert(hasText("This Workspace's agents get: github, linear · MCP: docs"))
        compose.onNodeWithTag("task.connection.github").assertDoesNotExist()
    }

    @Test
    fun startTaskOnAnItemTakesItsTitle() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d6"))
        compose.onNodeWithTag("item.d6").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.starttask"), TIMEOUT)
        compose.onNodeWithTag("detail.starttask").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.title"), TIMEOUT)
        compose.onNodeWithTag("task.title").assert(hasText("Renew the domain"))
        compose.waitUntilAtLeastOneExists(hasTestTag("task.workspace") and hasText("Workspace: Personal"), TIMEOUT)
    }

    @Test
    fun resumeTaskOpensTheAgentAndTakesTheItemOutOfTheInbox() {
        launch()
        compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d9"))
        compose.onNodeWithTag("item.d9").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.resume"), TIMEOUT)
        compose.onNodeWithTag("detail.title").assertTextEquals("Resume: Tidy the release notes")
        compose.onNodeWithTag("detail.starttask").assertDoesNotExist()
        compose.onNodeWithTag("detail.resume").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Starting the agent for Tidy the release notes"), TIMEOUT)
        // Back leads to the item the Task was resumed from (ADR 0127), which a phone shows alone.
        compose.onNodeWithTag("focus.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.title"), TIMEOUT)
        compose.backToList()
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
        // Scrolling the whole list finds no d9.
        compose.waitUntil(TIMEOUT) {
            runCatching { compose.onNodeWithTag("inbox.list").performScrollToNode(hasTestTag("item.d9")) }.isFailure
        }
    }

    @Test
    fun anItemsNoteShowsAsMarkdown() {
        launch()
        compose.onNodeWithTag("item.d3").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.note"), TIMEOUT)
        compose.onNode(hasText("pgvector", substring = true), useUnmergedTree = true).assertExists()
        compose.onNode(hasText("Plan: upgrade them", substring = true), useUnmergedTree = true).assertExists()
        compose.onAllNodes(hasText("**", substring = true), useUnmergedTree = true).assertCountEquals(0)
        compose.onAllNodes(hasText("- `", substring = true), useUnmergedTree = true).assertCountEquals(0)
    }

    @Test
    fun anItemsNoteCopiesAsWritten() {
        launch()
        compose.onNodeWithTag("item.d3").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.note.copy"), TIMEOUT)
        compose.onNodeWithTag("detail.note.copy").performClick()
        var clip: String? = null
        scenario?.onActivity { clip = it.getSystemService(ClipboardManager::class.java)?.primaryClip?.getItemAt(0)?.text?.toString() }
        assertTrue("copied: $clip", clip.orEmpty().startsWith("Two extensions need a new version first:\n\n- `pgvector` 0.8"))
    }

    @Test
    fun makeItATaskOnAReadItemTakesItsTitleAndNote() {
        launch()
        compose.onNodeWithTag("item.d4").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.maketask"), TIMEOUT)
        compose.onNodeWithTag("detail.starttask").assertDoesNotExist()
        compose.onNodeWithTag("detail.maketask").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.title"), TIMEOUT)
        compose.onNodeWithTag("task.title").assert(hasText("Weekly dependency digest"))
        compose.onNodeWithTag("task.goal").assert(hasText("3 updates, 1 security fix."))
        compose.waitUntilAtLeastOneExists(hasTestTag("task.workspace") and hasText("Workspace: app"), TIMEOUT)
    }

    @Test
    fun otherTerminalsSitApartFromTheTasksAndStartClosed() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.thread.th1"), TIMEOUT)
        compose.onNodeWithTag("work.thread.th2").assertExists()
        compose.onNodeWithTag("terminal.t3").assertDoesNotExist()
        compose.onNodeWithTag("terminal.t4").assertDoesNotExist()
        compose.onNodeWithTag("terminals.other").assert(hasText("Other terminals", ignoreCase = true)).performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("terminal.t4"), TIMEOUT)
        // Without a name or a label, a terminal is called by its id.
        compose.onNodeWithTag("terminal.t4").assert(hasText("Terminal t4"))
        compose.onNodeWithTag("terminal.t3").assert(hasText("shell"))
        compose.onNodeWithTag("terminals.other").performScrollTo().performClick()
        compose.waitUntilDoesNotExist(hasTestTag("terminal.t4"), TIMEOUT)
    }

    @Test
    fun aTaskIsPausedAndResumedFromItsRowMenu() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        // The demo ships one paused Task.
        openProject()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.thread.th4") and hasText("paused"), TIMEOUT)
        openThread("th1")
        compose.onNodeWithTag("thread.task.t1").performScrollTo().performTouchInput { longClick() }
        compose.waitUntilAtLeastOneExists(hasTestTag("task.menu.pause"), TIMEOUT)
        compose.onNodeWithTag("task.menu.pause").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.task.t1") and isPaused, TIMEOUT)
        compose.onNodeWithTag("thread.task.t1").performTouchInput { longClick() }
        compose.waitUntilAtLeastOneExists(hasTestTag("task.menu.resume"), TIMEOUT)
        compose.onNodeWithTag("task.menu.resume").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("thread.task.t1"), TIMEOUT)
        // The new agent keeps the Task's title.
        compose.waitUntilAtLeastOneExists(hasThreadTaskTag and hasText("fix-login") and !isPaused, TIMEOUT)
    }

    @Test
    fun aTaskJoinsAThreadAndTheThreadIsMarkedDone() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        compose.onNodeWithTag("thread.more").performClick()
        compose.onNodeWithTag("thread.newtask").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.thread"), TIMEOUT)
        compose.onNodeWithTag("task.title").performTextReplacement("Write the login tests")
        compose.onNodeWithTag("task.start").performClick()
        compose.waitUntilAtLeastOneExists(hasThreadTaskTag and hasText("Write the login tests"), TIMEOUT)
        // The new agent still works, so Done asks; Cancel changes nothing.
        markThreadDone()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.done.loss") and hasText("still works", substring = true), TIMEOUT)
        compose.onNodeWithTag("thread.done.cancel").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.state") and hasText("Open", substring = true), TIMEOUT)
        markThreadDone()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.done.force"), TIMEOUT)
        compose.onNodeWithTag("thread.done.force").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.state") and hasText("Done", substring = true), TIMEOUT)
    }

    /** A message without a Workspace says where it went (ADR 0128), and its Task shows as a Thread there. */
    @Test
    fun aMessageWithoutAPlaceStartsAThread() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        write("The login fails after an hour", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Sent to app"), TIMEOUT)
        compose.onNodeWithTag("focus.pane").assertDoesNotExist()
        openProject()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.thread.th5"), TIMEOUT)
    }

    /** The host is not sure of the place, so the user picks one. */
    @Test
    fun aMessageAsksForItsPlace() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        write("Plan the offsite somewhere", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Where does this belong?"), TIMEOUT)
        compose.onNodeWithTag("filing.places").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.place.Launch · Personal"), TIMEOUT)
        compose.onNodeWithTag("filing.place.Launch · Personal").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Sent to Launch · Personal"), TIMEOUT)
        compose.onNodeWithTag("filing.drop").performScrollTo().performClick()
        compose.waitUntilDoesNotExist(hasTestTag("filing.state"), TIMEOUT)
    }

    /** A Project's page shows the Bot's answer, which leads to its chat; Back returns to the list. */
    @Test
    fun aProjectsPageShowsTheAnswerToItsMessage() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openProject("Launch")
        write("Write to the press", "project")
        val answer = hasTestTag("project.answer") and hasText("I started a Task for this", substring = true)
        compose.waitUntilAtLeastOneExists(answer, TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("project.thread.th5"), TIMEOUT)
        compose.onNodeWithTag("project.answer").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.chat.note"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user"), TIMEOUT)
    }

    /** The list says that the Bot works on a Project's message, then that the answer waits, until the user reads it (ADR 0141). */
    @Test
    fun aProjectShowsTheBotsAnswerUntilItIsRead() {
        launch(MainActivity.EXTRA_DEMO_SLOW_BOT)
        compose.onNodeWithTag("mode.work").performClick()
        openProject("Launch")
        write("What is left to do?", "project")
        compose.waitUntilAtLeastOneExists(hasTestTag("project.answer"), TIMEOUT)
        compose.onNodeWithTag("work.back").performClick()
        val row = hasTestTag("work.project.Launch")
        compose.waitUntilAtLeastOneExists(row and hasText("Bot working"), TIMEOUT)
        compose.onNode(hasTestTag("work.project.none.app") and hasText("Bot working")).assertDoesNotExist()
        compose.waitUntilAtLeastOneExists(row and hasText("New reply"), TIMEOUT)
        openProject("Launch")
        compose.waitUntilAtLeastOneExists(hasTestTag("project.answer") and hasText("Two letters", substring = true), TIMEOUT)
        compose.onNodeWithTag("work.back").performClick()
        compose.waitUntilAtLeastOneExists(row, TIMEOUT)
        compose.waitUntilDoesNotExist(hasText("New reply"), TIMEOUT)
    }

    /** Unsent text and files stay with their Project, and its Chat has its own (ADR 0146). */
    @Test
    fun anUnsentMessageStaysWithItsProject() {
        fun back() {
            backFromProject()
            compose.waitUntilAtLeastOneExists(hasTestTag("work.project.Launch"), TIMEOUT)
        }
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openProject()
        compose.onNodeWithTag("project.field").performTextInput("Half a sentence")
        paste(imageClip("draft.png", 40), "project")
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("project.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.field"), TIMEOUT)
        compose.onNode(hasTestTag("chat.field") and hasText("Half a sentence")).assertDoesNotExist()
        compose.onNodeWithTag("chat.field").performTextInput("In Chat")
        compose.onNodeWithTag("project.threads").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.field") and hasText("Half a sentence"), TIMEOUT)
        back()
        openProject("Launch")
        compose.waitUntilAtLeastOneExists(hasTestTag("project.field"), TIMEOUT)
        compose.onNode(hasTestTag("project.field") and hasText("Half a sentence")).assertDoesNotExist()
        compose.onNodeWithTag("image.0").assertDoesNotExist()
        back()
        openProject()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.field") and hasText("Half a sentence"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("project.send").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("project.field") and hasText("Half a sentence"), TIMEOUT)
        compose.onNodeWithTag("project.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.field") and hasText("In Chat"), TIMEOUT)
    }

    /** The Bot's actions of one Project do not show in another one's Chat (ADR 0141). */
    @Test
    fun aProjectsChatShowsItsOwnActions() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openProject()
        write("Tidy the login page", "project")
        compose.waitUntilAtLeastOneExists(hasTestTag("project.answer"), TIMEOUT)
        compose.onNodeWithTag("project.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("workspacebot.action.start-task"), TIMEOUT)
        compose.onNodeWithTag("work.back").performClick()
        openProject("Launch")
        compose.onNodeWithTag("project.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.chat.note"), TIMEOUT)
        compose.onNodeWithTag("workspacebot.action.start-task").assertDoesNotExist()
    }

    /** New Project and a Project's settings open its Workspace in Settings. */
    @Test
    fun aProjectsSettingsOpenItsWorkspace() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openProject("Launch")
        compose.onNodeWithTag("project.settings").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.detail.Personal"), TIMEOUT)
    }

    /** Sends [text] with the message field named [part]. */
    private fun write(text: String, part: String) {
        compose.waitUntilAtLeastOneExists(hasTestTag("$part.field"), TIMEOUT)
        compose.onNodeWithTag("$part.field").performTextInput(text)
        compose.onNodeWithTag("$part.send").performClick()
    }

    /** Focus opens over the place the user was in, and Back returns there (ADR 0127). */
    @Test
    fun backFromFocusReturnsToTheThread() {
        launch()
        openTask("t1")
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.back"), TIMEOUT)
        compose.onNodeWithTag("focus.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.title") and hasText("fix-login"), TIMEOUT)
    }

    /** The Workspace Bot (ADR 0124): a message starts a Task, and its row opens it. */
    @Test
    fun aMessageToTheWorkspaceBotStartsATask() {
        launch()
        compose.waitUntilAtLeastOneExists(hasTestTag("workspacebot.open"), TIMEOUT)
        compose.onNodeWithTag("workspacebot.open").performClick()
        write("The login fails after an hour", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("work.chat"), TIMEOUT)
        compose.onNodeWithTag("work.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("workspacebot.action.start-task"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user"), TIMEOUT)
        compose.onNode(hasText("Open") and opensStartedTask).performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.pane"), TIMEOUT)
    }

    /** A plan (ADR 0125) waits in the Inbox, and its approval starts the first step. */
    @Test
    fun aPlanIsApprovedFromTheInbox() {
        launch()
        compose.waitUntilAtLeastOneExists(hasTestTag("workspacebot.open"), TIMEOUT)
        compose.onNodeWithTag("workspacebot.open").performClick()
        write("Plan the passkey login", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("work.chat"), TIMEOUT)
        compose.onNodeWithTag("work.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("workspacebot.action.plan"), TIMEOUT)
        // On a phone the page covers the tabs.
        backFromProject()
        compose.onNodeWithTag("home.part.Inbox").performClick()
        val item = hasText("Approve the plan: Plan the passkey login")
        compose.waitUntilAtLeastOneExists(item, TIMEOUT)
        compose.onAllNodes(item).onFirst().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("plan.step.change"), TIMEOUT)
        compose.onNodeWithTag("detail.main").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("plan.step.change"), TIMEOUT)
    }

    /** A Thread opens on what waits and its outputs, with Approve at the bottom (ADR 0132); the Inbox follows. */
    @Test
    fun aReviewIsApprovedInItsThread() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.wait.d1"), TIMEOUT)
        compose.onNodeWithTag("thread.wait.d1.task", useUnmergedTree = true).assertTextEquals("fix-login")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.output.screenshots/login.png"), TIMEOUT)
        compose.onNodeWithTag("thread.link.0").assertExists()
        // Without a scroll.
        compose.onNodeWithTag("detail.main").assertIsDisplayed()
        compose.onNodeWithTag("thread.field").assertIsDisplayed()
        compose.onNodeWithTag("detail.main").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("thread.waits"), TIMEOUT)
        // The Task closed; its outputs still open.
        compose.onNodeWithTag("thread.output.PLAN.md").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("output.title") and hasText("PLAN.md"), TIMEOUT)
        compose.onNodeWithTag("output.error").assertDoesNotExist()
        compose.onNodeWithTag("output.close").performClick()
        backFromProject()
        backFromProject()
        compose.onNodeWithTag("home.part.Inbox").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d2"), TIMEOUT)
        compose.onNodeWithTag("item.d1").assertDoesNotExist()
    }

    /** ADR 0139: all outputs as one zip, saved with the system's save screen. The app keeps no copy. */
    @Test
    fun downloadAllSavesTheOutputsInAZip() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.download"), TIMEOUT)
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val device = UiDevice.getInstance(instrumentation)
        val folder = File(instrumentation.targetContext.cacheDir, "outputs")
        // A run that was killed may have left one.
        val before = folder.list().orEmpty().toSet()
        fun noneWaits() = folder.list().orEmpty().toSet() == before

        // Back picks no place: nothing is saved, and the button is there again.
        compose.onNodeWithTag("thread.download").performScrollTo().performClick()
        assertTrue(device.wait(Until.hasObject(By.text("fix-login.zip")), TIMEOUT))
        backFromSaveScreen(device)
        compose.waitUntil(TIMEOUT) { noneWaits() }

        compose.onNodeWithTag("thread.download").performScrollTo().performClick()
        val field = checkNotNull(device.wait(Until.findObject(By.text("fix-login.zip")), TIMEOUT))
        // A name of its own: the device may have files of the user.
        val name = "muxa-test-${Random.nextInt(Int.MAX_VALUE)}.zip"
        field.text = name
        // Save, in the language of the device.
        checkNotNull(device.wait(Until.findObject(By.res("android:id/button1").enabled(true)), TIMEOUT)).click()
        compose.waitUntil(TIMEOUT) { noneWaits() }
        compose.onNodeWithTag("thread.download.error").assertDoesNotExist()
        compose.onNodeWithTag("thread.download.missing").assertDoesNotExist()
        val path = device.executeShellCommand("find /sdcard/ -name $name").trim()
        assertTrue("saved as $name", path.endsWith(name))
        try {
            val listed = device.executeShellCommand("unzip -l $path")
            for (file in listOf("fix-login/PLAN.md", "fix-login/screenshots/login.png", "fix-login/design/login.html")) {
                assertTrue(listed, file in listed)
            }
        } finally {
            device.executeShellCommand("rm $path")
        }
    }

    /** The first Back may only hide the keyboard. */
    private fun backFromSaveScreen(device: UiDevice) {
        repeat(3) {
            if (device.hasObject(By.text("fix-login.zip"))) device.pressBack()
            device.wait(Until.gone(By.text("fix-login.zip")), 2_000)
        }
        assertFalse(device.hasObject(By.text("fix-login.zip")))
    }

    /** The user looks at an output and asks for a change without leaving it. */
    @Test
    fun changesAreRequestedOverAnOutput() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.output.screenshots/login.png"), TIMEOUT)
        compose.onNodeWithTag("thread.output.screenshots/login.png").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("output.image"), TIMEOUT)
        val over = hasAnyAncestor(isDialog())
        compose.onNode(hasTestTag("detail.main") and over).assertIsDisplayed()
        compose.onNode(hasTestTag("thread.field") and over).performTextInput("Use a 30 s margin")
        // Text and Approve do not mix.
        compose.waitUntilDoesNotExist(hasTestTag("detail.main") and over, TIMEOUT)
        compose.onNode(hasTestTag("thread.to") and over).assertTextEquals("To: fix-login")
        compose.onNode(hasTestTag("thread.send") and over).performClick()
        compose.waitUntilDoesNotExist(hasTestTag("output.title"), TIMEOUT)
        compose.waitUntilDoesNotExist(hasTestTag("thread.waits"), TIMEOUT)
        // Nothing waits now: the field writes to the Task's agent.
        write("Add a test too", "thread")
        compose.waitUntil(TIMEOUT) { compose.onAllNodes(hasTestTag("thread.field") and hasText("Add a test too")).fetchSemanticsNodes().isEmpty() }
        compose.onNodeWithTag("thread.error").assertDoesNotExist()
    }

    /** A keyboard's arrows show every kind of output, there and back, without a tap; each press moves once. */
    @Test
    fun theArrowKeysMoveThroughTheOutputs() {
        openOutput("PLAN.md")
        press(KeyEvent.KEYCODE_DPAD_LEFT)
        for (name in listOf("login.png", "login.html", "test-results.txt", "test-results.txt")) {
            press(KeyEvent.KEYCODE_DPAD_RIGHT)
            showsOutput(name)
        }
        for (name in listOf("login.html", "login.png", "PLAN.md")) {
            press(KeyEvent.KEYCODE_DPAD_LEFT)
            showsOutput(name)
        }
    }

    /** A tap gives the page the keyboard; its input keeps the arrows, the rest of it does not. */
    @Test
    fun theArrowKeysMoveAfterATapInThePage() {
        openOutput("design/login.html")
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        checkNotNull(device.wait(Until.findObject(By.clazz("android.widget.EditText").textContains("anna@")), TIMEOUT)).click()
        device.waitForIdle()
        press(KeyEvent.KEYCODE_DPAD_LEFT)
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        showsOutput("login.html")
        checkNotNull(device.wait(Until.findObject(By.text("Stay signed in")), TIMEOUT)).click()
        device.waitForIdle()
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        showsOutput("test-results.txt")
    }

    /** The field under the output keeps the arrows. */
    @Test
    fun theArrowKeysStayInTheFieldUnderAnOutput() {
        openOutput("screenshots/login.png")
        val field = compose.onNode(hasTestTag("thread.field") and hasAnyAncestor(isDialog()))
        field.performClick()
        field.performTextInput("ac")
        press(KeyEvent.KEYCODE_DPAD_LEFT)
        field.performTextInput("b")
        field.assertTextContains("abc")
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        showsOutput("login.png")
    }

    /** Documents step in the list's order; a page with its own arrow keys keeps them once tapped. */
    @Test
    fun theArrowKeysMoveThroughTheReadersDocuments() {
        launch()
        compose.onNodeWithTag("needsyou.t2").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.reader"), TIMEOUT)
        compose.onNodeWithTag("focus.reader").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.file.PLAN.md"), TIMEOUT)
        compose.onNodeWithTag("reader.file.PLAN.md").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.position") and hasText("1 of 5"), TIMEOUT)
        for (name in listOf("TASK.md", "report.md", "login.html", "slides.html")) {
            press(KeyEvent.KEYCODE_DPAD_RIGHT)
            compose.waitUntilAtLeastOneExists(hasTestTag("reader.path") and hasText(name), TIMEOUT)
        }
        val device = UiDevice.getInstance(InstrumentationRegistry.getInstrumentation())
        checkNotNull(device.wait(Until.findObject(By.text("Slide 1")), TIMEOUT)).click()
        device.waitForIdle()
        press(KeyEvent.KEYCODE_DPAD_RIGHT)
        assertTrue(device.wait(Until.hasObject(By.text("Slide 2")), TIMEOUT))
        press(KeyEvent.KEYCODE_DPAD_LEFT)
        assertTrue(device.wait(Until.hasObject(By.text("Slide 1")), TIMEOUT))
        compose.onNodeWithTag("reader.path").assertTextEquals("slides.html")
        compose.onNodeWithTag("reader.previous").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.path") and hasText("login.html"), TIMEOUT)
    }

    private fun openOutput(path: String) {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.output.$path"), TIMEOUT)
        compose.onNodeWithTag("thread.output.$path").performScrollTo().performClick()
        showsOutput(path.substringAfterLast('/'))
    }

    /** The name stays: a key that counted twice has had the time to. */
    private fun showsOutput(name: String) {
        compose.waitUntilAtLeastOneExists(hasTestTag("output.title") and hasText(name), TIMEOUT)
        SystemClock.sleep(400)
        compose.onNodeWithTag("output.title").assertTextEquals(name)
        compose.onNodeWithTag("output.error").assertDoesNotExist()
    }

    /** Through the window, as a keyboard's press comes. */
    private fun press(key: Int) {
        compose.waitForIdle()
        InstrumentationRegistry.getInstrumentation().sendKeyDownUpSync(key)
        SystemClock.sleep(300)
    }

    /** Chat writes to the agent without its terminal. */
    @Test
    fun aThreadsChatWritesToItsTask() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        compose.onNodeWithTag("thread.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.list"), TIMEOUT)
        write("Keep one timer", "chat")
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user") and hasText("Keep one timer", substring = true), TIMEOUT)
        compose.onNodeWithTag("thread.chat.close").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("chat.list"), TIMEOUT)
    }

    /** Images show over the field until the user sends, then go with the text as one message (ADR 0133). */
    @Test
    fun pastedImagesGoWithTheMessage() {
        launch()
        openThreadChat("th1")
        compose.onNodeWithTag("chat.field").performTextInput("The button is cut off")
        paste(imageClip("cut off.png", 40))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        // Over 10 MB, which the host refuses: it goes as a smaller JPEG.
        paste(imageClip("noise.png", 2000))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.1"), 3 * TIMEOUT)
        paste(imageClip("third.png", 40))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.2"), TIMEOUT)
        compose.onNodeWithTag("image.remove.2").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("image.2"), TIMEOUT)
        compose.onAllNodesWithTag("chat.user").assertCountEquals(1)
        compose.onNodeWithTag("chat.send").performClick()
        val message = "The button is cut off\n\nImage: .muxa/uploads/cut-off.png\nImage: .muxa/uploads/noise.jpg"
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user") and hasText(message, substring = true), 3 * TIMEOUT)
        compose.waitUntilDoesNotExist(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("chat.field").assertTextEquals("Reply, or tell it what to change", includeEditableText = false)
        // Without a text.
        paste(imageClip("alone.png", 40))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("chat.send").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user") and hasText("Image: .muxa/uploads/alone.png"), TIMEOUT)
    }

    /** Another type of file shows its name, and the message calls it a file (ADR 0136). */
    @Test
    fun aCopiedFileGoesWithTheMessage() {
        launch()
        openThreadChat("th1")
        compose.onNodeWithTag("chat.field").performTextInput("Read these")
        paste(fileClip("Q4 report.pdf", "application/pdf", 3000))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0") and hasText("Q4-report.pdf"), TIMEOUT)
        paste(imageClip("shot.png", 40))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.1"), TIMEOUT)
        // The host refuses it, so it does not go in.
        paste(fileClip("big.zip", "application/zip", 11 * 1024 * 1024))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.error") and hasText("big.zip is larger than 10 MB."), 3 * TIMEOUT)
        compose.onNodeWithTag("image.2").assertDoesNotExist()
        compose.onNodeWithTag("chat.send").performClick()
        val message = "Read these\n\nFile: .muxa/uploads/Q4-report.pdf\nImage: .muxa/uploads/shot.png"
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user") and hasText(message, substring = true), TIMEOUT)
    }

    @Test
    fun theAttachButtonOffersPhotosAndFiles() {
        launch()
        openThreadChat("th1")
        // The Thread's own field is under the Chat.
        compose.onAllNodesWithTag("image.add").onLast().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("image.add.photos"), TIMEOUT)
        compose.onNodeWithTag("image.add.files").assertExists()
    }

    /** A file for the Bot waits on the host with its message, as an image does. */
    @Test
    fun aFileGoesToTheBotOncePlaced() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.field"), TIMEOUT)
        compose.onNodeWithTag("work.field").performTextInput("Tidy this up somewhere")
        paste(fileClip("spec.pdf", "application/pdf", 3000), "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("work.send").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Tidy this up somewhere · 1 file"), TIMEOUT)
        compose.waitUntilDoesNotExist(hasTestTag("image.0"), TIMEOUT)
    }

    /** An office app puts a picture beside copied text: the text pastes, as before. */
    @Test
    fun textPastesOverItsPicture() {
        launch()
        openThreadChat("th1")
        paste(imageClip("cell.png", 40).apply { addItem(ClipData.Item("12 passed")) })
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.field") and hasText("12 passed", substring = true), TIMEOUT)
        compose.onNodeWithTag("image.0").assertDoesNotExist()
    }

    /** The host refuses a message while the agent waits on a choice: the text and the image stay. */
    @Test
    fun aMessageThatDidNotGoKeepsItsImage() {
        launch()
        openThreadChat("th2")
        compose.onNodeWithTag("chat.field").performTextInput("Look at this")
        paste(imageClip("kept.png", 40))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("chat.send").performClick()
        compose.waitUntil(TIMEOUT) { compose.onAllNodes(hasText("waits on a choice", substring = true)).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithTag("image.0").assertExists()
        compose.onNodeWithTag("chat.field").assertTextEquals("Look at this")
    }

    /** A review's field takes an image. */
    @Test
    fun anImageGoesWithRequestedChanges() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        paste(imageClip("review.png", 40), "thread")
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("thread.send").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("thread.waits"), TIMEOUT)
        compose.waitUntilDoesNotExist(hasTestTag("image.0"), TIMEOUT)
    }

    /** The image waits on the host until the user picked the place, then the Bot has it (ADR 0134). */
    @Test
    fun anImageGoesToTheBotOncePlaced() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.field"), TIMEOUT)
        compose.onNodeWithTag("work.field").performTextInput("Tidy this up somewhere")
        paste(imageClip("shelf.png", 40), "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("work.send").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Where does this belong?"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasText("Tidy this up somewhere · 1 image"), TIMEOUT)
        compose.waitUntilDoesNotExist(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("filing.places").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.place.app"), TIMEOUT)
        compose.onNodeWithTag("filing.place.app").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Sent to app"), TIMEOUT)
        openProject()
        compose.onNodeWithTag("project.more").performClick()
        compose.onNodeWithTag("project.openchat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user") and hasText("Image: .muxa/uploads/shelf-", substring = true), TIMEOUT)
    }

    /** A Thread's field that answers a plan writes to the Bot, with the image. */
    @Test
    fun anImageGoesWithAChangeToAPlan() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        write("Plan the passkey login", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Sent to app"), TIMEOUT)
        openThread("th5")
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.main") and hasText("Approve Plan"), TIMEOUT)
        compose.onNodeWithTag("thread.field").performTextInput("Like this")
        paste(imageClip("sketch.png", 40), "thread")
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("thread.send").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("image.0"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasText("Image: .muxa/uploads/sketch-", substring = true), TIMEOUT)
    }

    /** A host before ADR 0134 would lose the image, so the field says so and adds nothing. */
    @Test
    fun anOldHostSaysThatTheBotTakesNoImage() {
        launch(MainActivity.EXTRA_DEMO_OLD)
        compose.onNodeWithTag("mode.work").performClick()
        openProject()
        paste(imageClip("bot.png", 40), "project")
        compose.waitUntilAtLeastOneExists(hasTestTag("image.error") and hasText("This host cannot give the Bot a file", substring = true), TIMEOUT)
        compose.onNodeWithTag("image.0").assertDoesNotExist()
    }

    /** Images stay with the draft over a look at the terminal. */
    @Test
    fun anImageStaysOverALookAtTheTerminal() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        if (compose.onAllNodesWithTag("thread.opentask").fetchSemanticsNodes().isEmpty()) compose.onNodeWithTag("thread.more").performClick()
        compose.onNodeWithTag("thread.opentask").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.chat"), TIMEOUT)
        compose.onNodeWithTag("focus.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.field"), TIMEOUT)
        paste(imageClip("focus.png", 40))
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("focus.terminal").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("chat.field"), TIMEOUT)
        compose.onNodeWithTag("focus.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("image.0"), TIMEOUT)
        compose.onNodeWithTag("chat.send").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.user") and hasText("Image: .muxa/uploads/focus.png"), TIMEOUT)
    }

    private fun openThreadChat(id: String) {
        compose.onNodeWithTag("mode.work").performClick()
        openThread(id)
        compose.onNodeWithTag("thread.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.list"), TIMEOUT)
    }

    /** As another app copies an image: its address in the device's media, and nothing of it in the clipboard. */
    private fun imageClip(name: String, side: Int): ClipData {
        val resolver = ApplicationProvider.getApplicationContext<android.content.Context>().contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, name)
            put(MediaStore.Images.Media.MIME_TYPE, "image/png")
        }
        val uri = checkNotNull(resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values))
        media += uri
        val pixels = IntArray(side * side) { if (side < 100) (if (it % side < side / 2) TEAL else ORANGE) else Random.nextInt() or (0xFF shl 24) }
        resolver.openOutputStream(uri).use {
            Bitmap.createBitmap(pixels, side, side, Bitmap.Config.ARGB_8888).compress(Bitmap.CompressFormat.PNG, 100, checkNotNull(it))
        }
        return ClipData.newUri(resolver, "image", uri)
    }

    private fun fileClip(name: String, type: String, size: Int): ClipData {
        val resolver = ApplicationProvider.getApplicationContext<android.content.Context>().contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, name)
            put(MediaStore.Downloads.MIME_TYPE, type)
        }
        val uri = checkNotNull(resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values))
        media += uri
        resolver.openOutputStream(uri).use { checkNotNull(it).write(ByteArray(size) { 65 }) }
        return ClipData.newUri(resolver, "file", uri)
    }

    private val media = mutableListOf<Uri>()

    @After
    fun removeMedia() {
        val resolver = ApplicationProvider.getApplicationContext<android.content.Context>().contentResolver
        media.forEach { resolver.delete(it, null, null) }
    }

    private fun paste(clip: ClipData, part: String = "chat") {
        scenario?.onActivity { it.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip) }
        compose.onNodeWithTag("$part.field").performClick()
        compose.onNodeWithTag("$part.field").performKeyInput { withKeyDown(Key.CtrlLeft) { pressKey(Key.V) } }
    }

    /** Several things wait: each names its Task, and the picked one has its actions at the bottom. */
    @Test
    fun aThreadShowsEverythingThatWaits() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th2")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.waits") and hasText("2 things wait for you"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.option.Allow") and hasAnyAncestor(hasTestTag("thread.asks.t2")), TIMEOUT)
        compose.onNodeWithTag("thread.wait.d8.task", useUnmergedTree = true).assertTextEquals("docs-audit")
        compose.onNodeWithTag("thread.wait.d8").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.main") and hasText("Approve"), TIMEOUT)
        compose.onNodeWithTag("thread.to").assertTextEquals("To: docs-audit")
    }

    /** A Blocked item is answered in its Thread with the agent's own choices; what else waits stays. */
    @Test
    fun aQuestionIsAnsweredInItsThread() {
        launchAsking()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th2")
        val choice = hasText("Remove the links", substring = true) and hasAnyAncestor(hasTestTag("thread.asks.t2"))
        compose.waitUntilAtLeastOneExists(choice, TIMEOUT)
        compose.onNode(choice).performClick()
        compose.waitUntilDoesNotExist(hasTestTag("thread.wait.d0"), TIMEOUT)
        compose.onNodeWithTag("thread.wait.d8").assertExists()
    }

    /** A plan that waits for approval has its button at the bottom of its Thread. */
    @Test
    fun aPlanIsApprovedInItsThread() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        write("Plan the passkey login", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Sent to app"), TIMEOUT)
        openThread("th5")
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.main") and hasText("Approve Plan"), TIMEOUT)
        compose.onNodeWithTag("detail.main").assertIsDisplayed().performClick()
        compose.waitUntilDoesNotExist(hasTestTag("thread.waits"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasThreadTaskTag, TIMEOUT)
    }

    /** A long History shows how it began and its newest entries; the rest opens on the spot. */
    @Test
    fun aLongHistoryFolds() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th4")
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.log.showall"), TIMEOUT)
        compose.onNodeWithText("Show 4 more").assertExists()
        compose.onNodeWithText("Add the rate limit.").assertDoesNotExist()
        compose.onNodeWithText("Wait for the API review.").assertExists()
        compose.onNodeWithTag("thread.log.showall").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasText("Add the rate limit."), TIMEOUT)
        compose.onNodeWithTag("thread.log.showall").assertDoesNotExist()
        // One long entry.
        compose.onNodeWithTag("thread.log.more").performScrollTo().assert(hasText("Show More")).performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.log.more") and hasText("Show Less"), TIMEOUT)
    }

    /** What was said shows as Markdown, and a line break the user typed stays. */
    @Test
    fun aThreadsHistoryShowsMarkdown() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th1")
        val review = hasAnyAncestor(hasTestTag("thread.log.review"))
        compose.waitUntil(TIMEOUT) {
            compose.onAllNodes(review and hasText("The refresh runs 60 s early.", substring = true), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        for (raw in listOf("**", "## ", "|---", "](http")) {
            compose.onAllNodes(review and hasText(raw, substring = true), useUnmergedTree = true).assertCountEquals(0)
        }
        compose.onNode(review and hasText("12 passed", substring = true), useUnmergedTree = true).assertExists()
        compose.onNode(hasAnyAncestor(hasTestTag("thread.log.reply")) and hasText("network.\nUse a 60 s margin.\nKeep", substring = true), useUnmergedTree = true)
            .assertExists()
    }

    @Test
    fun aPlansGoalShowsMarkdown() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        write("Plan the passkey <form> tag", "work")
        compose.waitUntilAtLeastOneExists(hasTestTag("filing.state") and hasText("Sent to app"), TIMEOUT)
        openThread("th5")
        compose.waitUntilAtLeastOneExists(hasTestTag("plan.step.tests"), TIMEOUT)
        compose.onNodeWithTag("plan.step.tests").performScrollTo().performClick()
        val goal = hasAnyAncestor(hasTestTag("plan.goal.tests"))
        compose.waitUntil(TIMEOUT) {
            compose.onAllNodes(goal and hasText("the happy path", substring = true), useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onAllNodes(goal and hasText("**", substring = true), useUnmergedTree = true).assertCountEquals(0)
        // HTML stays as written; the renderer would drop it.
        compose.onNodeWithTag("plan.step.change").performScrollTo().performClick()
        val typed = hasAnyAncestor(hasTestTag("plan.goal.change")) and hasText("passkey <form> tag", substring = true)
        compose.waitUntil(TIMEOUT) { compose.onAllNodes(typed, useUnmergedTree = true).fetchSemanticsNodes().isNotEmpty() }
    }

    /** The page of a Project; that of the demo Workspace `app`, whose work has none, by default. */
    private fun openProject(tag: String = "none.app") {
        compose.waitUntilAtLeastOneExists(hasTestTag("work.project.$tag"), TIMEOUT)
        compose.onNodeWithTag("work.project.$tag").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.title"), TIMEOUT)
    }

    /** A phone shows a Project's page over the list; a tablet shows both. */
    private fun backFromProject() {
        if (compose.onAllNodesWithTag("work.back").fetchSemanticsNodes().isNotEmpty()) compose.onNodeWithTag("work.back").performClick()
    }

    /** Back from a Thread to its Project's page. */
    private fun backToProject() {
        compose.waitUntilAtLeastOneExists(hasTestTag("work.back"), TIMEOUT)
        compose.onNodeWithTag("work.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.title"), TIMEOUT)
    }

    /** A Thread of the Workspace `app`, from its Project's page. */
    private fun openThread(id: String) {
        if (compose.onAllNodesWithTag("project.title").fetchSemanticsNodes().isEmpty()) openProject()
        compose.waitUntilAtLeastOneExists(hasTestTag("project.thread.$id"), TIMEOUT)
        compose.onNodeWithTag("project.thread.$id").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.title"), TIMEOUT)
    }

    /** A button on a wide page, in the menu on a phone. */
    private fun markThreadDone() {
        if (compose.onAllNodesWithTag("thread.done").fetchSemanticsNodes().isEmpty()) compose.onNodeWithTag("thread.more").performClick()
        compose.onNodeWithTag("thread.done").performClick()
    }

    /** Projects, the Thread of the demo's Task [id], then the Task. */
    private fun openTask(id: String) {
        compose.onNodeWithTag("mode.work").performClick()
        openThread(mapOf("t1" to "th1", "t2" to "th2", "t9" to "th4").getValue(id))
        compose.onNodeWithTag("thread.task.$id").performScrollTo().performClick()
    }

    /** New Task is in the menu of Projects' message field. */
    private fun openNewTask() {
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.more"), TIMEOUT)
        compose.onNodeWithTag("work.more").performClick()
        compose.onNodeWithTag("home.newtask").performClick()
    }

    @Test
    fun aPausedTaskResumesFromFocus() {
        launch()
        openTask("t9")
        compose.waitUntilAtLeastOneExists(hasTestTag("paused.view"), TIMEOUT)
        compose.onNodeWithTag("paused.title").assertTextEquals("Wait for the API review")
        compose.onNodeWithTag("paused.resume").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Resuming the agent for Wait for the API review"), TIMEOUT)
    }

    @Test
    fun aPausedTaskClosesFromFocus() {
        launch()
        openTask("t9")
        compose.waitUntilAtLeastOneExists(hasTestTag("paused.close"), TIMEOUT)
        compose.onNodeWithTag("paused.close").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("paused.close.confirm"), TIMEOUT)
        compose.onNodeWithTag("paused.close.confirm").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("paused.view"), TIMEOUT)
        backToProject()
        compose.waitUntilDoesNotExist(hasTestTag("project.thread.th4"), TIMEOUT)
    }

    @Test
    fun aPausedTaskThatWouldLoseWorkAsksToRemoveAnyway() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        openThread("th2")
        compose.onNodeWithTag("thread.task.t2").performScrollTo().performTouchInput { longClick() }
        compose.waitUntilAtLeastOneExists(hasTestTag("task.menu.pause"), TIMEOUT)
        compose.onNodeWithTag("task.menu.pause").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.task.t2") and isPaused, TIMEOUT)
        compose.onNodeWithTag("thread.task.t2").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("paused.close"), TIMEOUT)
        compose.onNodeWithTag("paused.close").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("paused.close.confirm"), TIMEOUT)
        compose.onNodeWithTag("paused.close.confirm").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("paused.loss"), TIMEOUT)
        compose.onNodeWithTag("paused.loss").assert(hasText("uncommitted changes", substring = true))
        compose.onNodeWithTag("paused.force").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("paused.view"), TIMEOUT)
        backToProject()
        compose.waitUntilDoesNotExist(hasTestTag("project.thread.th2"), TIMEOUT)
    }

    @Test
    fun aRoutineRunsNow() {
        launch()
        compose.onNodeWithTag("home.part.Bots").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("bots.list"), TIMEOUT)
        compose.onNodeWithTag("bots.list").performScrollToNode(hasTestTag("routine.release-notes"))
        compose.onNodeWithTag("routine.release-notes").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("routine.run"), TIMEOUT)
        compose.onNodeWithTag("routine.run").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Running since"), TIMEOUT)
        compose.onNodeWithTag("routine.run").assertIsNotEnabled()
    }

    @Test
    fun needsYouOpensTheWaitingAgentInFocus() {
        launch()
        compose.onNodeWithTag("needsyou.t2").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Allow edits to README.md"), TIMEOUT)
    }

    @Test
    fun aTasksShellIsListedWithItAndPicked() {
        launch()
        openTask("t1")
        compose.waitUntilAtLeastOneExists(hasTestTag("task.terminal.t6"), TIMEOUT)
        compose.onNodeWithTag("task.terminal.t6").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("app-fix-login $"), TIMEOUT)
        compose.onNodeWithTag("task.terminal.t1").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("session now refreshes"), TIMEOUT)
    }

    @Test
    fun typingInFocusReachesTheTerminal() {
        launch()
        compose.onNodeWithTag("mode.work").performClick()
        // The shell has no muxa labels: it is under Other terminals, closed by default.
        compose.waitUntilAtLeastOneExists(hasTestTag("terminals.other"), TIMEOUT)
        compose.onNodeWithTag("terminals.other").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("terminal.t3"), TIMEOUT)
        compose.onNodeWithTag("terminal.t3").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(screenContains("$"), TIMEOUT)
        // The view takes keys as the input method sends them.
        scenario?.onActivity { activity ->
            val view = activity.window.decorView.findTerminal() ?: error("no terminal view")
            view.requestFocus()
            view.onCreateInputConnection(android.view.inputmethod.EditorInfo()).commitText("echo hi", 1)
        }
        compose.waitUntilAtLeastOneExists(screenContains("echo hi"), TIMEOUT)
        // The Inbox panel opens beside the terminal.
        compose.onNodeWithTag("focus.inbox").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
    }

    @Test
    fun theReaderShowsATasksPlanAndChanges() {
        launch()
        compose.onNodeWithTag("needsyou.t2").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.reader"), TIMEOUT)
        compose.onNodeWithTag("focus.reader").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.file.PLAN.md"), TIMEOUT)
        compose.onNodeWithTag("reader.file.PLAN.md").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader"), TIMEOUT)
        compose.onNodeWithTag("reader.back").performClick()
        // A file git ignores is listed, marked as not in git.
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.ignored.output/qa/report.md"), TIMEOUT)
        compose.onNodeWithTag("reader.file.output/qa/report.md").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader"), TIMEOUT)
        compose.onNodeWithTag("reader.back").performClick()
        compose.onNodeWithTag("reader.kind.changes").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.file.src/auth/session.ts"), TIMEOUT)
        compose.onNodeWithTag("reader.kind.images").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.file.screenshots/login.png"), TIMEOUT)
        compose.onNodeWithTag("reader.file.screenshots/login.png").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.image"), TIMEOUT)
    }

    @Test
    fun aLinkInADocumentOpensTheLinkedDocument() {
        launch()
        compose.onNodeWithTag("needsyou.t2").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.reader"), TIMEOUT)
        compose.onNodeWithTag("focus.reader").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.file.PLAN.md"), TIMEOUT)
        compose.onNodeWithTag("reader.file.PLAN.md").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader"), TIMEOUT)
        // Click the link in the page as a tap would, until the page has rendered it.
        compose.waitUntil(TIMEOUT) {
            scenario?.onActivity { activity ->
                activity.window.decorView.findWebView()?.evaluateJavascript(
                    "document.querySelector('a[href=\".muxa/TASK.md\"]')?.click()", null,
                )
            }
            compose.onAllNodes(hasTestTag("reader.path") and hasText("TASK.md")).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithTag("reader.back").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("reader.path") and hasText("PLAN.md"), TIMEOUT)
    }

    @Test
    fun aTasksLoopStartsAndStops() {
        launch()
        compose.onNodeWithTag("needsyou.t2").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("focus.loop"), TIMEOUT)
        compose.onNodeWithTag("focus.loop").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("loop.start"), TIMEOUT)
        compose.onNodeWithTag("loop.start").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("loop.start"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasText("Loop 0/3"), TIMEOUT)
        compose.onNodeWithTag("focus.loop").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("loop.now"), TIMEOUT)
        compose.onNodeWithTag("loop.stop").performClick()
        compose.waitUntilAtLeastOneExists(hasText("Stopped"), TIMEOUT)
    }

    /** Codex's own copy (Ctrl+O) arrives as OSC 52 and lands on this device's clipboard. */
    @Test
    fun codexsCopyReachesThisDevicesClipboard() {
        launch()
        openTask("t1")
        compose.waitUntilAtLeastOneExists(screenContains("session now refreshes"), TIMEOUT)
        val clipboard = { activity: MainActivity -> activity.getSystemService(ClipboardManager::class.java) }
        scenario?.onActivity { activity ->
            clipboard(activity)?.setPrimaryClip(android.content.ClipData.newPlainText("test", "before"))
            val pane = activity.window.decorView.findTerminal() ?: error("no terminal view")
            assertTrue(pane.requestFocus())
            val ctrlO = android.view.KeyEvent(0, 0, android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.KEYCODE_O, 0,
                android.view.KeyEvent.META_CTRL_ON or android.view.KeyEvent.META_CTRL_LEFT_ON)
            pane.dispatchKeyEvent(ctrlO)
        }
        val copied = "The session now refreshes before it expires.\nセッションは期限の前に更新されます。"
        compose.waitUntil(TIMEOUT) {
            var clip: String? = null
            scenario?.onActivity { clip = clipboard(it)?.primaryClip?.getItemAt(0)?.text?.toString() }
            clip == copied
        }
    }

    @Test
    fun chatHardwareEnterSendsAndTerminalTakesInputDirectly() {
        launch()
        openTask("t1")
        compose.waitUntilAtLeastOneExists(screenContains("session now refreshes"), TIMEOUT)
        compose.onNodeWithTag("focus.chat").performClick()
        val field = compose.onNodeWithTag("chat.field")
        field.performTextInput("First line")
        field.performKeyInput { withKeyDown(Key.ShiftLeft) { pressKey(Key.Enter) } }
        field.performTextInput("Second line")
        field.performTextInput("\nThird line\nFourth line")
        val draft = "First line\nSecond line\nThird line\nFourth line"
        field.assert(hasText(draft))

        compose.onNodeWithTag("focus.terminal").performClick()
        field.assertDoesNotExist()
        scenario?.onActivity { activity ->
            val pane = activity.window.decorView.findTerminal() ?: error("no terminal view")
            assertTrue(pane.requestFocus())
            val input = pane.onCreateInputConnection(android.view.inputmethod.EditorInfo())
            input.commitText("terminal line", 1)
            input.commitText("\n", 1)
            input.commitText("next line", 1)
        }
        compose.waitUntilAtLeastOneExists(screenContains("terminal line\nnext line"), TIMEOUT)

        compose.onNodeWithTag("focus.chat").performClick()
        field.assert(hasText(draft))
        field.performTextInputSelection(TextRange(draft.length))
        field.assertIsFocused()
        // The on-screen keyboard's Enter, sent as a key by some keyboards, adds a line.
        scenario?.onActivity { activity ->
            for (action in listOf(android.view.KeyEvent.ACTION_DOWN, android.view.KeyEvent.ACTION_UP)) {
                activity.window.decorView.dispatchKeyEvent(android.view.KeyEvent(0, 0, action, android.view.KeyEvent.KEYCODE_ENTER, 0, 0,
                    android.view.KeyCharacterMap.VIRTUAL_KEYBOARD, 0, android.view.KeyEvent.FLAG_SOFT_KEYBOARD))
            }
        }
        field.assert(hasText("$draft\n"))
        field.performKeyInput { pressKey(Key.Enter) }
        compose.onNodeWithTag("chat.send").assertIsNotEnabled()
        field.assert(hasText(draft, substring = true).not())
        // With nothing to send, Enter adds no line either.
        field.performKeyInput { pressKey(Key.Enter) }
        field.performTextInput("x")
        field.assertTextEquals("x")
        field.performTextReplacement("")
        compose.onNodeWithTag("focus.terminal").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Fourth line"), TIMEOUT)
        compose.waitUntil(TIMEOUT) {
            var submitted = false
            scenario?.onActivity { activity ->
                val pane = activity.window.decorView.findTerminal() ?: error("no terminal view")
                val screen = pane.screen.snapshot()
                submitted = screen.cursorColumn == 0 && pane.screen.rows().lastOrNull()?.endsWith("Fourth line") == true
            }
            submitted
        }
    }

    @Test
    fun chatShowsTheConversationAndAnswersThePrompt() {
        launch()
        compose.onNodeWithTag("needsyou.t2").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Allow edits to README.md"), TIMEOUT)
        compose.onNodeWithTag("focus.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.prompt"), TIMEOUT)
        compose.onNodeWithText("Fix the README links.").assertExists()
        compose.onNodeWithTag("chat.option.Allow").performClick()
        // The demo's program echoes what the option sends.
        compose.waitUntilAtLeastOneExists(screenContains("(y/n) y"), TIMEOUT)
    }

    /** The question is answered from the Inbox, without the Task's screen (ADR 0121). */
    @Test
    fun aBlockedItemIsAnsweredInTheInbox() {
        launchAsking()
        compose.onNodeWithTag("needsyou.t2").assertDoesNotExist()
        compose.onNodeWithTag("item.d0").performClick()
        val option = "chat.option.Remove the links and describe the pages in the README"
        compose.waitUntilAtLeastOneExists(hasTestTag(option), TIMEOUT)
        compose.onNodeWithTag(option).performScrollTo().performClick()
        compose.waitUntilDoesNotExist(hasTestTag("item.d0"), TIMEOUT)
        compose.onNodeWithTag("detail.error").assertDoesNotExist()
    }

    /** A Task's file opens over the Inbox, not in Focus (ADR 0122). */
    @Test
    fun aReviewsFileOpensOverTheInbox() {
        launch()
        compose.onNodeWithTag("item.d1").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.file.PLAN.md"), TIMEOUT)
        compose.onNodeWithTag("detail.file.PLAN.md").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("detail.reader.done"), TIMEOUT)
        compose.onNodeWithTag("detail.reader.done").performClick()
        compose.waitUntilDoesNotExist(hasTestTag("detail.reader.done"), TIMEOUT)
        compose.onNodeWithTag("detail.file.PLAN.md").assertExists()
    }

    @Test
    fun aLongQuestionsOptionsStackAndTheChosenOneReachesTheAgent() {
        launchAsking()
        openWaiting()
        compose.onNodeWithTag("focus.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.prompt.question"), TIMEOUT)
        val labels = listOf(
            "Point each link at the page's new address on the documentation site",
            "Remove the links and describe the pages in the README",
            "Keep the old links and add redirects on the old site",
        )
        val bounds = labels.map { compose.onNodeWithTag("chat.option.$it").assertIsDisplayed().getBoundsInRoot() }
        // One option per row, none over another.
        bounds.zipWithNext { a, b -> assertTrue(a.bottom <= b.top) }
        compose.onNodeWithTag("chat.option.${labels[1]}").performClick()
        compose.waitUntilAtLeastOneExists(screenContains("(y/n) 2"), TIMEOUT)
    }

    @Test
    fun chatOpensAtTheLatestReply() {
        launchAsking()
        openWaiting()
        compose.onNodeWithTag("focus.chat").performClick()
        compose.waitUntil(TIMEOUT) {
            compose.onAllNodes(hasText("old links now return 404", substring = true)).fetchSemanticsNodes().isNotEmpty()
        }
        compose.onNodeWithText("old links now return 404", substring = true).assertIsDisplayed()
        compose.onNodeWithText("Audit the docs and fix what is out of date.").assertIsNotDisplayed()
    }

    @Test
    fun aQuestionWithoutCheckedKeysSendsTheUserToTheTerminal() {
        launchAsking()
        openTask("t1")
        compose.onNodeWithTag("focus.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.prompt.terminal"), TIMEOUT)
        compose.onNodeWithText("Answer it in the Terminal.").assertExists()
        val option = SemanticsMatcher("an option") { it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("chat.option.") == true }
        compose.onAllNodes(option).assertCountEquals(0)
        compose.onNodeWithTag("chat.prompt.terminal").performClick()
        compose.onNodeWithTag("chat.list").assertDoesNotExist()
    }

    @Test
    fun disconnectReturnsToTheHostsAndAHostCanBeAdded() {
        launch()
        compose.onNodeWithTag("home.host").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("home.disconnect"), TIMEOUT)
        compose.onNodeWithTag("home.disconnect").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("next.addhost"), TIMEOUT)
        compose.onNodeWithTag("next.addhost").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("host-address"), TIMEOUT)
        compose.onNodeWithTag("host-name").performTextInput("Nowhere")
        compose.onNodeWithTag("host-address").performTextInput("127.0.0.1")
        compose.onNodeWithTag("host-user").performTextInput("me")
        // Nothing answers on the emulator's own port 22: the connection fails at once.
        compose.onNodeWithTag("host-connect").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("host.Nowhere"), TIMEOUT)
        compose.waitUntil(CONNECT_TIMEOUT) {
            compose.nodeText(compose.onNodeWithTag("next.link").fetchSemanticsNode().id) !in listOf("Connecting…", "Not connected")
        }
        compose.onNodeWithText("Try the Demo").assertExists()
    }

    /** Get started (ADR 0111) on the demo's empty host: the first Workspace from a suggested folder, then Start Task. */
    @Test
    fun getStartedAddsTheFirstWorkspaceThenStartsATask() {
        launchEmpty()
        compose.waitUntilAtLeastOneExists(hasText("The host is ready."), TIMEOUT)
        compose.onNodeWithTag("getstarted.start").assertIsNotEnabled()
        compose.onNodeWithTag("getstarted.root.~/Projects").performScrollTo().performClick()
        compose.onNodeWithTag("getstarted.name").assert(hasText("Projects", substring = true))
        compose.onNodeWithTag("getstarted.add").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("getstarted.workspace"), TIMEOUT)
        compose.onNodeWithTag("getstarted.workspace").assert(hasText("Projects · ~/Projects"))
        compose.onNodeWithTag("getstarted.agent.codex").assertIsNotEnabled()
        compose.onNodeWithTag("getstarted.start").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("task.title"), TIMEOUT)
    }

    @Test
    fun getStartedLogsTheAgentInInATerminal() {
        launchEmpty()
        compose.onNodeWithTag("getstarted.login.claude").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(screenContains("Select login method"), CONNECT_TIMEOUT)
    }

    /** The Workspace's agent is picked, not typed; Custom still takes any command. */
    @Test
    fun theWorkspacesAgentIsPickedFromTheList() {
        launch()
        compose.openWorkspaceSettings("app")
        compose.onNodeWithTag("settings.agent.codex").performScrollTo().performClick()
        compose.waitUntilAtLeastOneExists(hasText("Its Tasks run codex."), TIMEOUT)
        compose.onNodeWithTag("settings.agent.custom").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("settings.agent"), TIMEOUT)
    }

    private fun launchEmpty() {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DEMO_EMPTY, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("getstarted"), TIMEOUT)
    }

    private companion object {
        const val TIMEOUT = 10_000L
        const val TEAL = 0xFF33B2B2.toInt()
        const val ORANGE = 0xFFFF991A.toInt()
        const val CONNECT_TIMEOUT = 20_000L
    }
}

private val isItem = SemanticsMatcher("an Inbox item") { it.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("item.") == true }

/** The terminal's screen, which the pane reports as its state. */
/** A Task row the list marks Paused (ADR 0104). */
private val isPaused = SemanticsMatcher.expectValue(SemanticsProperties.StateDescription, "Paused")

private val hasThreadTaskTag = SemanticsMatcher("a Thread's Task") { node ->
    node.config.getOrNull(SemanticsProperties.TestTag)?.matches(Regex("thread\\.task\\.t\\d+")) == true
}

/** Open on the row of a Task the Workspace Bot started. */
private val opensStartedTask = SemanticsMatcher("opens the Bot's Task") { node ->
    node.config.getOrNull(SemanticsProperties.TestTag)?.startsWith("workspacebot.open.") == true
}

private fun screenContains(text: String) = SemanticsMatcher("screen contains \"$text\"") { node ->
    node.config.getOrNull(SemanticsProperties.TestTag) == "focus.pane" &&
        node.config.getOrNull(SemanticsProperties.StateDescription)?.contains(text) == true
}

private fun ComposeTestRule.nodeText(id: Int): String {
    val node = onAllNodes(SemanticsMatcher("id $id") { it.id == id }, useUnmergedTree = true).onFirst().fetchSemanticsNode()
    val texts = mutableListOf<String>()
    fun walk(n: SemanticsNode) {
        n.config.getOrNull(SemanticsProperties.Text)?.forEach { texts += it.text }
        n.children.forEach(::walk)
    }
    walk(node)
    return texts.joinToString(" ")
}

/** A phone has a Settings tab; a tablet opens Settings from the host in the sidebar. */
@OptIn(ExperimentalTestApi::class)
private fun ComposeTestRule.openSettings() {
    if (onAllNodesWithTag("home.settings").fetchSemanticsNodes().isNotEmpty()) {
        onNodeWithTag("home.settings").performClick()
    } else {
        onNodeWithTag("home.host").performClick()
        waitUntilAtLeastOneExists(hasTestTag("home.host.settings"), WAIT)
        onNodeWithTag("home.host.settings").performClick()
    }
    waitUntilAtLeastOneExists(hasTestTag("settings.workspaces"), WAIT)
    onNodeWithTag("settings.secrets").assert(hasText("Keychain", substring = true))
}

@OptIn(ExperimentalTestApi::class)
private fun ComposeTestRule.openWorkspaceSettings(name: String) {
    if (onAllNodesWithTag("settings.workspaces").fetchSemanticsNodes().isEmpty()) openSettings()
    onNodeWithTag("settings.workspace.$name").performScrollTo().performClick()
    waitUntilAtLeastOneExists(hasTestTag("settings.detail.$name"), WAIT)
}

private const val WAIT = 10_000L

@OptIn(ExperimentalTestApi::class)
private fun ComposeTestRule.openBot(name: String) {
    onNodeWithTag("home.part.Bots").performClick()
    waitUntilAtLeastOneExists(hasTestTag("bot.app.$name"), WAIT)
    onNodeWithTag("bot.app.$name").performClick()
    waitUntilAtLeastOneExists(hasTestTag("bot.home.needsyou"), WAIT)
}

/** A phone shows the detail over the list; go back to it. A tablet shows both. */
@OptIn(ExperimentalTestApi::class)
private fun ComposeTestRule.backToList() {
    if (onAllNodesWithTag("detail.back").fetchSemanticsNodes().isNotEmpty()) onNodeWithTag("detail.back").performClick()
}

private fun android.view.View.findWebView(): android.webkit.WebView? {
    if (this is android.webkit.WebView) return this
    if (this is android.view.ViewGroup) for (i in 0 until childCount) getChildAt(i).findWebView()?.let { return it }
    return null
}

private fun android.view.View.findTerminal(): tech.xdge.muxa.app.pane.TerminalPaneView? {
    if (this is tech.xdge.muxa.app.pane.TerminalPaneView) return this
    if (this is android.view.ViewGroup) for (i in 0 until childCount) getChildAt(i).findTerminal()?.let { return it }
    return null
}
