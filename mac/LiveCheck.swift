import Foundation
import CoreAudio

/// Opt-in integration test. Targets only an ephemeral child process of this executable.
enum LiveCheck {
    static func generate() {
        guard let output = Output.current(), output.supportsMix else { return }
        var proc: AudioDeviceIOProcID?
        // One cycle per 100 frames. Peak -80 dBFS, generated in memory.
        let wave = (0..<100).map { Float(sin(Double($0) * 2 * .pi / 100) * 0.0001) }
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, output.id, nil) { _, _, _, out, time in
            guard out.pointee.mNumberBuffers == 1 else { return }
            let buffer = out.pointee.mBuffers
            guard buffer.mNumberChannels == 2, let data = buffer.mData else { return }
            let samples = data.assumingMemoryBound(to: Float.self)
            let start = Int(time.pointee.mSampleTime)
            for frame in 0..<(Int(buffer.mDataByteSize) / 8) {
                let value = wave[abs((start + frame) % 100)]
                samples[2 * frame] = value
                samples[2 * frame + 1] = value
            }
        }
        guard status == noErr, let proc else { return }
        defer { AudioDeviceDestroyIOProcID(output.id, proc) }
        // Wait for the parent to prepare a route while this process is still idle.
        guard FileHandle.standardInput.readData(ofLength: 1).count == 1,
              AudioDeviceStart(output.id, proc) == noErr else { return }
        let parent = getppid()
        for _ in 0..<150 where getppid() == parent { Thread.sleep(forTimeInterval: 1) }
        AudioDeviceStop(output.id, proc)
    }

    @MainActor static func run() async throws {
        guard let output = Output.current(), output.supportsMix else {
            throw AudioFailure("No compatible stereo output")
        }
        let child = Process()
        child.executableURL = Bundle.main.executableURL
        child.arguments = ["--test-source"]
        let trigger = Pipe()
        child.standardInput = trigger
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let pid = child.processIdentifier
        var source: AudioObjectID?
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(100))
            source = Source.available(on: output.id, includeIdlePID: pid).filter { !$0.playing }.flatMap(\.processes).first {
                Property($0, kAudioProcessPropertyPID).read(pid_t(0)) == pid
            }
            if source != nil { break }
        }
        guard let source else { throw AudioFailure("Test source was not detected.") }
        print("Found idle test source on \(output.name). Starting private route.")
        fflush(stdout)
        let route = try Route(output: output, processes: [source], gain: 0.5)
        try route.start()
        try await Task.sleep(for: .milliseconds(500))
        try trigger.fileHandleForWriting.write(contentsOf: Data([1]))
        print("Waiting for test audio")
        fflush(stdout)
        for level: Float in [0.5, 0, 0.25] {
            route.adjust(level)
            var matches = 0
            for _ in 0..<(level == 0.5 ? 900 : 25) {
                try await Task.sleep(for: .milliseconds(100))
                let peaks = route.peaks
                if peaks.input > 0.000001, abs(peaks.output / peaks.input - level) < 0.001 {
                    matches += 1
                    if matches == 3 {
                        print("Target \(level), input \(peaks.input), output \(peaks.output)")
                        break
                    }
                } else { matches = 0 }
                if !route.isHealthy() { throw AudioFailure("Callback stopped or incompatible buffers") }
            }
            guard matches == 3 else { throw AudioFailure("No matching signal. Check audio permission.") }
        }
        guard let after = Output.current(), output == after else {
            throw AudioFailure("Output settings changed during test")
        }
        print("Device, system volume and mute unchanged")
    }
}
