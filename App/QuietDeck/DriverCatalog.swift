import BluetoothTransport
import BoseDriver
import QuietDeckCore

/// The one place that knows vendor modules. Everything else uses `HeadphoneDriver`.
enum DriverCatalog {
    static let registry = DriverRegistry(drivers: [BoseHeadphoneDriver.self])

    /// A paired device a driver recognizes. With several, one that is connected comes first.
    static func firstSupportedDevice() async -> DiscoveredDevice? {
        let supported = await BluetoothDevices.paired().filter { registry.driverType(for: discovered($0)) != nil }
        // The system's connection state can be stale, so it only decides the order.
        return (supported.first(where: \.reportedConnected) ?? supported.first).map(discovered)
    }

    static func discovered(_ paired: PairedBluetoothDevice) -> DiscoveredDevice {
        DiscoveredDevice(
            name: paired.name, address: paired.address, vendorID: paired.vendorID, productID: paired.productID
        )
    }

    static func session(for device: DiscoveredDevice) -> RFCOMMSession {
        let address = device.address
        let channel = BoseDevices.channel(for: device)
        return RFCOMMSession {
            IOBluetoothRFCOMMLink(address: address, channelID: channel)
        }
    }
}
