import AppKit
import Combine

struct Level: Equatable, Codable {
    var volume: Float = 1
    var muted = false
    var gain: Float { muted ? 0 : volume }
    var bypass: Bool { gain == 1 }

    func moving(to value: Float) -> Self {
        Self(volume: min(1, max(0, value)), muted: false)
    }

    func toggled() -> Self {
        if volume == 0 { return Self(volume: 0.25) }
        return Self(volume: volume, muted: !muted)
    }
}

struct LevelStore {
    let defaults: UserDefaults
    private let key = "appLevels.v1"

    func load() -> [String: Level] {
        guard let data = defaults.data(forKey: key),
              let saved = try? PropertyListDecoder().decode([String: Level].self, from: data)
        else { return [:] }
        return saved.filter { id, level in
            (id.hasPrefix("bundle:") || id.hasPrefix("path:"))
                && (0...1).contains(level.volume) && !level.bypass
        }
    }

    func save(_ levels: [String: Level]) {
        // A PID can later belong to an unrelated app.
        let saved = levels.filter { !$0.key.hasPrefix("pid:") && !$0.value.bypass }
        if saved.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? PropertyListEncoder().encode(saved) {
            defaults.set(data, forKey: key)
        }
    }
}

@MainActor
final class Mixer: ObservableObject {
    @Published private(set) var output: Output?
    @Published private(set) var apps = [Source]()
    @Published private(set) var levels = [String: Level]()
    @Published var error: String?
    private var routes = [String: Route]()
    private var timer: Timer?
    private var visible = false
    private let store: LevelStore
    private var failed = Set<String>()

    init(defaults: UserDefaults = .standard) {
        store = LevelStore(defaults: defaults)
        levels = store.load()
    }

    func start() {
        guard !levels.isEmpty else { return }
        refresh()
        schedule()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        routes.removeAll()
    }

    func show(_ open: Bool) {
        visible = open
        if open { refresh() }
        schedule()
    }

    private func schedule() {
        if !visible && levels.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            timer?.tolerance = 0.15
        }
    }

    func refresh() {
        let next = Output.current()
        if next?.uid != output?.uid || next?.rate != output?.rate || next?.id != output?.id
            || next?.supportsMix != true {
            routes.removeAll()
            failed.removeAll()
        }
        if next != output { output = next }
        let sources = next.map { Source.available(on: $0.id) } ?? []
        if sources != apps {
            failed.formIntersection(sources.filter { apps.contains($0) }.map(\.id))
            apps = sources
        }
        routes = routes.filter { key, route in
            sources.contains { $0.id == key && $0.processes == route.processes }
        }
        guard next?.supportsMix == true else { return }
        for app in sources {
            guard !failed.contains(app.id), let level = levels[app.id] else { continue }
            if let route = routes[app.id] {
                if !route.isHealthy() {
                    fail(app, "Playback stopped responding. Check System Audio Recording access.")
                }
            } else {
                apply(level, to: app)
            }
        }
    }

    func adjustOutput(volume: Float? = nil, muted: Bool? = nil) {
        guard let output else { return }
        do {
            if let volume {
                try output.volumeControl.set(volume)
            }
            if let muted {
                try output.muteControl.set(UInt32(muted ? 1 : 0))
            }
        } catch { self.error = error.localizedDescription }
        self.output = Output.current()
    }

    func apply(_ level: Level, to app: Source) {
        guard let output, output.supportsMix, apps.contains(app) else { return }
        let previous = levels[app.id]
        failed.remove(app.id)
        if level.bypass {
            routes.removeValue(forKey: app.id)
            levels.removeValue(forKey: app.id)
        } else {
            do {
                if let route = routes[app.id] {
                    route.adjust(level.gain)
                } else {
                    let route = try Route(output: output, processes: app.processes, gain: level.gain)
                    try route.start()
                    routes[app.id] = route
                }
                if previous != level { levels[app.id] = level }
            } catch {
                fail(app, error.localizedDescription)
                return
            }
        }
        if previous != levels[app.id] { store.save(levels) }
        schedule()
    }

    private func fail(_ app: Source, _ message: String) {
        routes.removeValue(forKey: app.id)
        // A temporarily unavailable route must not erase the saved preference.
        failed.insert(app.id)
        error = "\(app.name) · \(message) Normal playback restored."
        schedule()
    }

    func displayedLevel(for app: Source) -> Level {
        failed.contains(app.id) ? Level() : levels[app.id] ?? Level()
    }

    func reset() {
        routes.removeAll()
        failed.removeAll()
        levels.removeAll()
        store.save(levels)
        error = nil
        schedule()
    }
}
