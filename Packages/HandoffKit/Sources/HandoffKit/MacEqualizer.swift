import CoreAudio
import Foundation
import os

/// Sends all of this Mac's audio through a ten-band equalizer on its way to one output.
///
/// For headphones without an equalizer of their own. A process tap takes the audio of
/// every other app and mutes the original, and a private aggregate device plays the
/// filtered result on the headphones. Nothing is installed in the system.
///
/// Use it from the main thread.
@available(macOS 14.2, *)
public final class MacEqualizer: @unchecked Sendable {
    public static let frequencies = EqualizerFilter.frequencies
    /// In decibels.
    public static let gainRange: ClosedRange<Float> = -12...12

    private static let maxChannels = 8
    private static let bandCount = frequencies.count

    private let outputUID: String
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var tapUID = UUID()
    private var listener: AudioObjectPropertyListenerBlock?
    private var sampleRate = 48_000.0
    private var gains = [Float](repeating: 0, count: MacEqualizer.bandCount)

    /// New coefficients for the audio thread, which takes them only when the lock is free.
    private let pending = OSAllocatedUnfairLock<[Float]?>(initialState: nil)
    // Owned by the audio thread once started: five coefficients and two state values per band,
    // then the input gain.
    private let coefficients = UnsafeMutablePointer<Float>.allocate(capacity: bandCount * 5 + 1)
    private let history = UnsafeMutablePointer<Float>.allocate(capacity: bandCount * maxChannels * 2 + 1)

    /// Called on the main thread when the equalizer starts, stops or fails.
    public var onChange: (() -> Void)?
    /// Why the last start failed, until the next one succeeds.
    public private(set) var failure: MacEqualizerError?

    /// - Parameter headsetAddress: The Bluetooth address of the headphones.
    public init(headsetAddress: String) {
        outputUID = SilentOutputStream.outputUID(forHeadset: headsetAddress)
        coefficients.initialize(repeating: 0, count: Self.bandCount * 5 + 1)
        history.initialize(repeating: 0, count: Self.bandCount * Self.maxChannels * 2 + 1)
        history[Self.bandCount * Self.maxChannels * 2] = 1
        Self.flat(into: coefficients)
    }

    deinit {
        unfollow()
        coefficients.deallocate()
        history.deallocate()
    }

    public var isRunning: Bool {
        procID != nil
    }

