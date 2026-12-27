package tech.xdge.muxa.app.next

import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import kotlinx.coroutines.launch
import tech.xdge.muxa.app.ui.DestructiveButton
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.v2.WorkThread

/**
 * Mark Done, or Open Again. The host closes the Thread's Tasks (ADR 0131);
 * when that would stop an agent or lose work, it says what and the user picks.
 */
@Composable
fun ThreadDoneButton(model: NextModel, thread: WorkThread) {
    var closing by remember(thread.id) { mutableStateOf(false) }
    var loss by remember(thread.id) { mutableStateOf<String?>(null) }
    fun set(done: Boolean, force: Boolean = false) {
        loss = null
        closing = done
        // The model's scope: leaving the page does not drop the answer.
        model.scope.launch {
            try {
                loss = model.setThread(thread.id, done, force)
            } finally {
                closing = false
            }
        }
    }
    SecondaryButton(
        if (closing) "Closing…" else if (thread.done) "Open Again" else "Mark Done",
        { set(!thread.done) }, Modifier.testTag("thread.done"), enabled = !closing,
    )
    loss?.let { message ->
        AlertDialog(
            onDismissRequest = { loss = null },
            title = { Text("Close its Tasks anyway?") },
            text = {
                Text(
                    "$message\n\nThe agents stop. Uncommitted changes and commits that are not merged are deleted.",
                    Modifier.testTag("thread.done.loss").verticalScroll(rememberScrollState()),
                )
            },
            confirmButton = { DestructiveButton("Close and Remove", { set(done = true, force = true) }, Modifier.testTag("thread.done.force")) },
            dismissButton = { LinkButton("Cancel", { loss = null }, Modifier.testTag("thread.done.cancel")) },
        )
    }
}
