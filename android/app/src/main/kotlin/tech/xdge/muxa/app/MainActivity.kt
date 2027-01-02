package tech.xdge.muxa.app

import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.os.Bundle
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.KeyboardShortcutInfo
import android.view.Menu
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.graphics.toArgb

import tech.xdge.muxa.app.next.NextModel
import tech.xdge.muxa.app.next.NextRoot
import tech.xdge.muxa.app.ui.AppTheme
import tech.xdge.muxa.app.ui.MuxaTheme
import tech.xdge.muxa.app.ui.ThemeStore
import tech.xdge.muxa.session.ThemeToken

/**
 * One app window on protocol v2: Home and Focus (ADR 0066, 0067). Each window has its own
 * [NextModel] over the app's connections, one per host (ADR 0029, 0109).
 */
class MainActivity : ComponentActivity() {
    private val app: MuxaApplication get() = application as MuxaApplication
    private lateinit var windowId: String
    private lateinit var model: NextModel

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        follow(ThemeStore.current)
        windowId = app.windows.claim(savedInstanceState?.getString(KEY_WINDOW) ?: intent.getStringExtra(EXTRA_WINDOW))
        model = app.windows.model(windowId)
        // Debug builds only, for the UI tests: `adb shell am start ... --ez demo true`, `demo2` for two
        // hosts, `demo_twice` for one host reached two ways, `demo-empty` for a host just set up,
        // `demo-asking` for agents waiting on questions, `demo-old` for a host before images for the Bot,
        // `demo-slow-bot` for a Bot that takes 4 s to answer, `demo-text` for a Chat with every kind of text,
        // or `demo-images` for a long one with images.
        val demo2 = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO2, false)
        val twice = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_TWICE, false)
        val empty = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_EMPTY, false)
        val asking = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_ASKING, false)
        val old = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_OLD, false)
        val slowBot = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_SLOW_BOT, false)
        val text = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_TEXT, false)
        val images = BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO_IMAGES, false)
        if (demo2 || slowBot || twice || empty || asking || old || text || images || (BuildConfig.DEBUG && intent.getBooleanExtra(EXTRA_DEMO, false))) {
            app.connections.startDemo(second = demo2, twice = twice, empty = empty, asking = asking, old = old, slowBot = slowBot, text = text, images = images)
        } else {
            // The app's start or a new window: every host with its flag (ADR 0109).
            app.connections.connectAll()
        }
        setContent {
            // Automatic follows the system's mode while the app runs (ADR 0091 Amendment 1).
            val dark = isSystemInDarkTheme()
            LaunchedEffect(dark) { ThemeStore.follow(dark) }
            val theme = ThemeStore.current
            LaunchedEffect(theme) { follow(theme) }
            MuxaTheme { NextRoot(model) }
        }
    }

    /**
     * What Compose does not draw: the window behind it, seen during a resize, and the
     * system bars' icons, which follow the theme's appearance, not the system's.
     */
    private fun follow(theme: AppTheme) {
        window.setBackgroundDrawable(ColorDrawable(theme[ThemeToken.ground].toArgb()))
        val bars = if (theme.isDark) {
            SystemBarStyle.dark(Color.TRANSPARENT)
        } else {
            SystemBarStyle.light(Color.TRANSPARENT, Color.TRANSPARENT)
        }
        enableEdgeToEdge(bars, bars)
    }

    override fun onSaveInstanceState(outState: Bundle) {
        super.onSaveInstanceState(outState)
        outState.putString(KEY_WINDOW, windowId)
    }

    override fun onDestroy() {
        app.windowClosed(windowId, finished = isFinishing && !isChangingConfigurations)
        super.onDestroy()
    }

    /** Listed in the system's shortcut helper (Meta+/). */
    override fun onProvideKeyboardShortcuts(data: MutableList<KeyboardShortcutGroup>, menu: Menu?, deviceId: Int) {
        val ctrl = KeyEvent.META_CTRL_ON
        val chord = ctrl or KeyEvent.META_SHIFT_ON
        data += KeyboardShortcutGroup(
            "muxa",
            listOf(
                KeyboardShortcutInfo("Home", KeyEvent.KEYCODE_H, chord),
                KeyboardShortcutInfo("Focus", KeyEvent.KEYCODE_F, chord),
                KeyboardShortcutInfo("Capture", KeyEvent.KEYCODE_N, ctrl),
                KeyboardShortcutInfo("Done or Approve", KeyEvent.KEYCODE_ENTER, ctrl),
                KeyboardShortcutInfo("Later, tomorrow 9:00", KeyEvent.KEYCODE_L, ctrl),
                KeyboardShortcutInfo("Move up", KeyEvent.KEYCODE_DPAD_UP, KeyEvent.META_ALT_ON),
                KeyboardShortcutInfo("Move down", KeyEvent.KEYCODE_DPAD_DOWN, KeyEvent.META_ALT_ON),
            ),
        )
    }

    companion object {
        /** The window an Activity shows. */
        const val EXTRA_WINDOW = "window"
        private const val KEY_WINDOW = "window"
        const val EXTRA_DEMO = "demo"
        const val EXTRA_DEMO2 = "demo2"
        const val EXTRA_DEMO_TWICE = "demo_twice"

        /** The demo as a host just set up, for Get started's UI tests. */
        const val EXTRA_DEMO_EMPTY = "demo-empty"

        /** The demo with agents waiting on questions. */
        const val EXTRA_DEMO_ASKING = "demo-asking"

        /** The demo as a host before images for the Bot (ADR 0134). */
        const val EXTRA_DEMO_OLD = "demo-old"
        const val EXTRA_DEMO_SLOW_BOT = "demo-slow-bot"
        const val EXTRA_DEMO_TEXT = "demo-text"
        const val EXTRA_DEMO_IMAGES = "demo-images"
    }
}
