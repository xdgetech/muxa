import MuxaV2
import Observation
import SwiftUI

/// Where the user is: Home or Focus, the panes Focus shows, and its panels.
/// Views and the Mac's menu commands share it.
@MainActor
@Observable
final class NextNavigation {
    /// The main places (ADR 0127): the iPhone's tabs, the iPad sidebar's segments,
    /// the Mac's pages. `tasks` is Projects.
    enum Tab: Hashable { case inbox, tasks, routines, hosts, bots }

    /// A Task is open over the place in `tab`, which shows again when it closes.
    var focus = false
    var tab = Tab.inbox
    /// The Project open in Projects; a Thread opened from it goes back to it.
    var workProject: ProjectPlace?
    /// The Thread open in Projects, by its qualified id.
    var workThread: String?
    /// Bumped to show the end of the Chat in the key window.
    var latestMessage = 0
    /// Bumped to move the keyboard to the message field of the list.
    private(set) var writeRequest = 0
    /// The message field has not taken the keyboard yet.
    @ObservationIgnored private(set) var wantsWriting = false
    /// What the open Project's page shows.
    var projectPart = ProjectPage.Part.threads
    /// The phone's stacks, kept while a Task is open over them.
    var inboxPath: [String] = []
    enum WorkStep: Hashable { case project(ProjectPlace), thread(String) }

    var workPath: [WorkStep] {
        get { [workProject.map(WorkStep.project), workThread.map(WorkStep.thread)].compactMap { $0 } }
        set {
            workProject = newValue.lazy.compactMap { if case .project(let p) = $0 { p } else { nil } }.last
            workThread = newValue.lazy.compactMap { if case .thread(let id) = $0 { id } else { nil } }.last
        }
    }

    func openProject(_ p: ProjectPlace, chat: Bool = false) {
        focus = false
        tab = .tasks
        workThread = nil
        workProject = p
        projectPart = chat ? .chat : .threads
    }

    /// Shows the tab's list, whose message field takes the keyboard.
    func writeToBot() {
        focus = false
        tab = .tasks
        workPath = []
        wantsWriting = true
        writeRequest += 1
    }

    /// True once for each `writeToBot`.
    func takeWriteRequest() -> Bool {
        defer { wantsWriting = false }
        return wantsWriting
    }

    /// `from` is the Project whose page has the Thread; nil for the tab's list.
    func openThread(_ id: String, from: ProjectPlace? = nil) {
        focus = false
        workProject = from
        workThread = id
    }

    /// The Task the user just started, for the notice.
    var started: StartedTask?
    /// The open Task's terminal, then its shells (ADR 0079): the Mac shows
    /// them side by side, iOS one at a time.
    private(set) var panes: [String] = []
    /// The pane that has the keyboard.
    private(set) var active = 0
    /// Bumped to move the keyboard to the active pane.
    private(set) var focusRequest = 0
    /// The panel beside Focus shows one of the Inbox, the Reader and Chat.
    var showInbox = false {
        didSet { if showInbox { showReader = false; showChat = false } }
    }
    var showReader = false {
        didSet { if showReader { showInbox = false; showChat = false } }
    }
    var showChat = false {
        didSet { if showChat { showInbox = false; showReader = false } }
    }
    /// What a touch Task screen shows: its segments are the Chat and Reader panels.
    enum TaskView: Hashable { case chat, terminal, reader }

    var taskView: TaskView {
        get { showChat ? .chat : showReader ? .reader : .terminal }
        set {
            switch newValue {
            case .chat: showChat = true
            case .reader: showReader = true
            case .terminal:
                showChat = false
                showReader = false
            }
        }
    }

    var showPalette = false
    /// The Start Task sheet is open with this seed.
    var newTask: TaskSeed?
    /// The Thread sheet is open on this Thread (ADR 0123).
    var thread: ThreadLink?
    /// The Workspace Bot's sheet is open (ADR 0124).
    var workspaceBot: WorkspaceBotLink?
    /// What opens once the Thread or Workspace Bot sheet is gone; two sheets cannot swap at once.
    var afterThread: AfterThread?

