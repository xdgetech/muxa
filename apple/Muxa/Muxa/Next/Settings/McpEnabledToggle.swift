import MuxaV2
import SwiftUI

/// One MCP server's on/off switch (ADR 0117). Off keeps the definition, but no
/// new agent gets the server, so a claude.ai connector for the same endpoint can load.
struct McpEnabledToggle: View {
    @Environment(NextModel.self) private var model
    let workspace: String
    let spec: McpSpec
    @State private var error: String?

    static let note = "Turn a server off to keep it here without giving it to agents, "
        + "for example so a claude.ai connector for the same service loads instead. "
        + "A running agent keeps what it started with; the change applies when it next starts or restarts."

    var body: some View {
        // A closure, not `set: save`: Swift 6.3.3 crashes in IRGen on that method
        // reference's isolated conversion thunk.
        VStack(alignment: .trailing, spacing: 4) {
            Toggle("On", isOn: Binding(get: { spec.enabled }, set: { save($0) }))
                .labelsHidden()
                .disabled(model.settings.readOnly || model.settings.saving)
                .accessibilityLabel("\(spec.name) on")
                .accessibilityIdentifier("mcp.\(spec.name).enabled")
            SaveError(text: error, id: "mcp.\(spec.name).enabled.error")
        }
    }

    private func save(_ on: Bool) {
        var changed = spec
        changed.enabled = on
        let op = SettingsOp.mcpUpdate(workspace: workspace, mcp: changed)
        Task { error = await model.settings.save([op]) }
    }
}
