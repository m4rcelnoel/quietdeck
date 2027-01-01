import QuietDeckCore
import Testing
import TransportInterface

@testable import BoseDriver

/// Answers like the simulated headset, after a delay like a real round trip, so a refresh
/// and a command can overlap.
private actor DelayedTransport: ByteTransport {
    nonisolated let incoming: AsyncStream<[UInt8]>
    nonisolated let lifecycle: AsyncStream<TransportEvent>
    private let incomingContinuation: AsyncStream<[UInt8]>.Continuation
    private let lifecycleContinuation: AsyncStream<TransportEvent>.Continuation
    private let headset: SimulatedHeadset
    private let latency: Duration

    init(headset: SimulatedHeadset, latency: Duration = .milliseconds(20)) {
        self.headset = headset
        self.latency = latency
        (incoming, incomingContinuation) = AsyncStream.makeStream(of: [UInt8].self)
        (lifecycle, lifecycleContinuation) = AsyncStream.makeStream(of: TransportEvent.self)
    }

    func open() async throws { lifecycleContinuation.yield(.opened) }
    func close() async { lifecycleContinuation.yield(.closed) }
    func reopen() async {}

    func send(_ bytes: [UInt8]) async throws {
        let replies = headset.respond(to: bytes)
        let latency = latency
        let continuation = incomingContinuation
        Task {
            try? await Task.sleep(for: latency)
            for reply in replies { continuation.yield(reply) }
        }
    }

    func deliver(_ bytes: [UInt8]) { incomingContinuation.yield(bytes) }
}

private let device = DiscoveredDevice(name: "Bose QC Ultra 2 HP", address: "00")

@Suite(.timeLimit(.minutes(1))) struct RefreshOverlapTests {
    /// The panel refreshes when it opens, and the user often picks a mode right away.
    @MainActor
    @Test func aRefreshThatOverlapsACommandDoesNotUndoIt() async throws {
        let headset = SimulatedHeadset()
        let driver = BoseHeadphoneDriver(device: device, transport: DelayedTransport(headset: headset))
        let controller = DeviceController(
            driver: driver,
            schedulerConfiguration: .init(sliderDelay: .milliseconds(1), discreteDelay: .milliseconds(1)),
            refreshInterval: .seconds(600)
        )
        await controller.connect()
        #expect(controller.state.mode == .preset("quiet"))

        let refresh = Task { await controller.refresh() }
        try await Task.sleep(for: .milliseconds(50))
        controller.selectMode("aware")
        await refresh.value
        try await Task.sleep(for: .milliseconds(300))

        #expect(headset.state.withLock { $0.mode } == 1)
        #expect(controller.state.mode == .preset("aware"))

        // The next refresh, with nothing overlapping, still reads the device.
        headset.state.withLock { $0.mode = 3 }
        await controller.refresh()
        #expect(controller.state.mode == .preset("cinema"))
    }

    /// The driver keeps its own copy of the state and sends it with every report.
    @Test func theDriverKeepsACommandsResultAfterAnOverlappingRefresh() async throws {
        let headset = SimulatedHeadset()
        let transport = DelayedTransport(headset: headset)
        let driver = BoseHeadphoneDriver(device: device, transport: transport)
        try await driver.connect()
        // As after connecting: name and firmware are known, so a refresh reads the mode early.
        _ = try await driver.refreshState()

        let refresh = Task { try await driver.refreshState() }
        try await Task.sleep(for: .milliseconds(50))
        try await driver.perform(.setMode("aware"))
        _ = try await refresh.value

        var events = driver.events.makeAsyncIterator()
        // A battery report the device sends by itself carries the driver's whole state.
        await transport.deliver([2, 2, 3, 1, 50])
        while let event = await events.next() {
            if case .stateChanged(let state) = event, state.battery?.percent == 50 {
                #expect(state.mode == .preset("aware"))
                break
            }
        }
    }
}
