package tech.xdge.muxa.v2

import kotlinx.serialization.Serializable

/** A Project (ADR 0126): it groups Threads of one Workspace and keeps its own memory. A repo is in one Project at most. */
@Serializable
data class ProjectSpec(val name: String, val description: String? = null, val repos: List<String> = emptyList())
