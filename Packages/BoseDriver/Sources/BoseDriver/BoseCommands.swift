import BMAPCodec
import QuietDeckCore

/// Function addresses, named after the protocol map in the docs.
enum BoseAddress {
    static let firmware = BMAPAddress(functionBlock: 0, function: 5)
    static let productName = BMAPAddress(functionBlock: 1, function: 2)
    static let equalizer = BMAPAddress(functionBlock: 1, function: 7)
    static let multipoint = BMAPAddress(functionBlock: 1, function: 10)
    /// Noise reduction on the QC35, which has no block 31.
    static let noiseReduction = BMAPAddress(functionBlock: 1, function: 6)
    static let batteryLevel = BMAPAddress(functionBlock: 2, function: 2)
    static let connectDevice = BMAPAddress(functionBlock: 4, function: 1)
    static let pairedDevices = BMAPAddress(functionBlock: 4, function: 4)
    static let deviceInfo = BMAPAddress(functionBlock: 4, function: 5)
    static let activeSource = BMAPAddress(functionBlock: 5, function: 1)
    static let audioControl = BMAPAddress(functionBlock: 5, function: 3)
    static let currentMode = BMAPAddress(functionBlock: 31, function: 3)
    static let audioSettings = BMAPAddress(functionBlock: 31, function: 10)
}

/// Device facts that aren't discovered at runtime.
public enum BoseDevices {
    /// Channel 2 carries BMAP. Other channels can advertise the same UUID but refuse it.
    public static let qcUltra2Channel: UInt8 = 2
    public static let qcUltra2ProductID: UInt16 = 0x4082
    /// The QC35 and QC35 II carry BMAP on channel 8.
    public static let qc35Channel: UInt8 = 8
    /// QC35, QC35 II.
    public static let qc35ProductIDs: Set<UInt16> = [0x400C, 0x4020]

    /// The RFCOMM channel that carries BMAP for this device.
    public static func channel(for device: DiscoveredDevice) -> UInt8 {
        BoseModel(device) == .qc35 ? qc35Channel : qcUltra2Channel
    }
}

/// The supported models. They share the protocol but not every function.
enum BoseModel: Sendable, Equatable {
    case qcUltra2
    case qc35

    init?(_ device: DiscoveredDevice) {
        guard let model = device.productID.flatMap(BoseModel.init(productID:)) ?? BoseModel(name: device.name) else {
            return nil
        }
        self = model
    }

    init?(productID: UInt16) {
        if productID == BoseDevices.qcUltra2ProductID {
            self = .qcUltra2
        } else if BoseDevices.qc35ProductIDs.contains(productID) {
            self = .qc35
        } else {
            return nil
        }
    }

    /// The factory names. A renamed device is only found by its product ID.
    init?(name: String) {
        if name.hasPrefix("Bose QC Ultra 2") {
            self = .qcUltra2
        } else if name.hasPrefix("Bose QC35") || name.hasPrefix("Bose QuietComfort 35") {
            self = .qc35
        } else {
            return nil
        }
    }
}

extension BMAPClient {
    /// Reads the battery level in percent.
    public func readBatteryPercent() async throws -> Int {
        let request = try BMAPFrame(address: BoseAddress.batteryLevel, operator: .get)
        let response = try await transact(request)
        guard let percent = BoseStateCodec.batteryPercent(response.payload) else {
            throw DriverError.malformedResponse
        }
        return percent
    }
}
