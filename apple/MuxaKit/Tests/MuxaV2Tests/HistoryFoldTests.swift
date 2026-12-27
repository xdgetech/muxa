import Testing

@testable import MuxaV2

struct HistoryFoldTests {
    @Test func theFirstAndTheNewestEntriesStay() {
        #expect(HistoryFold.hidden(of: 0) == nil)
        #expect(HistoryFold.hidden(of: 7) == nil)
        #expect(HistoryFold.hidden(of: 8) == 1..<3)
        #expect(HistoryFold.hidden(of: 200) == 1..<195)
    }
}
