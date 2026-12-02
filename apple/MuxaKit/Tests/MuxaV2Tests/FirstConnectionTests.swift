import Foundation
import MuxaTransport
import Testing

@testable import MuxaV2

/// What a first connection needs from MuxaV2 (ADR 0109).
struct FirstConnectionTests {
    @Test func aTransportErrorBeforeTheWelcomeReachesOpenAsItself() async {
        await #expect(throws: TransportError.bridgeMissing) {
            _ = try await V2Client.open(Failing(.bridgeMissing), name: "test")
        }
        await #expect(throws: V2Error.lost("the connection closed")) {
            _ = try await V2Client.open(Failing(nil), name: "test")
        }
    }

    @Test func theDoctorsJsonIsAHostCheckAndAnythingElseIsNot() throws {
        let json = #"""
        {"checks":[{"id":"daemon","state":"fail","title":"muxa is not running","detail":"",
                    "fix":{"text":"Start it, and at every login.","command":"muxa-bridge daemon install"}}],
         "suggested_roots":[{"path":"~/Projects","repos":3}]}
        """#
        let check = try #require(HostCheck.decode(Data(json.utf8)))
        #expect(check.open.map(\.id) == ["daemon"])
        #expect(check.suggestedRoots == [SuggestedRoot(path: "~/Projects", repos: 3)])
        #expect(HostCheck.decode(Data()) == nil)
        #expect(HostCheck.decode(Data("error: unknown command doctor".utf8)) == nil)
    }
}

/// A channel that ends before any frame: with `error`, or cleanly.
private final class Failing: ByteChannel, @unchecked Sendable {
    let bytes: AsyncThrowingStream<Data, any Error>
    private let out: AsyncThrowingStream<Data, any Error>.Continuation
    private let error: TransportError?

    init(_ error: TransportError?) {
        self.error = error
        (bytes, out) = AsyncThrowingStream.makeStream()
    }

    func send(_ data: Data) async throws {
        if let error { out.finish(throwing: error) } else { out.finish() }
    }

    func close() async { out.finish() }
}
