import Foundation

extension Settings {
    /// The Library's ops as the demo host applies them: the folder appears
    /// when created, and a sync always finishes.
    mutating func demoApplyLibrary(_ op: SettingsOp) throws {
        func refuse(_ message: String) -> DemoSettingsRefusal { DemoSettingsRefusal(message: message) }
        switch op {
        case let .libraryUpdate(path, remoteSync, create):
            var lib = library ?? SettingsLibrary()
            if path != .keep { lib.path = path.applied(to: lib.path) ?? SettingsLibrary.defaultPath }
            if let remoteSync { lib.remoteSync = remoteSync }
            if create, !lib.exists {
                lib.exists = true
                lib.instructions = lib.instructions ?? ""
            }
            library = lib
        case let .libraryInstructionsSet(workspace, text):
            guard var lib = library, lib.exists else { throw refuse("this host has no Library folder; create it first") }
            guard text.utf8.count <= SettingsLibrary.instructionsLimit else { throw refuse("instructions are at most 16 KiB") }
            if let workspace {
                if let at = lib.workspaces.firstIndex(where: { $0.workspace == workspace }) {
                    lib.workspaces[at].instructions = text
                } else {
                    lib.workspaces.append(LibraryWorkspace(workspace: workspace, instructions: text))
                }
            } else {
                lib.instructions = text
            }
            library = lib
        case let .libraryImport(subscription):
            guard subscriptions.contains(where: { $0.name == subscription }) else {
                throw refuse("no subscription named \(subscription)")
            }
        case .librarySync:
            guard var lib = library else { throw refuse("this host has no Library") }
            lib.ahead = 0
            lib.behind = 0
            lib.problems = []
            lib.lastSync = Date()
            library = lib
        default:
            throw refuse("not a Library op")
        }
    }
}
