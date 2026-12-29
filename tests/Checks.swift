import CoreAudio
import Foundation

@main
struct Checks {
    @MainActor static func main() {
        if CommandLine.arguments.count == 3 {
            checkRestoration(mode: CommandLine.arguments[1], suite: CommandLine.arguments[2])
            return
        }
        let normal = Level()
        precondition(normal.bypass)
        let quiet = normal.moving(to: 0.4)
        precondition(!quiet.bypass && quiet.gain == 0.4)
        precondition(quiet.toggled().gain == 0 && quiet.toggled().toggled() == quiet)
        precondition(quiet.toggled().moving(to: 0.6).gain == 0.6)
        precondition(quiet.moving(to: 1.1).bypass && quiet.moving(to: -1).gain == 0)
        precondition(quiet.moving(to: 0).toggled().gain == 0.25)
        print("Level, mute, restore and bypass checks passed")

        // Exercise the actual C ABI as Core Audio would, without any audio hardware.
        let context = bm_create(0.5, 1)
        defer { bm_destroy(context) }
        var samples: [Float] = [0.8, -0.6, -1, 1]
        var result = [Float](repeating: 0, count: 4)
        let time = AudioTimeStamp()
        func render() {
            samples.withUnsafeMutableBytes { src in
                result.withUnsafeMutableBytes { dst in
                    var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(src.count), mData: src.baseAddress))
                    var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(dst.count), mData: dst.baseAddress))
                    withUnsafePointer(to: time) { stamp in
                        precondition(bm_render(0, stamp, &input, stamp, &output, stamp, context) == noErr)
                    }
                }
            }
        }
        render()
        precondition(result == [0.4, -0.3, -0.5, 0.5] && bm_health(context) == 1)
        bm_set(context, 0)
        render()
        precondition(result == [0, 0, 0, 0] && bm_health(context) == 2)
        print("Core Audio buffer → Rust → stereo output and mute passed")
    }

    @MainActor static func checkRestoration(mode: String, suite: String) {
        precondition(suite.hasPrefix("local.barmix.test."))
        let defaults = UserDefaults(suiteName: suite)!
        let store = LevelStore(defaults: defaults)
        let expected = [
            "bundle:com.example.A": Level(volume: 0.35, muted: true),
            "bundle:com.example.B": Level(volume: 0.7),
            "path:/Applications/Example.app": Level(volume: 0)
        ]
        switch mode {
        case "save":
            var levels = expected
            levels["pid:42"] = Level(volume: 0.1)
            levels["bundle:invalid"] = Level(volume: 3)
            levels["bundle:default"] = Level()
            store.save(levels)
            precondition(store.load() == expected)
        case "restore":
            let mixer = Mixer(defaults: defaults)
            precondition(mixer.levels == expected, "Saved app levels did not survive relaunch")
            mixer.stop()
            precondition(store.load() == expected)
            print("Fresh process restored volumes, zero and mute. Quit retained settings.")
            mixer.reset()
        case "cleared":
            precondition(store.load().isEmpty)
            defaults.removePersistentDomain(forName: suite)
            print("Reset All cleared saved levels across relaunch.")
        default: preconditionFailure("Unknown test mode")
        }
    }
}
