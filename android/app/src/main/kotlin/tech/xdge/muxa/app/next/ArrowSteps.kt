package tech.xdge.muxa.app.next

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.Menu
import android.view.View
import android.view.ViewGroup
import android.view.Window
import android.webkit.WebView
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.DialogWindowProvider
import androidx.core.view.children

/**
 * A keyboard's `←` runs [step] with -1 and `→` with 1, without a tap first. A text being
 * written keeps its arrows, and so does a page that uses them (`arrows.js`). [step] is false
 * when there is no such file; each file has its own web view. Buttons run what this returns.
 */
@Composable
internal fun arrowSteps(step: (Int) -> Boolean): (Int) -> Unit {
    val view = LocalView.current
    val context = LocalContext.current
    val current by rememberUpdatedState(step)
    val window = remember(view) { windowOf(view, context) }
    // In touch mode Android uses the first arrow press to give something the focus,
    // unless a plain view has it.
    val catcher = remember(context) { View(context).apply { isFocusableInTouchMode = true } }
    AndroidView({ catcher }, Modifier.size(1.dp))
    val move = remember(window) { { by: Int -> if (current(by)) window?.takeFocusFromPages(catcher) } }
    LaunchedEffect(window) { if (window?.currentFocus?.onCheckIsTextEditor() != true) catcher.requestFocus() }
    DisposableEffect(window) {
        val before = window?.callback ?: return@DisposableEffect onDispose {}
        val keys = ArrowKeys(before, window, move)
        window.callback = keys
        onDispose {
            keys.on = false
            // Another callback may wrap this one by now.
            if (window.callback === keys) window.callback = before
        }
    }
    return move
}

/** Android passes the focus of a view that leaves on to the message field. A page can take it as late as it loads. */
private fun Window.takeFocusFromPages(catcher: View) {
    if (currentFocus is WebView) catcher.requestFocus()
    decorView.pages().forEach { it.isFocusable = false }
}

private fun View.pages(): Sequence<WebView> = when (this) {
    is WebView -> sequenceOf(this)
    is ViewGroup -> children.flatMap { it.pages() }
    else -> emptySequence()
}

/** Sees the keys of the window before its views: a web view with the focus gives none back. */
private class ArrowKeys(private val next: Window.Callback, private val window: Window, private val step: (Int) -> Unit) : Window.Callback by next {
    var on = true

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val by = if (on) direction(event) else null
        if (by == null) return next.dispatchKeyEvent(event)
        val focused = window.currentFocus
        if (focused?.onCheckIsTextEditor() == true) return next.dispatchKeyEvent(event)
        val pressed = event.action == KeyEvent.ACTION_DOWN
        if (focused is WebView) {
            // The page gets the key too: only it knows what it does with it. Not through the
            // window, which would move the focus out of a page that does nothing.
            if (pressed) focused.stepUnlessOwned { if (on) step(by) }
            focused.dispatchKeyEvent(event)
        } else if (pressed) {
            step(by)
        }
        return true
    }

    // Delegation leaves out Java's default methods.
    override fun onProvideKeyboardShortcuts(data: MutableList<KeyboardShortcutGroup>?, menu: Menu?, deviceId: Int) =
        next.onProvideKeyboardShortcuts(data, menu, deviceId)

    override fun onPointerCaptureChanged(hasCapture: Boolean) = next.onPointerCaptureChanged(hasCapture)
}

private fun direction(event: KeyEvent): Int? = when {
    !event.hasNoModifiers() -> null
    event.keyCode == KeyEvent.KEYCODE_DPAD_LEFT -> -1
    event.keyCode == KeyEvent.KEYCODE_DPAD_RIGHT -> 1
    else -> null
}

/** Runs [step] unless the page uses the arrows itself. A page that has not loaded does not. */
private fun WebView.stepUnlessOwned(step: () -> Unit) {
    evaluateJavascript("ownsArrows()") { owns ->
        // The answer may come after the page left the screen.
        if (isAttachedToWindow && owns != "true") step()
    }
}

/** The dialog's window, or the activity's. */
private fun windowOf(view: View, context: Context): Window? =
    generateSequence<Any>(view) { (it as? View)?.parent }.filterIsInstance<DialogWindowProvider>().firstOrNull()?.window
        ?: generateSequence(context) { (it as? ContextWrapper)?.baseContext }.filterIsInstance<Activity>().firstOrNull()?.window
