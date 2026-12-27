import Testing

@testable import MuxaV2

struct HistoryFoldTests {
    @Test func theFirstAndTheNewestEntriesStay() {
        #expect(HistoryFold.hidden(of: 0) == nil)
        #expect(HistoryFold.hidden(of: 7) == nil)
        #expect(HistoryFold.hidden(of: 8) == 1..<3)
        #expect(HistoryFold.hidden(of: 200) == 1..<195)
    }

    @Test func aClickShowsTheNewestOfTheHiddenEntries() {
        #expect(HistoryFold.next(of: 1..<195) == 175..<195)
        #expect(HistoryFold.next(of: 1..<21) == 1..<21)
        // Not one entry alone behind another click.
        #expect(HistoryFold.next(of: 1..<22) == 1..<22)
        #expect(HistoryFold.next(of: 1..<23) == 3..<23)
    }
}