    enum AfterThread { case newTask(TaskSeed), open(MuxaV2.Terminal), workspaceBot(WorkspaceBotLink) }
    /// An item Home picks when it shows next, e.g. from a Bot's page.
    var showItem: String?
    /// iOS: the Bot page to show, and the terminal to open on it (ADR 0086).
    /// The Mac keeps its Bots state in `MacChrome`.
    var botRoute: BotRoute?
    /// iOS: the tab each Bot's page was left on in this run, by `workspace/name`.
    var botTabs: [String: BotTab] = [:]
    /// iOS: the Bot page `showOnBotPage` opened on a terminal, by `workspace/name`;
    /// it keeps that terminal instead of landing.
    var botRoutedTo: String?
    var sidebar = NavigationSplitViewVisibility.all
    /// A Settings page another place asked for, e.g. the host summary;
    /// Settings shows it and clears this.
    var settingsRequest: SettingsPlace?

    /// The open Task's terminal (its agent), whichever pane has the keyboard.
    /// Picking one of its shells makes that pane active; picking another
    /// terminal opens it.
    var terminal: String? {
        get { panes.first }
        set {
            guard let id = newValue else { return }
            if let at = panes.firstIndex(of: id) {
                active = at
            } else {
                panes = [id]
                active = 0
            }
            focusRequest += 1
        }
    }

    /// Moves the keyboard back to the active pane, as after a popup closes.
    func refocus() { focusRequest += 1 }

    /// The terminal of the pane that has the keyboard.
    var activePane: String? { panes.indices.contains(active) ? panes[active] : nil }

    /// Where a terminal opens instead of Focus; true when it took it. The
    /// Mac shows a Bot's terminals on the Bot's page (ADR 0086).
    @ObservationIgnored var openElsewhere: (@MainActor (MuxaV2.Terminal) -> Bool)?

    func open(_ t: MuxaV2.Terminal) {
        if openElsewhere?(t) == true { return }
        terminal = t.id
        focus = true
    }

    /// Closes the Start Task sheet. The user stays where they are (ADR 0127).
    func taskStarted(_ t: MuxaV2.Terminal?) {
        newTask = nil
        if let t, openElsewhere?(t) != true { started = StartedTask(terminal: t) }
    }

    /// Goes on to `next`, after the Thread sheet when it is open.
    func leaveThread(_ next: AfterThread) {
        guard thread != nil else { return go(next) }
        afterThread = next
        thread = nil
    }

    func leaveWorkspaceBot(_ next: AfterThread) {
        guard workspaceBot != nil else { return go(next) }
        afterThread = next
        workspaceBot = nil
    }

    func threadClosed() {
        let next = afterThread
        afterThread = nil
        if let next { go(next) }
    }

    private func go(_ next: AfterThread) {
        switch next {
        case .newTask(let seed): newTask = seed
        case .open(let t): open(t)
        case .workspaceBot(let link): workspaceBot = link
        }
    }

    /// The pane to the right of the active one, or the first after the last.
    func nextPane() { stepPane(by: 1) }

    func previousPane() { stepPane(by: -1) }

    private func stepPane(by step: Int) {
        guard panes.count > 1 else { return }
        active = (active + step + panes.count) % panes.count
        focusRequest += 1
    }

    /// `⌘1`…`⌘9`: `n` counts from 1.
    func focusPane(_ n: Int) {
        guard panes.indices.contains(n - 1) else { return }
        active = n - 1
        focusRequest += 1
    }

    /// The user clicked into a pane.
    func activate(_ index: Int) {
        if panes.indices.contains(index) { active = index }
    }

    /// The open Task's live shells, in the server's order. The pane with the
    /// keyboard keeps it while it is there; a new shell `focus` names takes it.
    func sync(shells: [String], focus: String? = nil) {
        guard let task = panes.first else { return }
        let current = activePane
        let next = [task] + shells
        guard next != panes || focus != nil else { return }
        panes = next
        active = (focus ?? current).flatMap(next.firstIndex(of:)) ?? 0
        focusRequest += 1
    }

    /// The open Task ended: Focus shows none.
    func closeTask() {
        panes = []
        active = 0
    }

    func toggleSidebar() {
        sidebar = sidebar == .detailOnly ? .all : .detailOnly
    }
}

/// A Bot's page on iOS, with one of its terminals open on it or none. Each
/// request is new, so asking for the same page again still moves there.
struct BotRoute: Equatable {
    let id = UUID()
    var host: HostRef
    var workspace: String
    var bot: String
    var terminal: String?
}
