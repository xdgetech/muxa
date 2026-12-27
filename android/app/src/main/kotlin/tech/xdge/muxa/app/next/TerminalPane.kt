package tech.xdge.muxa.app.next

import android.content.res.Configuration
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.sp
import tech.xdge.muxa.app.ui.Palette
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.ui.Alignment
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.app.ui.ThemeStore
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.pane.TerminalColors
import tech.xdge.muxa.app.pane.TerminalPaneView
import tech.xdge.muxa.session.KeyBar
import tech.xdge.muxa.session.KeyOutput
import tech.xdge.muxa.session.PaneViewport
import tech.xdge.muxa.v2.KeyBytes
import tech.xdge.muxa.v2.V2Event

/**
 * One terminal on protocol v2: the screen at the grid this view fits, and keys
 * sent as bytes. This device is the terminal's last active viewer, so the grid
 * is the terminal's size (ADR 0067 decision 7).
 */
@Composable
fun TerminalPane(model: NextModel, terminal: String, modifier: Modifier = Modifier, active: Boolean = true) {
    var bar by remember { mutableStateOf(KeyBar()) }
    var view by remember { mutableStateOf<TerminalPaneView?>(null) }
    // Bumped on every screen change, so the semantics below carry the current text.
    var content by remember { mutableIntStateOf(0) }
    val link = remember(terminal) { TerminalLink(model, terminal) }
    val acceptsInput = active && link.ready
    val hardware = LocalConfiguration.current.hardKeyboardHidden == Configuration.HARDKEYBOARDHIDDEN_NO
    val theme = ThemeStore.current
    val colors = remember(theme) { TerminalColors(theme.resolved.terminal) }
    Column(modifier.fillMaxSize().imePadding()) {
        AndroidView(
            factory = { context ->
                TerminalPaneView(context).apply {
                    onOutput = link::send
                    onPaste = { link.send(KeyBytes.paste(it, screen.bracketsPaste)) }
                    onWheel = link::send
                    onKeyBar = { bar = it }
                    onViewport = link::gridChanged
                    onContent = { content++ }
                    link.view = this
                    view = this
                }
            },
            update = {
                it.colors = colors
                it.isEnabled = acceptsInput
                it.isFocusableInTouchMode = acceptsInput
                it.isFocusable = acceptsInput
            },
            // The view scrolls to follow the cursor, and Compose does not clip an AndroidView.
            modifier = Modifier.weight(1f).fillMaxWidth().clipToBounds().testTag("focus.pane").semantics {
                contentDescription = "Terminal"
                stateDescription = if (content >= 0) view?.screenText.orEmpty() else ""
            },
        )
        // A hardware keyboard has these keys. The bar stays while typing and while not, so the
        // keyboard's show and hide resize the terminal by its own height only.
        if (!hardware && active) KeyBarRow(bar, enabled = link.ready) { view?.tap(it) }
    }
    LaunchedEffect(view, acceptsInput, hardware) {
        if (acceptsInput && hardware) view?.focusIfKeyboard()
    }
    LaunchedEffect(active) { if (active) link.claimGrid() }
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { if (active) link.claimGrid() }
    DisposableEffect(link) {
        onDispose {
            link.unbind()
            view?.screen?.close()
        }
    }
}

/** A terminal's channel for one view: attached at the view's grid, again after a lost resume. */
private class TerminalLink(private val model: NextModel, private val terminal: String) {
    var view: TerminalPaneView? = null
    private var channel by mutableStateOf<Int?>(null)
    val ready: Boolean get() = channel != null
    private var grid: PaneViewport? = null
    private var attaching = false
    private var ended = false

    fun gridChanged(fit: PaneViewport) {
        if (fit == grid) return
        grid = fit
        val ch = channel
        if (ch == null) attach() else resize(ch, fit)
    }

