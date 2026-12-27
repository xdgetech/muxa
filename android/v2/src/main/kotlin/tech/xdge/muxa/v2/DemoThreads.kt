package tech.xdge.muxa.v2

/** The demo server's Threads, by the host's rules (ADR 0123). */
internal class DemoThreads(
    terminals: List<Terminal>,
    paused: List<Paused>,
    said: Map<String, List<ThreadEntry>>,
    reviews: List<InboxItem>,
    private val now: () -> Long,
) {
    private val records = mutableListOf<ThreadRecord>()

    init {
        (terminals + paused.map { it.terminal }).filter { it.isTaskAgent && it.bot == null }.forEach { t ->
            start(t, null, null)
            said[t.id].orEmpty().forEach { said(t.id, it.kind, it.text) }
        }
        reviews.filter { it.kind == ItemKind.REVIEW }.forEach(::reviewed)
    }

    /** The newest first. */
    val list: List<WorkThread> get() = records.map { it.thread }.reversed()

    fun record(id: String?): ThreadRecord? = records.firstOrNull { it.thread.id == id }

    fun start(t: Terminal, thread: String?, goal: String?, byBot: Boolean = false, project: String? = null, agent: String? = null) {
        if (indexOf(t.id) >= 0) return
        val title = t.taskTitle ?: t.name ?: "Task"
        var at = records.indexOfFirst { it.thread.id == thread }
        if (at < 0) {
            records += ThreadRecord(WorkThread("th${records.size + 1}", t.labels["muxa.workspace"], title, now(), project = project, agent = agent), emptyList())
            at = records.lastIndex
        }
        edit(at) { it.copy(done = false, tasks = it.tasks + ThreadTask(t.id, title, t.taskDir, byBot = byBot)) }
        log(at, "task", goal ?: title, t.id)
    }

    fun move(old: String, new: String) {
        val at = indexOf(old)
        if (at < 0) return
        edit(at) { r ->
            val known = r.tasks.any { it.terminal == new }
            r.copy(tasks = if (known) r.tasks.filter { it.terminal != old } else r.tasks.map { if (it.terminal == old) it.copy(terminal = new) else it })
        }
        records[at] = records[at].let { r -> r.copy(outputs = r.outputs.map { if (it.terminal == old) it.copy(terminal = new) else it }) }
    }

    fun said(terminal: String, kind: String, text: String?) {
        val at = indexOf(terminal)
        if (at >= 0) log(at, kind, text, terminal)
    }

    /** What a review names replaces what the Task's last one named (ADR 0132). */
    fun reviewed(item: InboxItem) {
        val terminal = item.terminal ?: return
        val at = indexOf(terminal)
        if (at < 0) return
        val files = item.files.orEmpty()
        val links = item.links.orEmpty()
        val new = TaskOutputs(terminal, now(), files, links).takeIf { files.isNotEmpty() || links.isNotEmpty() }
        records[at] = records[at].let { r -> r.copy(outputs = r.outputs.filter { it.terminal != terminal } + listOfNotNull(new)) }
    }

    fun close(terminal: String, kind: String) {
        val at = indexOf(terminal)
        if (at < 0) return
        edit(at) { r ->
            val tasks = r.tasks.map { if (it.terminal == terminal) it.copy(closed = true) else it }
            r.copy(tasks = tasks, done = tasks.all { it.closed })
        }
        log(at, kind, null, terminal)
    }

    fun note(id: String, kind: String, text: String) {
        val at = records.indexOfFirst { it.thread.id == id }
        if (at >= 0) records[at] = records[at].let { it.copy(log = it.log + ThreadEntry(now(), kind, text)) }
    }

    /** A plan of two steps, as the demo's Bot splits any work. */
    fun propose(title: String, workspace: String, repo: String, goal: String, project: String?, agent: String? = null): String {
        val id = "th${records.size + 1}"
        fun place(branch: String) = PlanPlace("branch", repo, branch)
        val steps = listOf(
            PlanStep("change", "Make the change", goal, place("bot/change"), agent = agent),
            PlanStep("tests", "Add the tests", "Cover the change:\n\n- the **happy path**\n- an expired session", place("bot/tests"), after = listOf("change"), agent = agent),
        )
        val plan = ThreadPlan("proposed", 1, "The change first, then its tests.", steps)
        records += ThreadRecord(WorkThread(id, workspace, title, now(), plan = plan, project = project, agent = agent), emptyList())
        return id
    }

    fun editPlan(id: String, change: (ThreadPlan) -> ThreadPlan) {
        val at = records.indexOfFirst { it.thread.id == id }
        if (at >= 0) edit(at) { it.copy(plan = it.plan?.let(change)) }
    }

    fun threadOf(terminal: String): String? = records.getOrNull(indexOf(terminal))?.thread?.id

    fun setProject(id: String, project: String?) {
        val at = records.indexOfFirst { it.thread.id == id }
        if (at >= 0) edit(at) { it.copy(project = project) }
    }

    /** False when there is no such Thread. */
    fun setDone(id: String?, done: Boolean): Boolean {
        val at = records.indexOfFirst { it.thread.id == id }
        if (at >= 0) edit(at) { it.copy(done = done) }
        return at >= 0
    }

    private fun indexOf(terminal: String) = records.indexOfFirst { r -> r.thread.tasks.any { it.terminal == terminal } }

    private fun edit(at: Int, change: (WorkThread) -> WorkThread) {
        records[at] = records[at].let { it.copy(thread = change(it.thread)) }
    }

    private fun log(at: Int, kind: String, text: String?, terminal: String) {
        records[at] = records[at].let { it.copy(log = it.log + ThreadEntry(now(), kind, text, terminal)) }
    }
}
