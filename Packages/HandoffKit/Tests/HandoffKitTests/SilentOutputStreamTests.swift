import Testing

@testable import HandoffKit

@MainActor
@Suite struct SilentOutputStreamTests {
    @Test func stoppingWithoutStartingIsHarmless() {
        SilentOutputStream().stop()
    }

    /// Otherwise the silence would play on with nobody left to stop it.
    @Test func stoppingDuringAReconnectKeepsItSilent() async {
        let (reconnecting, entered) = AsyncStream.makeStream(of: Void.self)
        let (released, release) = AsyncStream.makeStream(of: Void.self)
        let stream = SilentOutputStream(headsetAddress: "00-00-00-00-00-00") {
            entered.finish()
            for await _ in released {}
        }
        let start = Task { await stream.start() }
        for await _ in reconnecting {}
        stream.stop()
        release.finish()
        await start.value
        #expect(!stream.isPlaying)
    }

    @Test func findsTheHeadsetsOutputByItsAddress() {
        #expect(SilentOutputStream.outputUID(forHeadset: "78-2b-64-35-f4-55") == "78-2B-64-35-F4-55:output")
        #expect(SilentOutputStream.outputUID(forHeadset: "78:2B:64:35:F4:55") == "78-2B-64-35-F4-55:output")
    }
}
