package tech.xdge.muxa.v2

/** The Library ops (ADR 0112) on the demo's settings, as the server's memory settings apply them. */
internal object DemoLibrary {
    fun apply(s: Settings, op: SettingsOp): Settings = when (op) {
        is SettingsOp.LibraryUpdate -> {
            val old = s.library ?: SettingsLibrary(SettingsLibrary.DEFAULT_PATH)
            val path = when (val p = op.path) {
                Patch.Keep -> old.path
                Patch.Clear -> SettingsLibrary.DEFAULT_PATH
                is Patch.Set -> p.value
            }
            s.copy(library = old.copy(path = path, remoteSync = op.remoteSync ?: old.remoteSync, exists = old.exists || op.create))
        }
        is SettingsOp.LibraryInstructionsSet -> {
            val lib = s.library?.takeIf { it.exists } ?: throw IllegalArgumentException("this host has no Library folder; create it first")
            require(op.text.toByteArray(Charsets.UTF_8).size <= SettingsLibrary.MAX_INSTRUCTIONS_BYTES) { "instructions are at most 16 KiB" }
            s.copy(library = instructions(lib, op.workspace, op.text))
        }
        is SettingsOp.LibraryImport -> {
            require(s.subscriptions.any { it.name == op.subscription }) { "no subscription named \"${op.subscription}\"" }
            s
        }
        SettingsOp.LibrarySync -> {
            val lib = s.library ?: throw IllegalArgumentException("this host has no Library")
            // The demo has no remote: every sync ends now, with nothing left to push or pull.
            s.copy(library = lib.copy(ahead = 0, behind = 0, problems = emptyList(), lastSync = System.currentTimeMillis() / 1000))
        }
        else -> throw IllegalArgumentException("not a Library op")
    }

    private fun instructions(lib: SettingsLibrary, workspace: String?, text: String): SettingsLibrary = when {
        workspace == null -> lib.copy(instructions = text)
        lib.workspace(workspace) != null ->
            lib.copy(workspaces = lib.workspaces.map { if (it.workspace == workspace) it.copy(instructions = text) else it })
        else -> lib.copy(workspaces = lib.workspaces + LibraryWorkspace(workspace, instructions = text))
    }
}
