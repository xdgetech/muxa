import Testing

@testable import MuxaSession

struct MessageLinesTests {
    private func numbered(_ n: Int) -> String { (1...n).map(String.init).joined(separator: "\n") }

    @Test func aFieldIsAsHighAsItsTextWithinItsLines() {
        #expect(MessageLines.sizing("", lines: 1...6) == " ")
        #expect(MessageLines.sizing("a\nb", lines: 1...6) == "a\nb")
        #expect(MessageLines.sizing("a\n", lines: 1...6) == "a\n ", "the empty last line counts")
        #expect(MessageLines.sizing("a", lines: 2...8) == "a\n ")
    }

    @Test func aLongTextIsMeasuredByItsFirstLinesOnly() {
        #expect(MessageLines.sizing(numbered(400), lines: 1...6) == numbered(6))
        #expect(MessageLines.sizing(String(repeating: "x", count: 100_000), lines: 1...6).count == 6 * MessageLines.longestLine)
    }

    @Test func aLongTextFoldsToItsFirstLines() {
        #expect(MessageLines.fold(numbered(40), over: 40, to: 20) == nil)
        #expect(MessageLines.fold(numbered(41), over: 40, to: 20) == numbered(20))
        #expect(MessageLines.fold(String(repeating: "x", count: 4001), over: 40, to: 20)?.count == 2000)
    }

    @Test func emptyLinesDoNotCountInAFold() {
        let spaced = (1...30).map(String.init).joined(separator: "\n\n")
        #expect(MessageLines.fold(spaced, over: 30, to: 30) == nil)
    }
}
