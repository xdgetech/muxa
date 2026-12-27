package tech.xdge.muxa.app.next

import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.DestructiveButton
import tech.xdge.muxa.app.ui.LinkButton

/**
 * Mark Done from a Thread's page. The host closes the Thread's Tasks (ADR 0131);
 * when that would stop an agent or lose work, it says what and the user picks.
 */
class ThreadClosing(private val model: NextModel, private val thread: String) {
    var closing by mutableStateOf(false)
        private set
    var loss by mutableStateOf<String?>(null)
        private set

    fun markDone(force: Boolean = false) {
        loss = null
        closing = true
        // The model's scope: leaving the page does not drop the answer.
        model.scope.launch {
            try {
                loss = model.setThread(thread, true, force)
            } finally {
                closing = false
            }
        }
    }

    fun cancel() {
        loss = null
    }
}

/** Not on the button: a phone has it in a menu, which closes. */
@Composable
fun LoseThreadWorkDialog(closing: ThreadClosing) {
    val message = closing.loss ?: return
    AlertDialog(
        onDismissRequest = closing::cancel,
        title = { Text("Close its Tasks anyway?") },
        text = {
            Text(
                "$message\n\nThe agents stop. Uncommitted changes and commits that are not merged are deleted.",
                Modifier.testTag("thread.done.loss").verticalScroll(rememberScrollState()),
            )
        },
        confirmButton = { DestructiveButton("Close and Remove", { closing.markDone(force = true) }, Modifier.testTag("thread.done.force")) },
        dismissButton = { LinkButton("Cancel", closing::cancel, Modifier.testTag("thread.done.cancel")) },
    )
}