    /**
     * Sends this view's grid again, unchanged. Another device may have resized the
     * terminal since; the last viewer to resize sets its size, and output laid out
     * for another width overprints this screen.
     */
    fun claimGrid() {
        val ch = channel ?: return
        val fit = grid ?: return
        model.resize(ch, fit.cols, fit.rows)
    }

    fun unbind() {
        view = null
        channel?.let(model::detach)
        channel = null
    }

    private fun resize(ch: Int, fit: PaneViewport) {
        view?.screen?.resize(fit.cols, fit.rows)
        model.resize(ch, fit.cols, fit.rows)
    }

    private fun attach() {
        val initial = grid ?: return
        if (attaching || ended || view == null) return
        attaching = true
        model.scope.launch {
            try {
                val ch = model.attach(terminal, initial.cols, initial.rows, ::handle) ?: return@launch
                if (view == null) {
                    model.detach(ch)
                    return@launch
                }
                channel = ch
                grid?.takeIf { it != initial }?.let { resize(ch, it) }
            } finally {
                attaching = false
            }
        }
    }

    private fun handle(event: V2Event) {
        val view = view ?: return
        val fit = grid ?: return
        when (event) {
            is V2Event.Paint -> view.screen.reset(fit.cols, fit.rows, ByteArray(0))
            is V2Event.Output -> view.screen.feed(event.bytes)
            is V2Event.Closed -> {
                if (event.channel != channel) return
                channel = null
                val exit = event.exit
                if (exit != null) {
                    // The program ended; show why and stay on the last screen.
                    ended = true
                    view.screen.feed("\r\n[${exit.reason}]\r\n".toByteArray())
                } else {
                    // Not resumed after a reconnect: attach again, with a fresh screen.
                    attach()
                }
            }
            else -> {}
        }
    }

    fun send(output: KeyOutput) = when (output) {
        is KeyOutput.Text -> send(output.text.toByteArray())
        is KeyOutput.Keys -> send(output.keys.mapNotNull(KeyBytes::bytes).fold(ByteArray(0)) { a, b -> a + b })
        KeyOutput.None -> {}
    }

    fun send(bytes: ByteArray) {
        val ch = channel ?: return
        if (bytes.isNotEmpty()) model.input(ch, bytes)
    }
}

/** The keys above the on-screen keyboard, which cannot type them itself. */
@Composable
private fun KeyBarRow(bar: KeyBar, enabled: Boolean, tap: (KeyBar.Key) -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(start = 2.dp, end = 2.dp, top = 8.dp, bottom = 2.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        for (key in KeyBar.Key.entries) {
            val (face, label) = face(key)
            val selected = key == KeyBar.Key.CONTROL && bar.control
            Box(
                Modifier
                    .weight(1f)
                    .height(KEY_HEIGHT.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .background(if (selected) Theme.accent else Palette.cardRaised)
                    .border(1.dp, Palette.borderStrong, RoundedCornerShape(8.dp))
                    .clickable(enabled = enabled, role = Role.Button) { tap(key) }
                    .testTag("keybar-$key")
                    .semantics { contentDescription = label },
                contentAlignment = Alignment.Center,
            ) {
                Text(face, fontFamily = FontFamily.Monospace, fontSize = 13.sp, color = if (selected) Palette.ground else Palette.text, maxLines = 1)
            }
        }
    }
}

private fun face(key: KeyBar.Key): Pair<String, String> = when (key) {
    KeyBar.Key.ESCAPE -> "esc" to "Escape"
    KeyBar.Key.TAB -> "⇥" to "Tab"
    KeyBar.Key.BACK_TAB -> "⇤" to "Shift Tab"
    KeyBar.Key.CONTROL -> "ctrl" to "Control"
    KeyBar.Key.LEFT -> "←" to "Left"
    KeyBar.Key.DOWN -> "↓" to "Down"
    KeyBar.Key.UP -> "↑" to "Up"
    KeyBar.Key.RIGHT -> "→" to "Right"
    KeyBar.Key.INTERRUPT -> "^C" to "Control C"
}

private const val KEY_HEIGHT = 48
