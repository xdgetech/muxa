import Testing

@testable import MuxaSession

struct UnsentTextTests {
    @Test func onlyWhatWentLeavesTheField() {
        #expect(UnsentText.left(of: "Fix it", after: "Fix it") == "")
        #expect(UnsentText.left(of: "Fix it\nand test", after: "Fix it") == "and test")
        #expect(UnsentText.left(of: "Another text", after: "Fix it") == "Another text", "it was rewritten meanwhile")
        #expect(UnsentText.left(of: "", after: "Fix it") == "")
    }

    @Test func aMessageThatDidNotGoComesBack() {
        #expect(UnsentText.restored("Fix it", before: "") == "Fix it")
        #expect(UnsentText.restored("Fix it", before: "and test") == "Fix it\nand test")
        #expect(UnsentText.restored("Fix it", before: "Fix it") == "Fix it", "an input method committed it again")
    }
}
