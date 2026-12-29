import SwiftUI
import ServiceManagement

@main
struct Entry {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--enable-login") {
            do { try Login.set(true) }
            catch { print(error.localizedDescription) }
            Login.report()
            if Login.status != .enabled { exit(1) }
        } else if CommandLine.arguments.contains("--login-status") {
            Login.report()
        } else if CommandLine.arguments.contains("--test-source") {
            LiveCheck.generate()
        } else {
            BarMix.main()
        }
    }
}

struct BarMix: App {
    init() {
        let checking = CommandLine.arguments.contains("--live-check")
        let model = Mixer()
        _mixer = StateObject(wrappedValue: model)
        if !checking {
            // MenuBarExtra content is lazy. Start even when the panel stays closed.
            model.start()
        } else {
            Task { @MainActor in
                do {
                    try await LiveCheck.run()
                    print("PASS")
                } catch {
                    print("FAIL", error.localizedDescription)
                }
                fflush(stdout)
                NSApp.terminate(nil)
            }
        }
    }

    @StateObject private var mixer: Mixer

    var body: some Scene {
        MenuBarExtra("BarMix", systemImage: "slider.horizontal.3") {
            Panel(mixer: mixer)
                .onAppear { mixer.show(true) }
                .onDisappear { mixer.show(false) }
        }
        .menuBarExtraStyle(.window)
    }
}

struct Panel: View {
    @ObservedObject var mixer: Mixer
    @State private var loginStatus = Login.status

    private func setLogin(_ enabled: Bool) {
        do { try Login.set(enabled) }
        catch { mixer.error = error.localizedDescription }
        loginStatus = Login.status
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("BarMix").font(.title3.bold())
                Spacer()
                Menu {
                    if loginStatus == .requiresApproval {
                        Button("Approve BarMix in Login Items…") {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                    } else {
                        Toggle("Open at Login", isOn: Binding(
                            get: { loginStatus == .enabled }, set: setLogin))
                    }
                    Divider()
                    Button("Sound Settings…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }
                    Button("Privacy & Security…") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
                    }
                    Divider()
                    Button("Quit BarMix") {
                        mixer.stop()
                        NSApplication.shared.terminate(nil)
                    }.keyboardShortcut("q")
                } label: {
                    Image(systemName: "ellipsis.circle").font(.title3)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("Settings and quit")
            }
            if let output = mixer.output {
                device(output)
                    .padding(12)
                    .background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
            } else {
                Label("No audio output connected", systemImage: "speaker.slash").foregroundStyle(.secondary)
            }
            HStack {
                Text("Applications").font(.headline)
                Spacer()
                Button("Reset All") { mixer.reset() }
                    .buttonStyle(.link).controlSize(.small)
                    .disabled(mixer.levels.isEmpty)
                    .help("Restore all apps to 100% and forget all saved volumes and mutes")
            }
            if let error = mixer.error {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button { mixer.error = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain).accessibilityLabel("Dismiss error")
                }.font(.callout)
            }
            if mixer.output?.supportsMix == false {
                message("hifispeaker.2", "Select a stereo output with no input channels, such as MacBook speakers.")
            } else if mixer.apps.isEmpty {
                message("waveform", "Open an audio app to see its volume here.")
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(mixer.apps) { app in
                            appRow(app).frame(height: 66)
                        }
                    }
                }
                .frame(height: CGFloat(min(5, mixer.apps.count)) * 66)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(18).frame(width: 350)
        .onAppear { loginStatus = Login.status }
    }

    func message(_ icon: String, _ text: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: icon).font(.title2)
            Text(text).font(.callout).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }.foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(10)
    }

    func device(_ output: Output) -> some View {
        HStack(spacing: 12) {
            Image(systemName: output.name.localizedCaseInsensitiveContains("headphone") ? "headphones" : "hifispeaker.2.fill")
                .font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                .frame(width: 34, height: 34).background(Color.accentColor.gradient, in: Circle())
            LevelControl(name: output.name, volume: output.volume, muted: output.muted,
                         change: { mixer.adjustOutput(volume: $0) },
                         toggle: { mixer.adjustOutput(muted: output.muted != true) })
        }
    }

    func appRow(_ app: Source) -> some View {
        let level = mixer.displayedLevel(for: app)
        return HStack(spacing: 12) {
            Group {
                if let url = app.url {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable()
                } else {
                    Image(systemName: "app.dashed").font(.title)
                }
            }.frame(width: 34, height: 34)
            LevelControl(name: app.name, volume: level.volume, muted: level.muted, idle: !app.playing,
                         change: { mixer.apply(level.moving(to: $0), to: app) },
                         toggle: { mixer.apply(level.toggled(), to: app) })
        }.padding(.horizontal, 4)
    }
}

struct LevelControl: View {
    let name: String
    let volume: Float?
    let muted: Bool?
    var idle = false
    let change: (Float) -> Void
    let toggle: () -> Void

    var body: some View {
        VStack(spacing: 3) {
            HStack {
                Text(name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                if idle { Text("Idle").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(muted == true ? "Muted" : volume.map { "\(Int(($0 * 100).rounded()))%" } ?? "Fixed")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            HStack(spacing: 9) {
                Button(action: toggle) {
                    Image(systemName: muted == true || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 21, height: 22).contentShape(Rectangle())
                        .foregroundStyle(muted == true ? Color.orange : .secondary)
                }.buttonStyle(.plain).disabled(muted == nil)
                    .accessibilityLabel("\(muted == true ? "Unmute" : "Mute") \(name)")
                    .help(muted == true ? "Unmute" : "Mute")
                Slider(value: Binding(get: { volume ?? 1 }, set: change), in: 0...1)
                    .tint(muted == true ? .gray : .accentColor)
                    .disabled(volume == nil).accessibilityLabel("\(name) volume")
            }
        }
    }
}
