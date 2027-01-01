import Foundation
import HandoffKit
import Observation

/// This Mac's own equalizer, for headphones without one. Switched on per device.
@MainActor
@Observable
final class MacEqualizerModel {
    struct Preset: Identifiable {
        let name: LocalizedStringResource
        let gains: [Int]
        var id: String { name.key }
    }

    static let bandNames = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
    static let range = -12...12
    static let presets: [Preset] = [
        Preset(name: "Bass boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        Preset(name: "Treble boost", gains: [0, 0, 0, 0, 0, 0, 1, 3, 5, 6]),
        Preset(name: "Loudness", gains: [5, 4, 2, 0, -1, -1, 0, 2, 4, 5]),
        Preset(name: "Voice", gains: [-3, -2, -1, 1, 3, 4, 4, 2, 0, -1]),
    ]

    static var isSupported: Bool {
        if #available(macOS 14.2, *) { true } else { false }
    }

    private struct Entry: Codable {
        var isEnabled = false
        var gains = [Int](repeating: 0, count: 10)
    }

    private static let key = "macEqualizer"

    /// Whether audio goes through the equalizer right now.
    private(set) var isRunning = false
    private(set) var hasFailed = false
    private var entries: [String: Entry]
    private var address: String?
    private var engine: AnyObject?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries =
            defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    /// Whether the current headphones can use it.
    var isAvailable: Bool {
        Self.isSupported && address != nil
    }

    var isEnabled: Bool {
        entry.isEnabled
    }

    var gains: [Int] {
        entry.gains
    }

    private var entry: Entry {
        address.flatMap { entries[$0] } ?? Entry()
    }

    /// Picks up the headphones' saved settings.
    func attach(address: String) {
        self.address = address
        update()
    }

    func setEnabled(_ enabled: Bool) {
        change { $0.isEnabled = enabled }
    }

    func setGain(_ value: Int, band: Int) {
        change { $0.gains[band] = value }
    }

    func apply(_ gains: [Int]) {
        change { $0.gains = gains }
    }

    private func change(_ body: (inout Entry) -> Void) {
        guard let address else { return }
        var entry = entries[address] ?? Entry()
        body(&entry)
        entries[address] = entry
        defaults.set(try? JSONEncoder().encode(entries), forKey: Self.key)
        update()
    }

    private func update() {
        guard #available(macOS 14.2, *), let address else { return }
        guard entry.isEnabled else {
            (engine as? MacEqualizer)?.unfollow()
            engine = nil
            isRunning = false
            hasFailed = false
            return
        }
        let equalizer = engine as? MacEqualizer ?? MacEqualizer(headsetAddress: address)
        for (band, gain) in entry.gains.enumerated() {
            equalizer.setGain(Float(gain), band: band)
        }
        if engine == nil {
            engine = equalizer
            equalizer.onChange = { [weak self, weak equalizer] in
                self?.isRunning = equalizer?.isRunning ?? false
                self?.hasFailed = equalizer?.failure != nil
            }
            equalizer.follow()
        }
    }
}
