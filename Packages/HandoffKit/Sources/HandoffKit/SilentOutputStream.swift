import AVFoundation
import CoreAudio
import QuietDeckCore

/// Plays silence on the default output. Headphones treat this like any other stream,
/// which is what lets this Mac take over once the line is free.
@MainActor
public final class SilentOutputStream: LocalAudioStream {
    private var engine: AVAudioEngine?
    /// Changes with every start and stop, so a start that had to wait knows it's outdated.
    private var generation = 0
    private nonisolated let headsetAddress: String?
    private nonisolated let reconnectHeadset: (@Sendable () async -> Void)?

    /// - Parameters:
    ///   - headsetAddress: The headset's Bluetooth address, to check it's an audio output here.
    ///   - reconnectHeadset: Restores the link. Some headsets, such as the QC35 II, leave this
    ///     Mac connected but without an audio device after another device took over.
    public nonisolated init(headsetAddress: String? = nil, reconnectHeadset: (@Sendable () async -> Void)? = nil) {
        self.headsetAddress = headsetAddress
        self.reconnectHeadset = reconnectHeadset
    }

    public func start() async {
        guard engine == nil else { return }
        generation += 1
        let current = generation
        if let headsetAddress {
            if let reconnectHeadset, Self.outputDevice(headsetAddress) == nil {
                await reconnectHeadset()
                // macOS adds the audio device a moment after the link is back.
                for _ in 0..<40 where current == generation && Self.outputDevice(headsetAddress) == nil {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                guard current == generation else { return }
            }
            // Silence on another output doesn't reach the headset. Moving the output there
            // is also what bringing audio here means.
            if let device = Self.outputDevice(headsetAddress) {
                Self.makeDefaultOutput(device)
            }
        }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let format = engine.mainMixerNode.outputFormat(forBus: 0)
        // Without an output device the format is empty, and connecting to it would crash.
        guard format.sampleRate > 0 else { return }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)

        let frames: AVAudioFrameCount = 4096
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        // A new buffer's memory isn't guaranteed to be silent.
        for channel in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
            channel.mData?.initializeMemory(as: UInt8.self, repeating: 0, count: Int(channel.mDataByteSize))
        }

        do {
            try engine.start()
        } catch {
            return
        }
        player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
        player.play()
        self.engine = engine
    }

    var isPlaying: Bool {
        engine != nil
    }

    public func stop() {
        generation += 1
        engine?.stop()
        engine = nil
    }

    /// Core Audio names a Bluetooth output after its address, as in `78-2B-64-35-F4-55:output`.
    nonisolated static func outputUID(forHeadset address: String) -> String {
        address.uppercased().replacingOccurrences(of: ":", with: "-") + ":output"
    }

    private static func makeDefaultOutput(_ device: AudioObjectID) {
        var device = device
        var property = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &property, 0, nil,
            UInt32(MemoryLayout<AudioObjectID>.size), &device
        )
    }

    static func outputDevice(_ address: String) -> AudioObjectID? {
        let wanted = outputUID(forHeadset: address)
        var property = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &property, 0, nil, &size, &devices) == noErr else { return nil }
        return devices.first { device in
            var uidProperty = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var uid: Unmanaged<CFString>?
            var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(device, &uidProperty, 0, nil, &uidSize, &uid) == noErr,
                let uid
            else { return false }
            return uid.takeRetainedValue() as String == wanted
        }
    }
}
