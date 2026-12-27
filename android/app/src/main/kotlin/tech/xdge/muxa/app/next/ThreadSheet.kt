package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.LocalPhoneLayout
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.Terminal

/** A Thread over another place, such as the Inbox or Focus. */
@Composable
fun ThreadSheet(model: NextModel, id: String, close: () -> Unit, newTask: (TaskSeed) -> Unit, open: (Terminal) -> Unit) {
    val phone = LocalPhoneLayout.current
    Dialog(close, DialogProperties(usePlatformDefaultWidth = false)) {
        Surface(
            (if (phone) Modifier.fillMaxSize() else Modifier.widthIn(max = 600.dp).heightIn(max = 720.dp)).testTag("thread.sheet"),
            shape = MaterialTheme.shapes.large,
            color = if (phone) Palette.ground else Palette.surface,
        ) {
            Column(Modifier.safeDrawingPadding().imePadding()) {
                Row(Modifier.padding(start = 16.dp, end = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Thread", Modifier.weight(1f), style = MaterialTheme.typography.titleLarge)
                    LinkButton("Close", close, Modifier.testTag("thread.close"))
                }
                ThreadPage(
                    model, id, Modifier.weight(1f),
                    newTask = {
                        close()
                        newTask(it)
                    },
                    open = {
                        close()
                        open(it)
                    },
                )
            }
        }
    }
}
