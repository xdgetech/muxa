#if DEBUG
import AppKit
import MuxaSession
import MuxaV2
import os
import SwiftUI

/// Debug builds only: with `MUXA_PASTECHECK=<log>`, the app pastes a text of
/// `MUXA_PASTE_LINES` lines (default 400, about 40 characters each) into the
/// message field of `MUXA_PASTE_PLACE`, types one character, sends, and logs the
/// longest time the main thread did not answer after each. `chat` has a conversation
/// of 300 messages. It runs in the background, without a screen session.
@MainActor
enum PasteCheck {
    enum Place: String { case work, project, thread, bot, first, goal, chat }

    static func runIfAsked() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MUXA_PASTECHECK"] else { return }
        let place = env["MUXA_PASTE_PLACE"].flatMap(Place.init) ?? .work
        let lines = env["MUXA_PASTE_LINES"].flatMap(Int.init) ?? 400
        let model = NextModel(hosts: HostStore(file: FileManager.default.temporaryDirectory.appendingPathComponent("pastecheck-hosts.json")))
        let nav = NextNavigation()
        let chrome = MacChrome()
        let window = ReaderCheck.mainWindow(model: model, nav: nav, chrome: chrome)
        Task {
            await model.startDemo()
            for _ in 0..<50 where model.terminals.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            open(place, model: model, nav: nav, chrome: chrome)
            try? await Task.sleep(for: .seconds(2))
            if place == .chat {
                for c in model.connections.values { for n in c.chats.keys { c.chats[n] = conversation } }
                try? await Task.sleep(for: .seconds(2))
            }
            let line = await check(window, place, text(lines: lines), model)
            do {
                try "\(place.rawValue) lines=\(lines) \(line)\n".write(toFile: path, atomically: true, encoding: .utf8)
                exit(0)
            } catch {
                NSLog("muxa pastecheck: could not write %@: %@", path, error.localizedDescription)
                exit(1)
            }
        }
    }

    private static func open(_ place: Place, model: NextModel, nav: NextNavigation, chrome: MacChrome) {
        let app = WorkspaceBotPlace(host: .demo(1), workspace: "app")
        switch place {
        case .work: nav.tab = .tasks
        case .project: nav.openProject(ProjectPlace(at: app, project: nil))
        case .thread:
            nav.tab = .tasks
            nav.openThread("th1")
        case .bot:
            let bot = BotPick.bot(host: .demo(1), workspace: "app", name: "pr-watch")
            nav.tab = .bots
            chrome.botTab = .home
            chrome.botTabs[bot] = .home
            chrome.botRoutedTo = bot
            chrome.botPick = bot
        case .first: nav.workspaceBot = WorkspaceBotLink(place: WorkspaceBotPlace(host: .demo(1), workspace: "Personal"))
        case .goal: nav.newTask = TaskSeed(title: "Paste", workspace: "app", host: .demo(1))
        case .chat:
            nav.focus = true
            nav.terminal = "t1"
            nav.showChat = true
        }
    }

    private static func check(_ window: NSWindow, _ place: Place, _ text: String, _ model: NextModel) async -> String {
        let shown = window.attachedSheet ?? window
        guard let root = shown.contentView?.superview ?? shown.contentView, let field = field(in: root, place) else { return "no field" }
        shown.makeFirstResponder(field)
        try? await Task.sleep(for: .milliseconds(500))
        guard let editor = shown.firstResponder as? NSTextView else { return "no editor" }
        let busy = MainThreadBusy()
        let empty = height(of: field)
        editor.insertText(text, replacementRange: editor.selectedRange())
        let paste = await busy.longest(after: .seconds(2))
        let whole = editor.string == text
        let full = height(of: field)
        editor.insertText("あ", replacementRange: editor.selectedRange())
        let key = await busy.longest(after: .seconds(1))
        if let png = ProcessInfo.processInfo.environment["MUXA_PASTE_SHOT"] { draw(root, to: png) }
        var line = String(format: "chars=%d whole=%@ height=%.0f..%.0f paste=%.3fs key=%.3fs", text.count, whole ? "yes" : "no", empty, full, paste, key)
        if place != .goal {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                 windowNumber: shown.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                                 isARepeat: false, keyCode: 36).map(shown.sendEvent)
            }
            line += String(format: " send=%.3fs", await busy.longest(after: .seconds(4)))
            if place == .chat {
                // The conversation comes back from the agent's records with the message in it.
                let said = ChatEntry(id: "pasted", kind: "user", text: text)
                for c in model.connections.values { for n in c.chats.keys { c.chats[n]?.append(said) } }
                line += String(format: " shown=%.3fs", await busy.longest(after: .seconds(2)))
            }
        }
        return line
    }

    private static func field(in root: NSView, _ place: Place) -> NSView? {
        let fields = all(in: root) { v in
            (v as? NSTextView)?.isEditable == true && (v as? NSTextView)?.isFieldEditor == false || (v as? NSTextField)?.isEditable == true
        }
        // The Goal is under the Title; every other place has its message field last.
        guard place == .goal else { return fields.last }
        return fields.sorted { $0.convert($0.bounds, to: nil).maxY > $1.convert($1.bounds, to: nil).maxY }.dropFirst().first
    }

    private static func height(of field: NSView) -> CGFloat { ((field as? NSTextView)?.enclosingScrollView ?? field).frame.height }

    private static func all(in view: NSView, where matches: (NSView) -> Bool) -> [NSView] {
        (matches(view) ? [view] : []) + view.subviews.flatMap { all(in: $0, where: matches) }
    }

    private static func draw(_ view: NSView, to png: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: png))
    }

    private static func text(lines: Int) -> String {
        (1...lines).map { "\($0) 来期の消費税について、簡易課税制度の適用を含めた最も有利な課税方式を検討します。" }.joined(separator: "\n")
    }

    private static var conversation: [ChatEntry] {
        (0..<300).map { n in
            switch n % 3 {
            case 0: ChatEntry(id: "long\(n)", kind: "user", text: "Check part \(n) of the login once more, and say what is left.")
            case 1: ChatEntry(id: "long\(n)", kind: "tool", tool: ChatTool(name: "Bash", summary: "cargo test part\(n)", result: "42 passed\n0 failed"))
            default: ChatEntry(id: "long\(n)", kind: "assistant", text: "Part \(n) is **done**:\n\n- `login.rs` keeps the session\n- the test passes\n\nNothing is left here.")
            }
        }
    }
}

/// How long the main thread takes to answer: a thread of its own asks again and again.
private final class MainThreadBusy: Sendable {
    private struct State {
        var worst: TimeInterval = 0
        /// When the question without an answer yet was asked.
        var asked: TimeInterval?

        mutating func count(_ now: TimeInterval) { if let asked { worst = max(worst, now - asked) } }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init() {
        Thread.detachNewThread { [state] in
            while true {
                state.withLock { $0.asked = Self.now }
                DispatchQueue.main.sync {}
                state.withLock {
                    $0.count(Self.now)
                    $0.asked = nil
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }
    }

    /// The longest wait since the last call, over `time` and the work still running then.
    func longest(after time: Duration) async -> TimeInterval {
        try? await Task.sleep(for: time)
        return state.withLock {
            $0.count(Self.now)
            let worst = $0.worst
            $0.worst = 0
            return worst
        }
    }
}
#endif
