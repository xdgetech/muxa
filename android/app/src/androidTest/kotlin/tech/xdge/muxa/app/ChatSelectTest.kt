package tech.xdge.muxa.app

import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.view.KeyCharacterMap
import android.view.KeyEvent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.SemanticsNodeInteraction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.test.swipeDown
import androidx.compose.ui.test.waitUntilAtLeastOneExists
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/** The text of a Chat selects with touch and hold, and its buttons copy (ADR 0150). */
@OptIn(ExperimentalTestApi::class)
class ChatSelectTest {
    @get:Rule
    val compose = createEmptyComposeRule()
    private var scenario: ActivityScenario<MainActivity>? = null

    @Before
    fun openChat() {
        val context = ApplicationProvider.getApplicationContext<MuxaApplication>()
        scenario = ActivityScenario.launch(Intent(context, MainActivity::class.java).putExtra(MainActivity.EXTRA_DEMO_TEXT, true))
        compose.waitUntilAtLeastOneExists(hasTestTag("item.d1"), TIMEOUT)
        compose.onNodeWithTag("mode.work").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("work.thread.th1"), TIMEOUT)
        compose.onNodeWithTag("work.thread.th1").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("thread.chat"), TIMEOUT)
        compose.onNodeWithTag("thread.chat").performClick()
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.list"), TIMEOUT)
        compose.waitUntilAtLeastOneExists(hasTestTag("chat.assistant"), TIMEOUT)
        toStart()
    }

    /** A finger scrolls: Chat follows its end until the user leaves it. */
    private fun toStart() {
        compose.onNodeWithTag("chat.list").performTouchInput { swipeDown() }
        compose.waitForIdle()
    }

    @After
    fun close() {
        scenario?.close()
    }

    @Test
    fun aPartOfTheUsersMessageAndOfAToolsResultCopies() {
        assertEquals("Refresh", selected(compose.onNodeWithTag("chat.user"), from = Offset(40f, 40f)))
        assertEquals("test", selected(compose.onNodeWithTag("chat.tool.result", useUnmergedTree = true), from = Offset(12f, 12f)))
    }

    @Test
    fun aSelectionRunsThroughTheParagraphsAndTheListOfAReply() {
        compose.onNodeWithTag("chat.list").performScrollToIndex(2)
        val list = compose.onNode(hasText("Keeps the old token", substring = true), useUnmergedTree = true).fetchSemanticsNode().boundsInRoot
        val reply = compose.onNodeWithTag("chat.assistant")
        val top = reply.fetchSemanticsNode().boundsInRoot
        val copied = selected(reply, from = Offset(12f, 24f), to = Offset(list.right - top.left - 4f, list.center.y - top.top))
        assertEquals(
            "The session now refreshes 60 s early in session.ts.\n更新に失敗したときは、一度だけやり直します。\n- Keeps the old token until the new one works",
            copied,
        )
    }

    @Test
    fun theButtonsCopyTheWholeResultAndOnlyTheCode() {
        compose.onAllNodesWithTag("chat.copy").onFirst().performClick()
        assertEquals("Refresh the session before it expires.\n期限の 60 秒前に更新してください。", clipboard())
        compose.onNodeWithTag("chat.list").performScrollToIndex(1)
        compose.onAllNodesWithTag("chat.copy", useUnmergedTree = true)[1].performClick()
        assertEquals("Bash cargo test session\n" + (1..12).joinToString("\n") { "test session::case_$it ... ok" }, clipboard())
        compose.onNodeWithTag("chat.list").performScrollToIndex(2)
        compose.onAllNodesWithTag("chat.copy.code").onLast().performScrollTo().performClick()
        assertEquals("function refresh(token: Token) {\n    // 期限の前に更新する\n    return renew(token);\n}", clipboard())
    }

    /** Touch and hold at [from], then a drag to [to], then a keyboard's Ctrl+C. */
    private fun selected(node: SemanticsNodeInteraction, from: Offset, to: Offset = from): String {
        node.performTouchInput {
            down(from)
            advanceEventTime(viewConfiguration.longPressTimeoutMillis + 100)
            if (to != from) {
                for (n in 1..10) moveTo(from + (to - from) * (n / 10f), delayMillis = 30)
            }
            up()
        }
        compose.waitForIdle()
        val keys = InstrumentationRegistry.getInstrumentation()
        val now = SystemClock.uptimeMillis()
        for (action in listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP)) {
            keys.sendKeySync(KeyEvent(now, now, action, KeyEvent.KEYCODE_C, 0, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON, KeyCharacterMap.VIRTUAL_KEYBOARD, 0))
        }
        return clipboard()
    }

    private fun clipboard(): String {
        compose.waitForIdle()
        SystemClock.sleep(300)
        var text = ""
        scenario?.onActivity {
            text = (it.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).primaryClip?.getItemAt(0)?.text?.toString().orEmpty()
        }
        return text
    }

    private companion object {
        const val TIMEOUT = 10_000L
    }
}
