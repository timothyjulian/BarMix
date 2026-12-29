import AppKit
import AudioToolbox
import CoreAudio

let outputScope = kAudioObjectPropertyScopeOutput

struct AudioFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func check(_ result: OSStatus, _ operation: String) throws {
    if result != noErr { throw AudioFailure("\(operation) failed (\(result)).") }
}

struct Property {
    let object: AudioObjectID
    private let address: AudioObjectPropertyAddress

    init(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) {
        object = id
        address = .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    func read<T: BitwiseCopyable>(_ initial: T) -> T? {
        var value = initial
        var key = address
        var size = UInt32(MemoryLayout<T>.size)
        guard AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value) == noErr,
              size == MemoryLayout<T>.size else { return nil }
        return value
    }

    var string: String? {
        guard let ptr = read(UInt(0)), let raw = UnsafeRawPointer(bitPattern: ptr) else { return nil }
        return Unmanaged<CFString>.fromOpaque(raw).takeRetainedValue() as String
    }

    var ids: [AudioObjectID]? {
        var key = address
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &key, 0, nil, &size) == noErr else { return nil }
        if size == 0 { return [] }
        var result = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard result.withUnsafeMutableBytes({
            AudioObjectGetPropertyData(object, &key, 0, nil, &size, $0.baseAddress!)
        }) == noErr else { return nil }
        return Array(result.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    var writable: Bool {
        var key = address
        var flag = DarwinBoolean(false)
        return AudioObjectIsPropertySettable(object, &key, &flag) == noErr && flag.boolValue
    }

    func set<T: BitwiseCopyable>(_ value: T) throws {
        var key = address
        var data = value
        try check(AudioObjectSetPropertyData(object, &key, 0, nil, UInt32(MemoryLayout<T>.size), &data),
                  "Changing output volume")
    }
}

struct Output: Equatable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let rate: Double
    let supportsMix: Bool
    let volume: Float?
    let muted: Bool?

    var volumeControl: Property {
        Property(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, outputScope)
    }
    var muteControl: Property { Property(id, kAudioDevicePropertyMute, outputScope) }

    static func current() -> Output? {
        guard let id = Property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice)
            .read(AudioObjectID(0)), id != 0,
            let uid = Property(id, kAudioDevicePropertyDeviceUID).string else { return nil }
        return Output(id: id, uid: uid)
    }

    private init(id: AudioObjectID, uid: String) {
        self.id = id
        self.uid = uid
        name = Property(id, kAudioObjectPropertyName).string ?? "Default output"
        rate = Property(id, kAudioDevicePropertyNominalSampleRate).read(0.0) ?? 0
        // Never open a physical input. The aggregate's sole input must be the tap.
        supportsMix = Property(id, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).ids == []
            && Self.isStereo(id, outputScope, rate)
        let level = Property(id, kAudioHardwareServiceDeviceProperty_VirtualMainVolume, outputScope)
        let mute = Property(id, kAudioDevicePropertyMute, outputScope)
        volume = level.writable ? level.read(Float(0)) : nil
        muted = mute.writable ? mute.read(UInt32(0)).map { $0 != 0 } : nil
    }

    static func isStereo(_ id: AudioObjectID, _ scope: AudioObjectPropertyScope, _ rate: Double) -> Bool {
        guard let streams = Property(id, kAudioDevicePropertyStreams, scope).ids, streams.count == 1,
              let format = Property(streams[0], kAudioStreamPropertyVirtualFormat)
                .read(AudioStreamBasicDescription()) else { return false }
        return format.mFormatID == kAudioFormatLinearPCM && format.mChannelsPerFrame == 2
            && format.mBytesPerFrame == 8 && format.mBitsPerChannel == 32
            && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mSampleRate == rate && rate > 0
    }
}

struct Source: Identifiable, Equatable {
    let id: String
    let name: String
    let url: URL?
    var processes: [AudioObjectID]

    var playing = false

    static func available(on device: AudioObjectID, includeIdlePID: pid_t? = nil) -> [Source] {
        let regular = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        let appURLs = Set(regular.compactMap(\.bundleURL))
        let list = Property(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList).ids ?? []
        var groups = [String: Source]()
        for obj in list.sorted() {
            guard let pid = Property(obj, kAudioProcessPropertyPID).read(pid_t(0)),
                  pid > 0, pid != getpid() else { continue }
            let active = Property(obj, kAudioProcessPropertyIsRunningOutput).read(UInt32(0)) == 1
            if active && Property(obj, kAudioProcessPropertyDevices, outputScope).ids?.contains(device) != true {
                continue
            }
            let app = NSRunningApplication(processIdentifier: pid)
            let bundle = Property(obj, kAudioProcessPropertyBundleID).string ?? app?.bundleIdentifier ?? ""
            // Nested helper apps (Chromium, Electron) share the outer app's slider.
            var url = app?.bundleURL
            if let path = url?.path, let end = path.range(of: ".app/") {
                url = URL(fileURLWithPath: String(path[..<end.lowerBound]) + ".app")
            }
            if url == nil && !bundle.isEmpty {
                url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle)
            }
            // Include idle foreground apps and their nested audio helpers so that
            // short alerts can use an already-running route. Hide idle daemons.
            guard active || pid == includeIdlePID || app?.activationPolicy == .regular
                    || url.map({ appURLs.contains($0) }) == true else { continue }
            // The outer bundle survives updates, relocation and helper PID changes.
            let identifier = url.flatMap { Bundle(url: $0)?.bundleIdentifier } ?? bundle
            let key = !identifier.isEmpty ? "bundle:" + identifier
                : url.map { "path:" + $0.path } ?? "pid:\(pid)"
            let name = url?.deletingPathExtension().lastPathComponent ?? app?.localizedName
                ?? (bundle.isEmpty ? "Process \(pid)" : bundle)
            groups[key, default: Source(id: key, name: name, url: url, processes: [])].processes.append(obj)
            if active { groups[key]?.playing = true }
        }
        return groups.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
