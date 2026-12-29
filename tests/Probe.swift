import CoreAudio
import Foundation

@main
struct Probe {
    static func main() throws {
        guard let output = Output.current() else { throw AudioFailure("No output found") }
        print("Output: \(output.name) · \(output.rate) Hz · mix: \(output.supportsMix) · volume: \(output.volume != nil) · mute: \(output.muted != nil)")
        let apps = Source.available(on: output.id)
        print("Available apps: \(apps.count)")
        // Build a route for this probe only. Never start audio or read audio samples.
        let objects = Property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).ids ?? []
        guard let own = objects.first(where: { Property($0, kAudioProcessPropertyPID).read(pid_t(0)) == getpid() })
        else { throw AudioFailure("No process object for test") }
        let route = try Route(output: output, processes: [own], gain: 0)
        withExtendedLifetime(route) { print("Private stereo route and Rust callback registered") }
    }
}
