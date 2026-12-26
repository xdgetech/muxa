package tech.xdge.muxa.v2

import org.junit.Assert.assertEquals
import org.junit.Test

class PreviewFileTest {
    private fun list(vararg paths: String, root: String? = "app", branch: List<String>? = null) = ReaderList(
        root, paths.map { ReaderEntry(it) }, branch = branch?.let { b -> ReaderBranch("main", 1, b.map { ReaderEntry(it) }) },
    )

    private fun ids(files: List<PreviewFile>) = files.map { "${it.kind.wire}/${it.scope.name.lowercase()}/${it.entry.path}" }

    @Test
    fun namedFilesComeFirstAndEachPathOnce() {
        val files = PreviewFile.pick(
            listOf("b.rs", "PLAN.md", "gone.rs"), list("PLAN.md", "README.md", ".muxa/TASK.md"),
            list("a.rs", "PLAN.md", branch = listOf("a.rs", "b.rs")), list("shot.png"),
        )
        assertEquals(listOf("changes/branch/b.rs", "docs/uncommitted/PLAN.md", "changes/uncommitted/a.rs"), ids(files))
    }

    @Test
    fun aFolderWithoutARepoShowsItsDocumentsAndImages() {
        val files = PreviewFile.pick(emptyList(), list("report.md", ".muxa/TASK.md", root = null), null, list("chart.png", root = null))
        assertEquals(listOf("docs/uncommitted/report.md", "images/uncommitted/chart.png"), ids(files))
    }
}
