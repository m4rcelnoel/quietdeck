import QuietDeckCore
import QuietDeckTesting
import Testing
import TransportInterface

@testable import BoseDriver

/// Renamed by its owner, so only the product ID identifies it.
private let device = DiscoveredDevice(name: "Der Doktor", address: "00", vendorID: 0x009E, productID: 0x4020)

private func connected() async throws -> (BoseHeadphoneDriver, SimulatedHeadset, MockTransport) {
    let headset = SimulatedHeadset()
    headset.state.withLock { $0.noiseReduction = 1 }
    let transport = MockTransport { headset.respond(to: $0) }
    let driver = BoseHeadphoneDriver(device: device, transport: transport)
    try await driver.connect()
    return (driver, headset, transport)
}

@Suite(.timeLimit(.minutes(1))) struct QC35DriverTests {
    @Test func matchesByProductOrFactoryName() {
        #expect(BoseHeadphoneDriver.match(device) == .vendorAndProduct)
        #expect(BoseHeadphoneDriver.match(DiscoveredDevice(name: "Bose QC35 II", address: "0")) == .name)
        #expect(BoseDevices.channel(for: device) == 8)
        #expect(BoseDevices.channel(for: DiscoveredDevice(name: "Bose QC Ultra 2 HP", address: "0")) == 2)
    }

    @Test func refreshReadsOnlyWhatTheDeviceHas() async throws {
        let (driver, _, transport) = try await connected()
        let state = try await driver.refreshState()
        #expect(state.mode == .preset("high"))
        #expect(state.battery?.percent == 60)
        #expect(state.name == "Der Doktor")
        #expect(state.firmwareVersion == "4.8.1")
        #expect(state.sources?.active?.name == "This Mac")
        #expect(state.equalizer == nil)
        let blocks = await transport.sent.map { Array($0.prefix(2)) }
        #expect(!blocks.contains([1, 7]))
        #expect(!blocks.contains { $0[0] == 31 })
    }

    @Test func modeChangeWritesNoiseReduction() async throws {
        let (driver, headset, _) = try await connected()
        try await driver.perform(.setMode("low"))
        #expect(headset.state.withLock { $0.noiseReduction } == 3)
        #expect(try await driver.refreshState().mode == .preset("low"))
        try await driver.perform(.setMode("off"))
        #expect(headset.state.withLock { $0.noiseReduction } == 0)
    }

    @Test func offersOnlyVerifiedCapabilities() async throws {
        let (driver, _, _) = try await connected()
        let capabilities = await driver.capabilities
        #expect(capabilities.listeningModes?.modes.map(\.id) == ["high", "low", "off"])
        #expect(capabilities.equalizer == nil)
        #expect(capabilities.noiseControl == nil)
        #expect(capabilities.multipoint == nil)
        #expect(capabilities.audioSources?.canConnect == true)
        #expect(capabilities.audioSources?.canSwitch == false)
        await #expect(throws: DriverError.unsupported) {
            try await driver.perform(.setEqualizerBand(id: 0, value: 1))
        }
    }

    @Test func modeCodecRoundTrips() {
        for mode in BoseStateCodec.noiseReductionModes {
            let value = BoseStateCodec.noiseReductionValue(for: mode.id)!
            #expect(BoseStateCodec.noiseReductionMode([value, 0x0B]) == .preset(mode.id))
        }
        #expect(BoseStateCodec.noiseReductionMode([2, 0x0B]) == .custom)
    }
}
