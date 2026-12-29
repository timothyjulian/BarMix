# BarMix

[![macOS build and tests](https://github.com/timothyjulian/BarMix/actions/workflows/ci.yml/badge.svg)](https://github.com/timothyjulian/BarMix/actions/workflows/ci.yml)
[![License MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**Control the volume of individual Mac apps from the menu bar.** Turn down music during a call, mute a browser, or set a quieter level for an app before its next alert. BarMix remembers levels and mutes across launches.

BarMix uses a native SwiftUI panel, [Core Audio process taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) and a Rust audio callback. It needs no third-party driver or package dependencies.

## Build and run

The current distribution is source-only. You need macOS 14.2 or later, Apple Command Line Tools with Swift 6, and [Rust](https://rustup.rs/) 1.92 or newer. The build targets the architecture of your Mac.

```sh
git clone https://github.com/timothyjulian/BarMix.git
cd BarMix
make run
```

This builds and opens `build/BarMix.app` with a local ad hoc signature. Look for **three horizontal sliders** in the menu bar. BarMix has no Dock window. If you want to keep it outside the checkout, quit BarMix and copy the app to Applications before enabling automatic startup.

## Using the mixer

| Control | Behavior |
| --- | --- |
| Output row | Changes the default device's volume or mute where supported. These changes remain after BarMix quits. |
| App slider | Sets a percentage of the app's original signal. At 100% with mute off, playback bypasses BarMix. |
| Speaker button | Mutes or unmutes an app. The previous slider level is retained when muted. |
| **… → Open at Login** | Restores saved levels in the background after login. If you move the app, check this setting again. |
| **Reset All** | Clears every saved app level and mute, including closed apps. Quitting alone keeps preferences. |

## Permissions and privacy

macOS can ask for **System Audio Recording** access when you adjust an app. BarMix uses that permission to process the selected app's output in memory. It does not record to disk, send audio over the network or use your microphone.

Volume and mute preferences stay in your macOS account, keyed by bundle identifier or app path. A process without a stable identifier gets a session-only setting. Idle apps with adjusted levels can keep the audio capture indicator visible so short sounds can be mixed immediately.

To remove BarMix, turn off **Open at Login**, click **Reset All**, quit the app and delete its bundle. You can revoke its access in **System Settings → Privacy & Security → Screen & System Audio Recording**.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| No app controls | Select an output-only device with one interleaved stereo Float32 stream. Try built-in speakers or wired headphones. Combined input/output devices and multichannel devices are unsupported. |
| An app is missing | Start playback on the default output. BarMix lists active processes and regular running apps that already have an idle audio process. Some helpers appear separately. |
| An alert ignores a slider | macOS may play it through a shared service. BarMix can control only sounds routed through the selected app. Protected audio may also be unavailable. |
| Sound stops after an update | Reset the mix or quit BarMix. Check system audio access and reopen the app. A local rebuild may require permission again. |

BarMix checks for changes about every 0.8 seconds while the panel is open or levels are saved. A new process or device can briefly play at normal volume before a route is ready.

## Development

Run `make check` to build and test without capturing audio. The [contributing guide](CONTRIBUTING.md) covers hardware tests, the Swift and Rust interface, and how to report issues. See the [security policy](SECURITY.md) for private reports.

## License

[MIT](LICENSE) © 2026 Timothy Julian
