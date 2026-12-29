# Contributing to BarMix

Start with the [build instructions](README.md#build-and-run). For a bug, include a short reproduction and your output type. For a new feature, describe the use case in an issue before starting a large change.

## Local checks

1. Fork the repository and create a branch from `main`.
2. Add a test that covers the change. Rust unit tests live in `src/lib.rs`. The Swift integration checks in `tests/Checks.swift` use synthetic buffers and a disposable preferences domain.
3. Run `make check` on macOS. This runs rustfmt, Clippy, Rust and Swift tests, and builds a locally signed app. It needs access to normal per-user preferences and does not require audio access.
4. For device changes, run the applicable checks below. Report what you tested and what you could not verify in your pull request.

## Audio checks

| Command | What it does |
| --- | --- |
| `make probe` | Registers a private route for the test process without starting audio. |
| `make live-check` | Starts a quiet test signal after preparing an idle route. Verifies 50%, mute and 25% at the callback and checks the output settings. |

Quit any running BarMix instance before the live check. Use a supported output, keep your normal listening volume low, and grant system audio access if prompted. The check uses its own child process. It measures digital peaks, not acoustic output. Local results in `build/live.log` and `build/live.err` can include device names.

For changes to recovery or switching, also verify that the original playback returns when you reset a level, quit, or change devices. Do not depend on software mute for hearing protection.

## Code boundaries

- `mac/Hardware.swift` discovers devices and groups Core Audio processes. `mac/Route.swift` owns taps, private aggregate devices and callback lifetime.
- `mac/Mixer.swift` coordinates routes and preferences. `mac/Login.swift` manages the login item. `mac/BarMix.swift` renders the interface.
- `mac/Mixer.h` and `src/lib.rs` share a C ABI. Keep buffer layout, ownership and teardown consistent on both sides. The callback must avoid locks, allocation, logging and file access.
- Keep test signals and diagnostics separate from regular app startup. Never include real audio, personal paths or signing credentials in fixtures.

Submit focused pull requests under the [MIT license](LICENSE).
