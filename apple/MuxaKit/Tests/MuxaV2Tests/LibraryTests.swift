import Foundation
import Testing

@testable import MuxaV2

/// The Library (ADR 0112) and the Codex fallback (ADR 0113, ADR 0114) on the
/// wire, in the demo and against the real server.
struct LibraryTests {
    func wire(_ op: SettingsOp) throws -> String {
        String(decoding: try Coding.plainEncoder.encode(op), as: UTF8.self)
    }

    @Test func theLibraryOpsKeepAnAbsentFieldAndNullClearsIt() throws {
        let cases: [(SettingsOp, String)] = [
            (.libraryUpdate(), #"{"op":"library-update"}"#),
            (.libraryUpdate(path: .clear, remoteSync: true), #"{"op":"library-update","path":null,"remote_sync":true}"#),
            (.libraryUpdate(path: .set("~/lib"), create: true), #"{"create":true,"op":"library-update","path":"~\/lib"}"#),
            (.libraryInstructionsSet(text: "Be brief.\n"), #"{"op":"library-instructions-set","text":"Be brief.\n"}"#),
            (.libraryInstructionsSet(workspace: "app", text: ""), #"{"op":"library-instructions-set","text":"","workspace":"app"}"#),
            (.libraryImport(subscription: "claude-work"), #"{"op":"library-import","subscription":"claude-work"}"#),
            (.librarySync, #"{"op":"library-sync"}"#),
            (.workspaceUpdate(workspace: "w", library: .set("home"), sharedMemory: false, fallback: .set("codex")),
             #"{"fallback":"codex","library":"home","op":"workspace-update","shared_memory":false,"workspace":"w"}"#),
            (.workspaceUpdate(workspace: "w", library: .clear, fallback: .clear, fallbackCommand: .clear),
             #"{"fallback":null,"fallback_command":null,"library":null,"op":"workspace-update","workspace":"w"}"#),
        ]
        for (op, json) in cases {
            #expect(try wire(op) == json, "\(op)")
            #expect(try Coding.plainDecoder.decode(SettingsOp.self, from: Data(json.utf8)) == op)
        }
    }

    @Test func anInstructionsOpNeverPrintsItsText() {
        let op = SettingsOp.libraryInstructionsSet(workspace: "app", text: "private notes")
        #expect(!"\(op)".contains("private"))
        #expect("\(op)".contains("13 bytes"))
    }

    @Test func theViewCarriesTheLibrary() throws {
        let wire = #"""
            {"revision":"1","library":{"path":"~/lib","exists":true,"remote_sync":true,"remote":"git@host:me/lib.git",
             "last_sync":1764000000,"ahead":2,"behind":1,"problems":["sync stopped"],"instructions":"Be brief.",
             "skills":[{"name":"spec-qa","description":"QA","codex":"linked"},
                       {"name":"notes","description":"","workspace":"app","codex":"index"}],
             "workspaces":[{"workspace":"app","instructions":null,"memory_files":3,"memory_bytes":900,"memory_lines":210}]}}
            """#
        let lib = try #require(try Coding.plainDecoder.decode(Settings.self, from: Data(wire.utf8)).library)
        #expect(lib.path == "~/lib" && lib.exists && lib.remoteSync && lib.remote == "git@host:me/lib.git")
        #expect(lib.lastSync == Date(timeIntervalSince1970: 1_764_000_000))
        #expect(lib.ahead == 2 && lib.behind == 1 && lib.problems == ["sync stopped"])
        #expect(lib.skills == [LibrarySkill(name: "spec-qa", description: "QA"),
                               LibrarySkill(name: "notes", workspace: "app", codex: "index")])
        #expect(lib.workspace("app") == LibraryWorkspace(workspace: "app", instructions: nil, memoryFiles: 3,
                                                         memoryBytes: 900, memoryLines: 210))
        let again = try Coding.plainDecoder.decode(SettingsLibrary.self, from: try Coding.plainEncoder.encode(lib))
        #expect(again == lib)
    }

    @Test func anOlderServerSendsNoLibraryOrFallback() throws {
        let wire = #"{"revision":"1","workspaces":[{"name":"w","root":"~/w","agent":{"command":"claude","env":[]}}]}"#
        let s = try Coding.plainDecoder.decode(Settings.self, from: Data(wire.utf8))
        #expect(s.library == nil)
        let w = try #require(s.workspaces.first)
        #expect(w.sharedMemory && w.library == nil && w.botsOnCodex == nil && w.libraryFolder == "w")
        #expect(w.agent.fallback == nil && w.agent.fallbackCommand == nil && !w.agent.fallsBackToCodex)
    }

    @Test func aWorkspaceCarriesItsLibraryFallbackAndBots() throws {
        let wire = #"""
            {"name":"w","root":"~/w","library":"home","shared_memory":false,
             "agent":{"command":"claude","env":[],"fallback":"codex","fallback_command":"codex --full-auto"},
             "bots_on_codex":{"runs":false,"why":"its Workspace loads claude.ai connectors","not_applied":["WebFetch: no"]}}
            """#
        let w = try Coding.plainDecoder.decode(SettingsWorkspace.self, from: Data(wire.utf8))
        #expect(w.libraryFolder == "home" && !w.sharedMemory)
        #expect(w.agent.fallsBackToCodex && w.agent.fallbackCommand == "codex --full-auto")
        #expect(w.botsOnCodex == BotsOnCodex(runs: false, why: "its Workspace loads claude.ai connectors",
                                             notApplied: ["WebFetch: no"]))
    }

    @Test func startTaskSendsTheAgentOnlyWhenChosen() throws {
        func fields(_ r: V2Request) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: try r.json(id: 1)) as? [String: Any])
        }
        #expect(try fields(.startTask(workspace: "w", title: "T", agent: "claude-code"))["agent"] as? String == "claude-code")
        #expect(try fields(.startTask(workspace: "w", title: "T"))["agent"] == nil)
    }

    @Test func aTerminalSaysItsAgentAndWhyItFellBack() {
        let t = Terminal(id: "t", name: nil, live: true, status: nil,
                         labels: ["muxa.agent": "codex", "muxa.fallback": "1764000000"], cols: 80, rows: 24)
        #expect(t.agentProgram == "codex")
        #expect(t.fallbackUntil == Date(timeIntervalSince1970: 1_764_000_000))
    }

    // MARK: The fallback rule

    static let now = Date(timeIntervalSince1970: 1_764_000_000)
    static let subs = [
        SubscriptionSpec(name: "a", agent: "claude-code", home: "~/.a"),
        SubscriptionSpec(name: "b", agent: "claude-code", home: "~/.b"),
        SubscriptionSpec(name: "gpt", agent: "codex", home: "~/.codex"),
    ]

    static func usage(_ name: String, _ percent: UInt32, resetsIn hours: Double) -> SubscriptionUsage {
        SubscriptionUsage(name: name, agent: name == "gpt" ? "codex" : "claude-code", windows: [
            UsageWindow(minutes: 300, usedPercent: percent, resetsAt: now.addingTimeInterval(hours * 3600)),
        ])
    }

    @Test func aTaskFallsBackOnlyWhileEveryClaudeLoginIsFullAndCodexHasRoom() {
        func pick(_ usage: [SubscriptionUsage], names: [String] = ["a", "b", "gpt"]) -> AgentFallback.Pick? {
            AgentFallback.pick(names: names, subscriptions: Self.subs, usage: usage, target: .codex, now: Self.now)
        }
        let full = [Self.usage("a", 97, resetsIn: 2), Self.usage("b", 95, resetsIn: 1), Self.usage("gpt", 12, resetsIn: 3)]
        #expect(pick(full) == AgentFallback.Pick(login: "gpt", target: .codex, primaryFullUntil: Self.now.addingTimeInterval(3600)))
        #expect(pick([full[0], Self.usage("b", 94, resetsIn: 1), full[2]]) == nil, "b has room")
        #expect(pick([full[0], full[2]]) == nil, "b has no data, which never counts as full")
        #expect(pick([full[0], full[1], Self.usage("gpt", 96, resetsIn: 3)]) == nil, "Codex is full too")
        #expect(pick(Array(full.prefix(2))) != nil, "a Codex login with no data has room")
        #expect(pick(full, names: ["a", "b"]) == nil, "no Codex login in the list")
        #expect(pick([Self.usage("a", 99, resetsIn: -1), full[1], full[2]]) == nil, "a's window has reset")
    }

    @Test func codexFallsBackToTheFirstEligibleClaudeLogin() {
        let usage = [Self.usage("a", 97, resetsIn: 2), Self.usage("b", 20, resetsIn: 1), Self.usage("gpt", 95, resetsIn: 3)]
        let names = ["a", "b", "gpt"]
        let expected = AgentFallback.Pick(login: "b", target: .claude, primaryFullUntil: Self.now.addingTimeInterval(10800))
        #expect(AgentFallback.pick(names: names, subscriptions: Self.subs, usage: usage, target: .claude, now: Self.now) == expected)
        #expect(AgentFallback.pick(names: names, subscriptions: Self.subs, usage: usage, target: .claude,
                                   switchSubscriptions: false, now: Self.now) == nil)
    }

    // MARK: The demo host

    @Test(.timeLimit(.minutes(1)))
    func theDemoAppliesTheLibraryOps() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let before = try await c.settings()
        let lib = try #require(before.library)
        #expect(lib.exists && lib.skills.contains { $0.name == "spec-qa" && $0.workspace == nil })
        #expect(lib.workspace("Personal") != nil)
        let after = try await c.settingsUpdate(revision: before.revision, ops: [
            .libraryInstructionsSet(text: "Answer in English.\n"),
            .libraryInstructionsSet(workspace: "app", text: "Use make.\n"),
            .libraryUpdate(remoteSync: false),
            .libraryImport(subscription: "claude-spare"),
            .librarySync,
        ])
        let now = try #require(after.library)
        #expect(now.instructions == "Answer in English.\n" && now.workspace("app")?.instructions == "Use make.\n")
        #expect(!now.remoteSync && now.ahead == 0 && now.problems.isEmpty && now.lastSync != nil)
        await #expect(throws: V2Error.self) {
            _ = try await c.settingsUpdate(revision: after.revision, ops: [.libraryImport(subscription: "nope")])
        }
        let tooLong = String(repeating: "x", count: SettingsLibrary.instructionsLimit + 1)
        await #expect(throws: V2Error.self) {
            _ = try await c.settingsUpdate(revision: after.revision, ops: [.libraryInstructionsSet(text: tooLong)])
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theDemoCreatesAMissingLibraryFirst() async throws {
        var content = DemoContent.standard
        content.settings.library = SettingsLibrary()
        let c = try await V2Client.open(DemoChannel(content: content), name: "test")
        await #expect(throws: V2Error.self) {
            _ = try await c.settingsUpdate(revision: "1", ops: [.libraryInstructionsSet(text: "x")])
        }
        let made = try await c.settingsUpdate(revision: "1", ops: [
            .libraryUpdate(create: true), .libraryInstructionsSet(text: "x"),
        ])
        #expect(made.library?.exists == true && made.library?.instructions == "x")
    }

    @Test(.timeLimit(.minutes(1)))
    func theDemoTurnsAWorkspacesFallbackOnOnlyWithACodexLogin() async throws {
        let c = try await V2Client.open(DemoChannel(), name: "test")
        let before = try await c.settings()
        #expect(before.workspaces[1].agent.fallsBackToCodex)
        await #expect(throws: V2Error.self) {
            _ = try await c.settingsUpdate(revision: before.revision,
                                           ops: [.workspaceUpdate(workspace: "app", fallback: .set("codex"))])
        }
        let after = try await c.settingsUpdate(revision: before.revision, ops: [
            .workspaceUpdate(workspace: "Personal", sharedMemory: false, fallback: .clear, fallbackCommand: .set("codex")),
        ])
        let personal = after.workspaces[1]
        #expect(!personal.sharedMemory && personal.agent.fallback == nil && personal.agent.fallbackCommand == "codex")
    }

    @Test(.timeLimit(.minutes(1)))
    func theDemoStartsOnCodexWhileClaudeIsFullUnlessAskedNotTo() async throws {
        var content = DemoContent.standard
        let reset = Date().addingTimeInterval(3600)
        content.subscriptions = [
            SubscriptionUsage(name: "claude-personal", agent: "claude-code", windows: [UsageWindow(minutes: 300, usedPercent: 99, resetsAt: reset)]),
            SubscriptionUsage(name: "claude-spare", agent: "claude-code", windows: [UsageWindow(minutes: 300, usedPercent: 96, resetsAt: reset)]),
            SubscriptionUsage(name: "chatgpt", agent: "codex"),
        ]
        let c = try await V2Client.open(DemoChannel(content: content), name: "test")
        let (codex, _) = try await c.startTask(workspace: "Personal", title: "On Codex")
        #expect(codex.agentProgram == "codex" && codex.status?.app == "codex")
        #expect(codex.fallbackUntil.map { Int($0.timeIntervalSince1970) } == Int(reset.timeIntervalSince1970))
        let (claude, _) = try await c.startTask(workspace: "Personal", title: "On Claude", agent: "claude-code")
        #expect(claude.agentProgram == "claude-code" && claude.fallbackUntil == nil)
        let (chrome, _) = try await c.startTask(workspace: "Personal", title: "In Chrome", chrome: true)
        #expect(chrome.agentProgram == "claude-code")
        await #expect(throws: V2Error.self) {
            _ = try await c.startTask(workspace: "Personal", title: "Bad", agent: "aider")
        }
    }

    /// ADR 0135: the Task's agent, else its Thread's, else the Workspace's.
    @Test(.timeLimit(.minutes(1)))
    func theDemoStartsATaskOnThePickedAgentAndItsThreadKeepsIt() async throws {
        let c = try await V2Client.open(DemoChannel(content: .standard), name: "test")
        let (one, _) = try await c.startTask(workspace: "Personal", title: "One", agent: "codex")
        #expect(one.agentProgram == "codex" && one.fallbackUntil == nil)
        let thread = try #require(try await c.threads().first)
        #expect(thread.agent == "codex")
        let (two, _) = try await c.startTask(workspace: "Personal", title: "Two", thread: thread.id)
        #expect(two.agentProgram == "codex")
        let (three, _) = try await c.startTask(workspace: "Personal", title: "Three", agent: "claude-code", thread: thread.id)
        #expect(three.agentProgram == "claude-code")
        await #expect(throws: V2Error.self) {
            _ = try await c.startTask(workspace: "Personal", title: "Chrome", chrome: true, agent: "codex")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func theDemoSaysWhyAnAgentCannotBePicked() async throws {
        let c = try await V2Client.open(DemoChannel(content: .second), name: "test")
        let app = try #require(try await c.workspaces().first)
        #expect(app.agents.first == WorkspaceAgent(agent: "claude-code"))
        let why = try #require(app.agents.last?.why)
        #expect(why.contains("Codex is not installed"))
        await #expect(throws: V2Error.refused(code: "bad-request", message: why)) {
            _ = try await c.startTask(workspace: "app", title: "Bad", agent: "codex")
        }
    }

    @Test
    func aWorkspaceOfAnOlderHostListsNoAgents() throws {
        let old = Data(#"{"name":"w","root":"/w","repos":[],"connections":[]}"#.utf8)
        #expect(try JSONDecoder().decode(Workspace.self, from: old).agents.isEmpty)
        let new = Data(#"{"name":"w","root":"/w","repos":[],"connections":[],"agents":[{"agent":"next","why":"x"}]}"#.utf8)
        let agents = try JSONDecoder().decode(Workspace.self, from: new).agents
        #expect(agents == [WorkspaceAgent(agent: "next", why: "x")] && agents[0].kind == nil)
    }

    // MARK: The real server

    #if os(macOS)
    @Test(.enabled(if: ServerTests.program != nil), .timeLimit(.minutes(1)))
    func theServerShowsAndEditsTheLibrary() async throws {
        let server = try ServerTests.Server()
        let c = try await server.connect()
        let before = try await c.settings()
        let lib = try #require(before.library)
        #expect(lib.exists && lib.skills.map(\.name) == ["spec-qa"] && lib.workspace("Personal")?.memoryLines == 4)
        let after = try await c.settingsUpdate(revision: before.revision, ops: [
            .libraryInstructionsSet(workspace: "Personal", text: "Short answers.\n"),
            .workspaceUpdate(workspace: "Personal", library: .set("home"), sharedMemory: false, fallback: .set("codex")),
            .librarySync,
        ])
        #expect(after.library?.workspace("Personal")?.instructions == "Short answers.\n")
        let personal = try #require(after.workspaces.first)
        #expect(personal.library == "home" && !personal.sharedMemory && personal.agent.fallsBackToCodex)
        await c.close()
    }
    #endif
}
