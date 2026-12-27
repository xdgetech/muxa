import Testing

@testable import MuxaSession

struct TerminalMouseTests {
    private func mouse(_ output: String...) -> TerminalMouse {
        var m = TerminalMouse()
        for o in output { m.feed(Array(o.utf8)) }
        return m
    }

    /// Claude Code fullscreen's start (docs/findings/terminal-modes.md).
    @Test func aFullScreenAgentGetsSGRWheelPresses() {
        let m = mouse("\u{1b}[?1049h\u{1b}[?1000h\u{1b}[?1002h\u{1b}[?1003h\u{1b}[?1006h● Ready")
        #expect(m.reports && m.sgr)
        #expect(m.wheel(up: true, count: 2, col: 4, row: 9) == Array("\u{1b}[<64;5;10M\u{1b}[<64;5;10M".utf8))
        #expect(m.wheel(up: false, count: 1, col: 0, row: 0) == Array("\u{1b}[<65;1;1M".utf8))
    }

    @Test func aProgramThatLeavesTheMouseGetsNothing() {
        #expect(mouse("\u{1b}[?1049hvim").wheel(up: true, count: 3, col: 0, row: 0).isEmpty)
        #expect(mouse("\u{1b}[?1000h\u{1b}[?1006h", "\u{1b}[?1000l").wheel(up: true, count: 1, col: 0, row: 0).isEmpty)
    }

    /// A first paint resets the modes before the program's own come back.
    @Test func aResetTurnsReportsOff() {
        #expect(!mouse("\u{1b}[?1000;1006h", "\u{1b}c").reports)
        #expect(!mouse("\u{1b}[?1000;1006h", "\u{1b}[?9l\u{1b}[?1000l\u{1b}[?1006l").reports)
        #expect(mouse("\u{1b}c", "\u{1b}[?1000;1006h").sgr)
    }

    /// herdr-core's first paint turns the mode off, then on when the program set it.
    @Test func aProgramAsksForMarkedPastes() {
        let codex = mouse("\u{1b}[?2004l\u{1b}[?2004hcodex")
        #expect(codex.bracketsPaste && !codex.reports)
        #expect(!mouse("\u{1b}[?2004h", "\u{1b}[?2004l").bracketsPaste)
        #expect(!mouse("vim").bracketsPaste)
    }

    @Test func aSequenceSplitAcrossOutputCounts() {
        let m = mouse("text \u{1b}[?10", "00;10", "06h more")
        #expect(m.reports && m.sgr)
    }

    @Test func otherSequencesDoNotCount() {
        let m = mouse("\u{1b}]7501;state=working:app=claude-code\u{1b}\\", "\u{1b}[1000h\u{1b}[38;5;1000h", "\u{1b}[?25h")
        #expect(!m.reports)
    }

    @Test func withoutSGRTheWheelUsesTheX10Bytes() {
        let m = mouse("\u{1b}[?1000h")
        #expect(m.wheel(up: true, count: 1, col: 0, row: 2) == [0x1b, 0x5b, 0x4d, 96, 33, 35])
        #expect(m.wheel(up: false, count: 1, col: 400, row: 0) == [0x1b, 0x5b, 0x4d, 97, 255, 33])
    }

    @Test func aDragSendsOneLinePerCellAndKeepsTheRest() {
        var drag = WheelDrag()
        #expect(drag.lines(travel: 10, cellHeight: 16) == 0)
        #expect(drag.lines(travel: 10, cellHeight: 16) == 1)
        #expect(drag.lines(travel: -20, cellHeight: 16) == -1)
        #expect(drag.lines(travel: 1000, cellHeight: 16) == WheelDrag.maxPresses)
        drag.reset()
        #expect(drag.lines(travel: 8, cellHeight: 0) == 0)
    }
}
