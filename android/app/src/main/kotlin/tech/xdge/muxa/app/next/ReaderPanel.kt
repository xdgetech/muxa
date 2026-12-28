package tech.xdge.muxa.app.next

import android.content.Intent
import android.graphics.BitmapFactory
import android.net.Uri
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import tech.xdge.muxa.app.reader.HtmlWebView
import tech.xdge.muxa.app.reader.ReaderWebView
import tech.xdge.muxa.app.ui.Icons
import tech.xdge.muxa.app.ui.LinkButton
import tech.xdge.muxa.v2.DiffScope
import tech.xdge.muxa.v2.ReaderContent
import tech.xdge.muxa.v2.ReaderEntry
import tech.xdge.muxa.v2.ReaderKind
import tech.xdge.muxa.v2.ReaderList
import tech.xdge.muxa.v2.Terminal

/** A file to open in the Reader. */
internal data class ReaderTarget(val kind: ReaderKind, val path: String, val scope: DiffScope)

/**
 * The Reader beside a terminal (plan F2): the documents, changed files and
 * images of a Task's or a Routine run's folder. [start] opens that file first;
 * Back then leads to its list. [list] is the one to show without a file.
 */
@Composable
internal fun ReaderPanel(model: NextModel, terminal: Terminal, modifier: Modifier, start: ReaderTarget? = null, list: ReaderKind = ReaderKind.DOCS) {
    var kind by rememberSaveable(terminal.id) { mutableStateOf(start?.kind ?: list) }
    // The documents opened, the shown one last: Back returns to the one a link left.
    var opened by remember(terminal.id) { mutableStateOf(listOfNotNull(start)) }
    var linkNote by remember(terminal.id) { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    fun back() {
        opened = opened.dropLast(1)
        linkNote = null
    }

    // A link opens only a document the Reader lists; the web view never navigates.
    fun follow(path: String) {
        scope.launch {
            val listed = model.readerList(terminal.id, ReaderKind.DOCS)?.entries.orEmpty().any { it.path == path }
            val next = ReaderTarget(ReaderKind.DOCS, path, DiffScope.UNCOMMITTED)
            // A second tap before the first opened adds nothing.
            if (listed && opened.lastOrNull() == next) return@launch
            if (listed) {
                opened = opened + next
                linkNote = null
            } else {
                linkNote = "$path is not one of the Reader's documents."
            }
        }
    }
    val target = opened.lastOrNull()
    var shownList by remember(terminal.id, kind) { mutableStateOf<ReaderList?>(null) }
    var loading by remember(terminal.id, kind) { mutableStateOf(true) }
    LaunchedEffect(terminal.id, kind, target == null) {
        // Read again after Back; an open file needs it only for the files beside it.
        if (terminal.taskDir == null || (target != null && shownList != null)) return@LaunchedEffect
        shownList = model.readerList(terminal.id, kind)
        loading = false
    }
    val files = target?.takeIf { it.kind == kind }?.let { t ->
        shownList?.let { if (t.scope == DiffScope.BRANCH) it.branch?.entries else it.entries }
    }.orEmpty()
    val at = files.indexOfFirst { it.path == target?.path }

    // Replaces the shown file, so Back still leads to the list.
    fun moved(by: Int): Boolean {
        val next = files.getOrNull(at + by)
        if (at < 0 || target == null || next == null) return false
        opened = opened.dropLast(1) + target.copy(path = next.path)
        linkNote = null
        return true
    }
    Column(modifier.testTag("focus.readerpanel")) {
        when {
            terminal.taskDir == null -> Empty("Only a Task's agent or a Routine run has files to read.")
            target != null -> {
                BackHandler { back() }
                // Not `::moved`: two references to it are equal, so the one of an earlier file would stay.
                val step = arrowSteps { moved(it) }
                Row(Modifier.fillMaxWidth().padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    IconButton({ back() }, Modifier.testTag("reader.back")) { Icon(Icons.back, "Back") }
                    Text(target.path.substringAfterLast('/'), Modifier.weight(1f).testTag("reader.path"), style = MaterialTheme.typography.titleSmall,
                        maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (at >= 0) FileSteps(at, files.size, step)
                }
                linkNote?.let {
                    Text(it, Modifier.padding(horizontal = 16.dp), style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.error)
                }
                key(target) { ReaderDocument(model, terminal.id, target, ::follow, Modifier.weight(1f)) }
            }
            else -> {
                Row(Modifier.padding(8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for ((k, label) in listOf(ReaderKind.DOCS to "Docs", ReaderKind.CHANGES to "Changes", ReaderKind.IMAGES to "Images")) {
                        FilterChip(kind == k, { kind = k }, { Text(label) }, Modifier.testTag("reader.kind.${k.wire}"))
                    }
                }
                ReaderFiles(shownList, loading, kind, Modifier.weight(1f)) { path, diff -> opened = listOf(ReaderTarget(kind, path, diff)) }
            }
        }
    }
}

/** The previous and next file, and where the shown one is among them. */
@Composable
private fun FileSteps(at: Int, count: Int, step: (Int) -> Unit) {
    IconButton({ step(-1) }, Modifier.testTag("reader.previous"), enabled = at > 0) { Icon(Icons.backChevron, "Previous File", Modifier.size(18.dp)) }
    Text("${at + 1} of $count", Modifier.testTag("reader.position"), style = MaterialTheme.typography.labelMedium,
        color = MaterialTheme.colorScheme.onSurfaceVariant)
    IconButton({ step(1) }, Modifier.testTag("reader.next"), enabled = at < count - 1) { Icon(Icons.chevron, "Next File") }
}

@Composable
private fun ReaderFiles(shown: ReaderList?, loading: Boolean, kind: ReaderKind, modifier: Modifier, open: (String, DiffScope) -> Unit) {
    if (shown == null) {
        Box(modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
            if (loading) CircularProgressIndicator() else Text("No files.", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        return
    }
    LazyColumn(modifier) {
        item(key = "root") {
            Text(shown.root ?: "Folder", Modifier.padding(16.dp, 8.dp), style = MaterialTheme.typography.titleSmall)
        }
        if (shown.entries.isEmpty()) {
            item(key = "empty") {
                Text(emptyText(kind), Modifier.padding(16.dp, 4.dp), color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        items(shown.entries, key = { "u/${it.path}" }) { e -> FileRow(e) { open(e.path, DiffScope.UNCOMMITTED) } }
        shown.branch?.let { b ->
            item(key = "branch") {
                Text("${b.commits} commits since ${b.base}", Modifier.padding(16.dp, 12.dp, 16.dp, 4.dp),
                    style = MaterialTheme.typography.titleSmall)
            }
            items(b.entries, key = { "b/${it.path}" }) { e -> FileRow(e) { open(e.path, DiffScope.BRANCH) } }
        }
        if (shown.truncated) {
            item(key = "more") {
                Text("More files than shown.", Modifier.padding(16.dp, 8.dp), style = MaterialTheme.typography.labelSmall)
            }
        }
    }
}

private fun emptyText(kind: ReaderKind) = when (kind) {
    ReaderKind.DOCS -> "No documents."
    ReaderKind.CHANGES -> "No changes."
    ReaderKind.IMAGES -> "No images."
}

@Composable
private fun FileRow(e: ReaderEntry, onClick: () -> Unit) {
    Column(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 8.dp).testTag("reader.file.${e.path}")) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            e.status?.let { Text(it.take(1).uppercase() + " ", color = MaterialTheme.colorScheme.onSurfaceVariant) }
            Text(e.title ?: e.path, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
            if (e.ignored) {
                Text("ignored ", style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { contentDescription = "not in git" }.testTag("reader.ignored.${e.path}"))
            }
            if (e.added != null && e.removed != null) {
                Text("+${e.added} −${e.removed}", style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (e.title != null) {
            Text(e.path, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

/** One open file, kept current while it is shown. */
@Composable
private fun ReaderDocument(model: NextModel, terminal: String, target: ReaderTarget, follow: (String) -> Unit, modifier: Modifier) {
    var reader by remember(target) { mutableStateOf<Int?>(null) }
    var attempt by remember(target) { mutableStateOf(0) }
    val scope = rememberCoroutineScope()
    LaunchedEffect(target, attempt) {
        val job = coroutineContext.job
        // Not cancelled half way: a file that left the screen while the host opened it is closed.
        withContext(NonCancellable) {
            val n = model.openReader(terminal, target.kind, target.path, target.scope)
            if (job.isActive) reader = n else n?.let(model::closeReader)
        }
    }
    DisposableEffect(target) {
        onDispose { reader?.let(model::closeReader) }
    }
    val n = reader
    val ended = n?.let { model.readerEnded[it] }
    val content = n?.let { model.readerContents[it] }
    Box(modifier.fillMaxSize()) {
        when {
            ended != null -> Column(Modifier.align(Alignment.Center).padding(16.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                Text(ended, color = MaterialTheme.colorScheme.onSurfaceVariant)
                LinkButton("Open again", {
                    scope.launch {
                        n.let(model::closeReader)
                        attempt += 1
                    }
                })
            }
            content != null -> Shown(target, content, follow)
            else -> CircularProgressIndicator(Modifier.align(Alignment.Center))
        }
    }
}

@Composable
private fun Shown(target: ReaderTarget, content: ReaderContent, follow: (String) -> Unit) {
    val context = LocalContext.current
    // Web links open in the browser, and a document's relative links its other documents.
    val onLink: (String, String) -> Unit = { href, from ->
        val uri = Uri.parse(href)
        if (uri.scheme == "http" || uri.scheme == "https") {
            context.startActivity(Intent(Intent.ACTION_VIEW, uri))
        } else if (target.kind == ReaderKind.DOCS) {
            ReaderLinks.resolve(href, from)?.let(follow)
        }
    }
    val html = target.path.substringAfterLast('.').lowercase() in setOf("html", "htm")
    when {
        target.kind == ReaderKind.DOCS && html -> HtmlWebView(content.text.orEmpty(), Modifier.fillMaxSize())
        target.kind == ReaderKind.DOCS -> ReaderWebView(content.text.orEmpty(), content.path, diff = false, onLink, Modifier.fillMaxSize())
        target.kind == ReaderKind.CHANGES && content.binary -> Empty("A binary file: its diff has no text.")
        target.kind == ReaderKind.CHANGES -> ReaderWebView(content.text.orEmpty(), content.path, diff = true, onLink, Modifier.fillMaxSize())
        else -> {
            val bitmap = remember(content.data) { content.bytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) } }
            if (bitmap == null) {
                Empty("Not an image.")
            } else {
                Image(bitmap.asImageBitmap(), target.path, Modifier.fillMaxSize().testTag("reader.image"), contentScale = ContentScale.Fit)
            }
        }
    }
}
