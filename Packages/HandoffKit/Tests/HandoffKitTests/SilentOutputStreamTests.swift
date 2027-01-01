import Testing

@testable import HandoffKit

@MainActor
@Suite struct SilentOutputStreamTests {
    @Test func stoppingWithoutStartingIsHarmless() {
        SilentOutputStream().stop()
    }

    @Test func findsTheHeadsetsOutputByItsAddress() {
        #expect(SilentOutputStream.outputUID(forHeadset: "78-2b-64-35-f4-55") == "78-2B-64-35-F4-55:output")
        #expect(SilentOutputStream.outputUID(forHeadset: "78:2B:64:35:F4:55") == "78-2B-64-35-F4-55:output")
    }
}
