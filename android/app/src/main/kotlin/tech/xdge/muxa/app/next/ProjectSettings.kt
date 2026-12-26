package tech.xdge.muxa.app.next

import androidx.compose.foundation.layout.Box
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import tech.xdge.muxa.app.ui.SecondaryButton
import tech.xdge.muxa.v2.ProjectSpec
import tech.xdge.muxa.v2.SettingsOp
import tech.xdge.muxa.v2.SettingsWorkspace

/** The Workspace's Projects (ADR 0126). A repo of [repos] without one starts a Project with one tap. */
@Composable
fun ProjectSettings(editor: SettingsEditor, ws: SettingsWorkspace, repos: List<String>) {
    var editing by remember { mutableStateOf<ProjectDraft?>(null) }
    val save = rememberInlineSave(editor)
    val on = !editor.readOnly
    SettingsHeader("Projects")
    SettingsCard {
        for (p in ws.projects) {
            EntryRow("settings.project.${p.name}", on, { editing = ProjectDraft.of(p) }, badge = p.name.take(2).uppercase()) {
                EntryTitle(p.name)
                p.description?.let { EntryDetail(it) }
                EntryDetail(if (p.repos.isEmpty()) "No repo" else p.repos.joinToString(", "))
            }
            CardDivider()
        }
        for (repo in ProjectDraft.freeRepos(ws.projects, repos)) {
            ActionRow("+ New Project from $repo", "settings.project.from.$repo", on) {
                save.run(listOf(SettingsOp.ProjectAdd(ws.name, ProjectSpec(ProjectDraft.nameOf(repo), repos = listOf(repo)))))
            }
        }
        ActionRow("+ New Project", "settings.project.add", on) { editing = ProjectDraft(isNew = true) }
    }
    SettingsNote(
        "A Project groups Threads and keeps its own memory. Its agents read the Workspace's memory too, but no other Project's.",
    )
    save.Error()
    editing?.let { ProjectDialog(editor, ws, repos, it) { editing = null } }
}

@Composable
private fun ProjectDialog(editor: SettingsEditor, ws: SettingsWorkspace, repos: List<String>, initial: ProjectDraft, close: () -> Unit) {
    var d by remember { mutableStateOf(initial) }
    FormDialog(
        if (d.isNew) "New Project" else d.name, "settings.project.form", d.name.isNotBlank(), { editor.save(listOf(d.op(ws.name))) }, close,
        remove = if (d.isNew) null else ({ editor.save(listOf(SettingsOp.ProjectRemove(ws.name, d.name))) }),
        removeTitle = "Remove Project",
    ) {
        Field(d.name, { d = d.copy(name = it) }, "Name", "project.name", enabled = d.isNew, placeholder = "Accounting")
        Field(
            d.description, { d = d.copy(description = it) }, "What it is about", "project.description", lines = 2,
            help = "The Workspace Bot reads this to choose a Project.",
        )
        val taken = ws.projects.filter { it.name != initial.name }.flatMap { it.repos }
        NameChips("Repos", (repos + initial.repos).distinct() - taken.toSet(), d.repos, "project.repo") { d = d.copy(repos = it) }
        if (!d.isNew) SettingsNote("When you remove a Project, its Threads and its memory stay. Agents started later use the Workspace's memory.")
    }
}

/** Picks a Project or none; [none] says what no choice means. */
@Composable
fun ProjectMenu(projects: List<ProjectSpec>, picked: String?, none: String, tag: String, pick: (String?) -> Unit) {
    var open by remember { mutableStateOf(false) }
    // Removed in Settings; the Thread keeps the name.
    val removed = picked != null && projects.none { it.name == picked }
    Box {
        SecondaryButton("Project: ${picked ?: none}${if (removed) " (removed)" else ""}", { open = true }, Modifier.testTag(tag))
        DropdownMenu(open, { open = false }) {
            for (name in listOf(null) + projects.map { it.name }) {
                DropdownMenuItem({ Text(name ?: none) }, {
                    open = false
                    if (name != picked) pick(name)
                }, Modifier.testTag("$tag.${name ?: "none"}"))
            }
        }
    }
}
