#if DEBUG
import AppKit
import MuxaSession
import MuxaV2
import SwiftUI

/// Debug builds only: with `MUXA_CHATCHECK=<log>`, the app opens a Chat of
/// `MUXA_CHAT_ENTRIES` entries (default 450) with long replies, in a window of
/// `MUXA_CHAT_HEIGHT` points (default 900), scrolls it
/// up and down, makes the window narrower and wider in the middle, lets
/// the last reply grow, and logs how long the main thread worked on each. It runs in the background, without a screen session.
@MainActor
enum ChatCheck {
    static func runIfAsked() {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["MUXA_CHATCHECK"] else { return }
        let count = env["MUXA_CHAT_ENTRIES"].flatMap(Int.init) ?? 450
        let model = NextModel(hosts: HostStore(file: FileManager.default.temporaryDirectory.appendingPathComponent("chatcheck-hosts.json")))
        let nav = NextNavigation()
        let window = ReaderCheck.mainWindow(model: model, nav: nav, chrome: MacChrome())
        window.setContentSize(NSSize(width: 1440, height: env["MUXA_CHAT_HEIGHT"].flatMap(Double.init) ?? 900))
        Task {
            await model.startDemo()
            for _ in 0..<50 where model.terminals.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
            nav.focus = true
            nav.terminal = "t1"
            nav.showChat = true
            try? await Task.sleep(for: .seconds(2))
            let line = await check(window, model, conversation(count))
            do {
                try "entries=\(count) \(line)\n".write(toFile: path, atomically: true, encoding: .utf8)
                exit(0)
            } catch {
                NSLog("muxa chatcheck: could not write %@: %@", path, error.localizedDescription)
                exit(1)
            }
        }
    }

    private static func check(_ window: NSWindow, _ model: NextModel, _ entries: [ChatEntry]) async -> String {
        let busy = MainThreadBusy()
        var cpu = CPU()
        show(entries, model)
        let open = await busy.longest(after: .seconds(4))
        var line = String(format: "open: longest=%.3fs cpu=%.3fs", open, cpu.lap())
        guard let scroll = window.contentView.flatMap(chatScroll) else { return line + " no list" }
        line += " end=\(Int(fromEnd(scroll)))"
        for (name, sign) in [("up", -1.0), ("down", 1.0)] {
            var steps: [Double] = []
            for _ in 0..<600 {
                let clip = scroll.contentView, before = clip.bounds.minY
                let start = ProcessInfo.processInfo.systemUptime
                let to = NSRect(x: 0, y: before + sign * 240, width: clip.bounds.width, height: clip.bounds.height)
                clip.scroll(to: clip.constrainBoundsRect(to).origin)
                scroll.reflectScrolledClipView(clip)
                window.layoutIfNeeded()
                window.displayIfNeeded()
                steps.append(ProcessInfo.processInfo.systemUptime - start)
                if abs(clip.bounds.minY - before) < 0.5 { break }
                try? await Task.sleep(for: .milliseconds(4))
            }
            if name == "up" { line += " | row at the top, by width: " + (await places(window, scroll)) }
            steps.sort()
            line += String(format: " | %@: steps=%d mean=%.1fms p95=%.1fms worst=%.1fms cpu=%.3fs", name, steps.count,
                           steps.reduce(0, +) / Double(steps.count) * 1000, steps[steps.count * 95 / 100] * 1000, (steps.last ?? 0) * 1000, cpu.lap())
        }
        _ = await busy.longest(after: .milliseconds(500))
        _ = cpu.lap()
        guard var last = entries.last, let whole = last.text else { return line }
        let reply = messages(in: scroll).max { $0.convert($0.bounds, to: nil).minY > $1.convert($1.bounds, to: nil).minY }
        reply.map { _ = window.makeFirstResponder($0) }
        reply?.setSelectedRange(NSRange(location: 6, length: 40))
        for n in 1...60 {
            last.text = whole + "\n\n" + String(repeating: "The reply grows by some words. ", count: n)
            show(entries.dropLast() + [last], model)
            try? await Task.sleep(for: .milliseconds(30))
        }
        line += String(format: " | grow: longest=%.3fs end=%.0f", await busy.longest(after: .seconds(1)), fromEnd(scroll))
        line += " selected=\(reply.map { NSStringFromRange($0.selectedRange()) } ?? "none") of \(reply?.string.suffix(12) ?? "")"
        return line + String(format: " cpu=%.3fs", cpu.lap())
    }

    /// The row at the top of the view after each new width of the window: a reader keeps their place.
    private static func places(_ window: NSWindow, _ scroll: NSScrollView) async -> String {
        guard let table = scroll.documentView as? NSTableView else { return "no table" }
        let clip = scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: table.rect(ofRow: table.numberOfRows / 2).minY + 30))
        scroll.reflectScrolledClipView(clip)
        try? await Task.sleep(for: .seconds(1))
        var rows: [Int] = []
        for width in [1440.0, 1100, 1700, 1440] {
            window.setContentSize(NSSize(width: width, height: window.contentView?.bounds.height ?? 900))
            try? await Task.sleep(for: .seconds(1))
            rows.append(table.row(at: NSPoint(x: 20, y: clip.bounds.minY + scroll.contentInsets.top + 2)))
        }
        return rows.map(String.init).joined(separator: ",")
    }

    private static func show(_ entries: [ChatEntry], _ model: NextModel) {
        for c in model.connections.values { for n in c.chats.keys { c.chats[n] = entries } }
    }

    private static func messages(in view: NSView) -> [MessageNSTextView] {
        ((view as? MessageNSTextView).map { [$0] } ?? []) + view.subviews.flatMap(messages)
    }

    /// How many points of the Chat are below what shows.
    private static func fromEnd(_ scroll: NSScrollView) -> CGFloat {
        (scroll.documentView?.frame.maxY ?? 0) + scroll.contentInsets.bottom - scroll.documentVisibleRect.maxY
    }

    /// The scroll view of the longest list on screen, which is the Chat.
    private static func chatScroll(in root: NSView) -> NSScrollView? {
        tables(in: root).max { $0.numberOfRows < $1.numberOfRows }?.enclosingScrollView
    }

    private static func tables(in view: NSView) -> [NSTableView] {
        ((view as? NSTableView).map { [$0] } ?? []) + view.subviews.flatMap(tables)
    }

    /// The long demo's rounds again and again: a request, a tool and a report with a list, a table and code.
    private static func conversation(_ count: Int) -> [ChatEntry] {
        let rounds = DemoContent.longHistory.chats["t1"]?.entries ?? []
        return (0..<count).map { n in
            var entry = rounds[n % rounds.count]
            entry.id = "long\(n)"
            return entry
        }
    }

    /// The processor time of the main thread since the last lap.
    private struct CPU {
        private var last = CPU.now

        private static var now: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

        mutating func lap() -> Double {
            let now = Self.now
            defer { last = now }
            return now - last
        }
    }
}
#endif