    /// Runs the equalizer whenever the headphones are the default output, so audio meant
    /// for other outputs stays there. Asks for permission to capture audio the first time.
    public func follow() {
        guard listener == nil else { return }
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.update() }
        listener = block
        var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, block)
        update()
    }

    public func unfollow() {
        if let listener {
            var address = Self.address(kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        }
        listener = nil
        stop()
    }

    private func update() {
        let wanted = Self.defaultOutputUID() == outputUID
        if wanted, procID == nil {
            do {
                try start()
                failure = nil
            } catch {
                failure = error as? MacEqualizerError
            }
        } else if !wanted, procID != nil {
            stop()
        }
        onChange?()
    }

    private func start() throws {
        guard procID == nil else { return }
        do {
            try createTap()
            try createDevice()
            try startDevice()
        } catch {
            stop()
            throw error
        }
    }

    private func stop() {
        if let procID {
            AudioDeviceStop(deviceID, procID)
            AudioDeviceDestroyIOProcID(deviceID, procID)
        }
        procID = nil
        if deviceID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(deviceID)
            deviceID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    /// - Parameter band: An index into `frequencies`.
    public func setGain(_ decibels: Float, band: Int) {
        guard gains.indices.contains(band) else { return }
        gains[band] = min(max(decibels, Self.gainRange.lowerBound), Self.gainRange.upperBound)
        pending.withLock { $0 = EqualizerFilter.coefficients(gains: gains, sampleRate: sampleRate) }
    }

    // MARK: Setup

    private func createTap() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [try Self.ownProcessObject()])
        tapUID = UUID()
        description.uuid = tapUID
        description.muteBehavior = .muted
        description.isPrivate = true
        try check(AudioHardwareCreateProcessTap(description, &tapID), "create tap")

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = Self.address(kAudioTapPropertyFormat)
        try check(AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format), "read tap format")
        sampleRate = format.mSampleRate
        pending.withLock { $0 = EqualizerFilter.coefficients(gains: gains, sampleRate: sampleRate) }
    }

    /// The tap's UID is the UUID it was described with.
    private func createDevice() throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "QuietDeck Equalizer",
            kAudioAggregateDeviceUIDKey: "QuietDeckEqualizer-\(UUID().uuidString)",
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [
                [kAudioSubTapDriftCompensationKey: true, kAudioSubTapUIDKey: tapUID.uuidString]
            ],
        ]
        try check(AudioHardwareCreateAggregateDevice(description as CFDictionary, &deviceID), "create device")
    }

    private func startDevice() throws {
        let coefficients = coefficients
        let history = history
        let pending = pending
        try check(
            AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, nil) { _, input, _, output, _ in
                if let next = pending.withLockIfAvailable({ value -> [Float]? in
                    defer { value = nil }
                    return value
                }) ?? nil {
                    for index in next.indices { coefficients[index] = next[index] }
                }
                Self.render(
                    UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
                    into: UnsafeMutableAudioBufferListPointer(output),
                    coefficients: coefficients,
                    history: history
                )
            },
            "create IO proc"
        )
        try check(AudioDeviceStart(deviceID, procID), "start device")
    }

    // MARK: Processing

    /// Filters the tap's audio into the output. Runs on the audio thread, so it must not
    /// allocate or wait. Both sides carry 32-bit floats, interleaved or not.
    static func render(
        _ input: UnsafeMutableAudioBufferListPointer,
        into output: UnsafeMutableAudioBufferListPointer,
        coefficients: UnsafeMutablePointer<Float>,
        history: UnsafeMutablePointer<Float>
    ) {
        let inputChannels = input.reduce(0) { $0 + Int($1.mNumberChannels) }
        let outputChannels = output.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard let first = output.first, outputChannels > 0, first.mNumberChannels > 0 else { return }
        let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size / Int(first.mNumberChannels)

        for channel in 0..<outputChannels {
            guard let target = sample(output, channel: channel) else { continue }
            let source = inputChannels > 0 ? sample(input, channel: min(channel, inputChannels - 1)) : nil
            let inputFrames = source.map { _ in framesIn(input) } ?? 0
            let state = history + min(channel, maxChannels - 1) * bandCount * 2
            for frame in 0..<frames {
                var value: Float = 0
                if let source, frame < inputFrames {
                    value = source.pointer[frame * source.stride]
                }
                #if DEBUG
                    debugInputEnergy += value * value
                #endif
                for band in 0..<bandCount {
                    let c = coefficients + band * 5
                    let s = state + band * 2
                    // Transposed direct form II.
                    let result = c[0] * value + s[0]
                    s[0] = c[1] * value - c[3] * result + s[1]
                    s[1] = c[2] * value - c[4] * result
                    value = result
                }
                target.pointer[frame * target.stride] = value
            }
        }
        limit(
            output, channels: outputChannels, frames: frames, release: coefficients[bandCount * 5],
            gain: history + maxChannels * bandCount * 2)
    }

    /// Keeps boosted peaks below full scale without lowering anything else. The gain drops at
    /// once on a peak and comes back slowly, the same for all channels so the image holds.
    private static func limit(
        _ output: UnsafeMutableAudioBufferListPointer,
        channels: Int,
        frames: Int,
        release: Float,
        gain: UnsafeMutablePointer<Float>
    ) {
        let ceiling: Float = 0.98
        for frame in 0..<frames {
            var peak: Float = 0
            for channel in 0..<channels {
                if let target = sample(output, channel: channel) {
                    peak = max(peak, abs(target.pointer[frame * target.stride]))
                }
            }
            let needed = peak > ceiling ? ceiling / peak : 1
            gain.pointee = needed < gain.pointee ? needed : gain.pointee + (1 - gain.pointee) * release
            guard gain.pointee < 1 else { continue }
            for channel in 0..<channels {
                if let target = sample(output, channel: channel) {
                    target.pointer[frame * target.stride] *= gain.pointee
                }
            }
        }
    }

    private static func framesIn(_ list: UnsafeMutableAudioBufferListPointer) -> Int {
        guard let first = list.first, first.mNumberChannels > 0 else { return 0 }
        return Int(first.mDataByteSize) / MemoryLayout<Float>.size / Int(first.mNumberChannels)
    }

    /// Where one channel's samples are, and how far apart.
    private static func sample(
        _ list: UnsafeMutableAudioBufferListPointer,
        channel: Int
    ) -> (pointer: UnsafeMutablePointer<Float>, stride: Int)? {
        var remaining = channel
        for buffer in list {
            let count = Int(buffer.mNumberChannels)
            if remaining < count {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { return nil }
                return (data + remaining, count)
            }
            remaining -= count
        }
        return nil
    }

    private static func flat(into coefficients: UnsafeMutablePointer<Float>) {
        for band in 0..<bandCount {
            coefficients[band * 5] = 1
        }
        coefficients[bandCount * 5] = 0.0002
    }

    private static func ownProcessObject() throws -> AudioObjectID {
        var pid = getpid()
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
        )
        guard status == noErr else { throw MacEqualizerError(step: "find own process", status: status) }
        return object
    }

    private static func defaultOutputUID() -> String? {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
                == noErr
        else { return nil }
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address = Self.address(kAudioDevicePropertyDeviceUID)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw MacEqualizerError(step: step, status: status) }
    }
}

