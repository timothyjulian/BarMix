import CoreAudio
import Foundation

/// One device-bound tap and one private playback path for an app's audio processes.
final class Route {
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var proc: AudioDeviceIOProcID?
    private let channel: UnsafeMutableRawPointer
    private var started = false
    private var lastTick: UInt32 = 0
    private var lastChange = Date()
    let processes: [AudioObjectID]

    init(output: Output, processes: [AudioObjectID], gain: Float) throws {
        guard output.supportsMix, !processes.isEmpty else {
            throw AudioFailure("Select a stereo output without input channels.")
        }
        self.processes = processes
        channel = bm_create(gain, UInt32(output.rate * 0.005))
        try configure(output)
    }

    private func configure(_ output: Output) throws {
        let description = CATapDescription(processes: processes, deviceUID: output.uid, stream: 0)
        description.name = "BarMix"
        description.isPrivate = true
        description.muteBehavior = .mutedWhenTapped
        try check(AudioHardwareCreateProcessTap(description, &tap), "Creating the app tap")
        guard let tapUID = Property(tap, kAudioTapPropertyUID).string else {
            throw AudioFailure("The app tap is unavailable.")
        }
        let config: [String: Any] = [
            kAudioAggregateDeviceNameKey: "BarMix playback",
            kAudioAggregateDeviceUIDKey: "BarMix." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: output.uid]],
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID,
                                               kAudioSubTapDriftCompensationKey: true]]
        ]
        try check(AudioHardwareCreateAggregateDevice(config as CFDictionary, &device), "Creating playback")
        guard Output.isStereo(device, kAudioObjectPropertyScopeInput, output.rate),
              Output.isStereo(device, outputScope, output.rate) else {
            throw AudioFailure("This output needs a matching stereo tap and playback format.")
        }
        try check(AudioDeviceCreateIOProcID(device, bm_render, channel, &proc), "Connecting playback")
    }

    func start() throws {
        guard let proc else { throw AudioFailure("Playback is unavailable.") }
        try check(AudioDeviceStart(device, proc), "Starting playback")
        started = true
        lastChange = Date()
    }

    func adjust(_ gain: Float) { bm_set(channel, gain) }

    var peaks: (input: Float, output: Float) {
        let pair = bm_peaks(channel)
        return (Float(bitPattern: UInt32(pair >> 32)), Float(bitPattern: UInt32(truncatingIfNeeded: pair)))
    }

    func isHealthy() -> Bool {
        let tick = bm_health(channel)
        if tick == UInt32.max { return false }
        if tick != lastTick {
            lastTick = tick
            lastChange = Date()
        }
        return Date().timeIntervalSince(lastChange) < 3
    }

    deinit {
        var detached = true
        if let proc {
            if started { AudioDeviceStop(device, proc) }
            detached = AudioDeviceDestroyIOProcID(device, proc) == noErr
        }
        if device != 0 {
            let destroyed = AudioHardwareDestroyAggregateDevice(device) == noErr
            detached = detached || destroyed
        }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap) }
        // If HAL can't confirm detachment, don't free a potentially live callback context.
        if detached { bm_destroy(channel) }
    }
}
