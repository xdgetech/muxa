package tech.xdge.muxa.app.next

import android.content.ClipData
import android.content.ClipboardManager
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.PrimaryButton
import tech.xdge.muxa.app.ui.Theme
import tech.xdge.muxa.transport.FirstLogin

/** "Install muxa on <host>": the install line, Install for Me, Copy and Check Again (ADR 0111). */
@Composable
fun InstallDialog(model: NextModel, sheet: InstallNeeded) {
    val context = LocalContext.current
    val busy = sheet.running || model.addingKey
    AlertDialog(
        // Only Cancel or a finished setup closes it, so the held password is always cleared.
        onDismissRequest = {},
        title = { Text("Install muxa on ${sheet.host}") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text("Run in a terminal on ${sheet.host}:", style = MaterialTheme.typography.bodyMedium)
                SelectionContainer {
                    Text(FirstLogin.INSTALL_LINE, fontFamily = FontFamily.Monospace, modifier = Modifier.testTag("install.line"))
                }
                Text(
                    "It installs muxa and its terminal engine, starts muxa at every login and checks the host.",
                    style = MaterialTheme.typography.bodySmall,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    LinkButton("Copy", {
                        context.getSystemService(ClipboardManager::class.java)
                            ?.setPrimaryClip(ClipData.newPlainText("muxa install", FirstLogin.INSTALL_LINE))
                    }, Modifier.testTag("install.copy"))
                    LinkButton("Check Again", { model.checkInstallAgain() }, Modifier.testTag("install.check"), enabled = !busy)
                }
                when {
                    sheet.running -> Text("Installing… This can take a minute.", style = MaterialTheme.typography.bodySmall)
                    sheet.stopped != null -> Text(
                        sheet.stopped,
                        color = Theme.failure,
                        style = MaterialTheme.typography.bodySmall,
                        modifier = Modifier.testTag("install.stopped"),
                    )
                    else -> Text(
                        "Install for Me logs in with the password you entered and runs the line above.",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            }
        },
        confirmButton = {
            PrimaryButton("Install for Me", { model.installForMe() }, Modifier.testTag("install.run"), enabled = !busy)
        },
        dismissButton = { LinkButton("Cancel", { model.closeInstall() }) },
    )
}
