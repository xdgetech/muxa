import Testing
@testable import MuxaTransport

@Suite struct ThisMacTests {
    @Test func aRunningDaemonIsUsedWhoeverStartedIt() {
        #expect(ThisMac.state(socket: true, helpers: false, service: .notRegistered, terminalAgent: true) == .running)
        #expect(ThisMac.state(socket: true, helpers: true, service: .requiresApproval, terminalAgent: false) == .running)
    }

    @Test func withoutHelpersThereIsNothingToSetUp() {
        #expect(ThisMac.state(socket: false, helpers: false, service: .notRegistered, terminalAgent: false) == .noHelpers)
    }

    @Test func setUpReplacesTheTerminalsAgent() {
        #expect(ThisMac.state(socket: false, helpers: true, service: .notRegistered, terminalAgent: false)
            == .notSetUp(fromTerminal: false))
        #expect(ThisMac.state(socket: false, helpers: true, service: .notFound, terminalAgent: true)
            == .notSetUp(fromTerminal: true))
    }

    @Test func aRegisteredAgentNeedsLoginItemsOrAnswers() {
        #expect(ThisMac.state(socket: false, helpers: true, service: .requiresApproval, terminalAgent: false) == .needsApproval)
        #expect(ThisMac.state(socket: false, helpers: true, service: .enabled, terminalAgent: true) == .notAnswering)
    }
}
