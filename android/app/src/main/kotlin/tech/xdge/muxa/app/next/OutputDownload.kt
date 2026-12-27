package tech.xdge.muxa.app.next

import android.content.ActivityNotFoundException
import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.withResumed
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.coroutines.cancellation.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.app.ui.Palette
import tech.xdge.muxa.v2.OutputZip

/** What Download All shows (ADR 0139). [progress] is the files done of all; null when none runs. */
class OutputDownload {
    var progress by mutableStateOf<Pair<Int, Int>?>(null)
    var missing by mutableStateOf(emptyList<OutputZip.Missing>())
    var error by mutableStateOf<String?>(null)
    internal var work: Job? = null

    fun stop() {
        work?.cancel()
        progress = null
    }

    fun clearResult() {
        missing = emptyList()
        error = null
    }
}

/**
 * Download All, or how far it is with Cancel. The zip is made in the cache folder; then the
 * system's save screen picks its place, and the cache file is removed.
 */
@Composable
fun OutputDownloadButton(model: NextModel, thread: String, download: OutputDownload, zip: () -> OutputZip) {
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    // The system may recreate the activity while its save screen is open.
    var made by rememberSaveable { mutableStateOf<String?>(null) }
    val save = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/zip")) { place ->
        val file = made?.let(::File)
        made = null
        // The model's scope: a page the user leaves must not cut the copy.
        if (file != null) model.scope.launch { download.error = copy(context, file, place) }
    }

    fun start() {
        download.clearResult()
        val all = zip()
        download.progress = 0 to all.entries.size
        download.work = scope.launch {
            val file = File(folder(context), "${UUID.randomUUID()}.zip")
            try {
                val written = all.write(file, { model.threadOutput(thread, it.terminal, it.path).getOrThrow() }) {
                    download.progress = it to all.entries.size
                }
                download.missing = written.missing
                if (written.saved == 0) {
                    download.error = "No file could be read, so nothing was saved."
                } else {
                    // Android blocks a screen that opens while the app is in the background.
                    lifecycle.withResumed {
                        made = file.path
                        save.launch(all.name)
                    }
                }
                download.progress = null
            } catch (e: CancellationException) {
                file.delete()
                throw e
            } catch (e: ActivityNotFoundException) {
                file.delete()
                made = null
                download.progress = null
                download.error = "This device has no app that saves files."
            } catch (e: IOException) {
                file.delete()
                download.progress = null
                download.error = "Could not make the ZIP: ${e.message}. Free some space and try again."
            }
        }
    }

    val progress = download.progress
    if (progress == null) {
        LinkButton("Download All", ::start, Modifier.testTag("thread.download"))
    } else {
        val (done, total) = progress
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text("$done of $total", Modifier.testTag("thread.download.progress"), fontSize = 13.sp, color = Palette.textSecondary)
            LinkButton("Cancel", download::stop, Modifier.testTag("thread.download.cancel"))
        }
    }
}

/** What the last download could not save, until the user closes it. */
@Composable
fun OutputDownloadResult(download: OutputDownload) {
    val (missing, error) = download.missing to download.error
    if (missing.isEmpty() && error == null) return
    Row(Modifier.fillMaxWidth().padding(bottom = 6.dp).border(1.dp, Palette.border, RoundedCornerShape(10.dp)).padding(start = 12.dp)) {
        Column(Modifier.weight(1f).padding(vertical = 12.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
            if (error != null) Text(error, Modifier.testTag("thread.download.error"), fontSize = 13.sp)
            if (missing.isNotEmpty()) {
                Text(
                    if (missing.size == 1) "1 file is not in the ZIP:" else "${missing.size} files are not in the ZIP:",
                    Modifier.testTag("thread.download.missing"), fontSize = 13.sp,
                )
                // The host's own words often name the file.
                for (m in missing) Text(if (m.path in m.reason) m.reason else "${m.path}: ${m.reason}", fontSize = 13.sp, color = Palette.textSecondary)
            }
        }
        IconButton(download::clearResult, Modifier.testTag("thread.download.close")) { Icon(Icons.close, "Close", tint = Palette.textSecondary) }
    }
}

/** Where a zip waits for its place. One that a stopped app left behind goes after a day. */
private suspend fun folder(context: Context): File = withContext(Dispatchers.IO) {
    File(context.cacheDir, "outputs").apply {
        mkdirs()
        listFiles()?.filter { it.lastModified() < System.currentTimeMillis() - DAY_MS }?.forEach { it.delete() }
    }
}

/** Copies [file] to [place], null when the user picked none, and removes it. The error for the user, or null. */
private suspend fun copy(context: Context, file: File, place: Uri?): String? = withContext(Dispatchers.IO) {
    try {
        if (place != null) {
            val out = context.contentResolver.openOutputStream(place, "wt") ?: throw IOException("the place cannot be written")
            out.use { to -> file.inputStream().use { it.copyTo(to) } }
        }
        null
    } catch (e: Exception) {
        // Half a zip looks saved and is not.
        runCatching { DocumentsContract.deleteDocument(context.contentResolver, checkNotNull(place)) }
        "Could not save the ZIP: ${e.message}. Pick another folder and try again."
    } finally {
        file.delete()
    }
}

private const val DAY_MS = 24 * 60 * 60 * 1000L