#if DEBUG
    /// Sum of squared input samples, for hardware checks. Written by the audio thread.
    nonisolated(unsafe) public var debugInputEnergy: Float = 0
#endif

public struct MacEqualizerError: Error, Sendable, Equatable {
    public var step: String
    public var status: OSStatus
}

/// The filter design, apart from the audio setup so it can be checked on any system.
enum EqualizerFilter {
    /// Center frequencies, one octave apart. The outer two bands are shelves.
    static let frequencies: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]

    /// Shelves for the outer bands and one-octave peaks between them, from the Audio EQ
    /// Cookbook. Five values per band: b0, b1, b2, a1, a2, normalized by a0. Then the
    /// limiter's release step per sample, for a release of about 100 ms.
    static func coefficients(gains: [Float], sampleRate: Double) -> [Float] {
        var result: [Float] = []
        let last = frequencies.count - 1
        for (band, gain) in gains.enumerated() {
            let a = pow(10, Double(gain) / 40)
            // A shelf's corner sits halfway to its neighbor, so the outer band itself gets
            // most of its gain without lifting the next band much.
            let frequency =
                band == 0
                ? sqrt(frequencies[0] * frequencies[1])
                : band == last ? sqrt(frequencies[last - 1] * frequencies[last]) : frequencies[band]
            let w0 = 2 * Double.pi * min(frequency, sampleRate * 0.45) / sampleRate
            let cosW = cos(w0)
            // b0, b1, b2, a0, a1, a2.
            let c: [Double]
            if band == 0 || band == last {
                // Shelf slope 1. The sign turns the low shelf into the high one.
                let root = 2 * sqrt(a) * sin(w0) / 2 * sqrt(2.0)
                let sign: Double = band == 0 ? 1 : -1
                c = [
                    a * ((a + 1) - sign * (a - 1) * cosW + root),
                    sign * 2 * a * ((a - 1) - sign * (a + 1) * cosW),
                    a * ((a + 1) - sign * (a - 1) * cosW - root),
                    (a + 1) + sign * (a - 1) * cosW + root,
                    -sign * 2 * ((a - 1) + sign * (a + 1) * cosW),
                    (a + 1) + sign * (a - 1) * cosW - root,
                ]
            } else {
                let alpha = sin(w0) / (2 * 1.41)
                c = [1 + alpha * a, -2 * cosW, 1 - alpha * a, 1 + alpha / a, -2 * cosW, 1 - alpha / a]
            }
            result += [c[0], c[1], c[2], c[4], c[5]].map { Float($0 / c[3]) }
        }
        return result + [Float(1 - exp(-1 / (0.1 * sampleRate)))]
    }
}
