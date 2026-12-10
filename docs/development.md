# Development

[← Documentation](index.md) · [VolumeEQ](../README.md)

Building, testing and signing VolumeEQ, and where the code lives.

## Requirements

| | Minimum | Notes |
| --- | --- | --- |
| macOS (run) | **14.2** | Process taps API. Developed on macOS 27.2. |
| Toolchain | Swift 6.0+ | Either **Xcode 16+** or just the **Command Line Tools** (`xcode-select --install`). |
| XcodeGen | optional | Only to generate the `.xcodeproj`: `brew install xcodegen`. |
| Apple Developer account | for distribution | Developer ID signing + notarization. Not needed for local builds. |

Two quirks of a **Command-Line-Tools-only** setup (no Xcode), both already handled:

* `swift test` cannot find the Swift Testing macro plugin. `make test` passes `-plugin-path` for you.
* In the macOS 27 SDK, SwiftUI's `@State` is a macro whose plugin ships only with Xcode. The app therefore does
  **not use `@State`**: long-lived state lives in `MixerModel` or small `@Observable` objects. Keep it that way
  if you want CLT builds to keep working.

## Building and running

```bash
# 1. Build and test the engine
make test                                   # 121 tests (Swift Testing; DSP, devices, taps, app)

# 2. Poke at the engine from the terminal (read-only commands)
swift run --package-path VolumeEQKit volumectl devices
swift run --package-path VolumeEQKit volumectl apps
swift run --package-path VolumeEQKit volumectl eq "Bass Boost"

# 3. Build, sign and launch the menu bar app
make run                                    # → build/VolumeEQ.app (signed with ../_cert identity)

# 4. Release and install
make release                                # tests + release/<version>/VolumeEQ-<version>.zip, .dmg, SHA256SUMS.txt
                                            # (needs a clean tree; ALLOW_DIRTY=1 to override)
make install                                # → /Applications/VolumeEQ.app, quits the old copy and launches it
# or both at once: scripts/release.sh --install   (VERSION=0.2.0 scripts/release.sh bumps the version)
```

## Working in Xcode instead

```bash
brew install xcodegen
make xcodeproj                              # generates VolumeEQ/VolumeEQ.xcodeproj
open VolumeEQ/VolumeEQ.xcodeproj
```

Then open *Signing & Capabilities*, pick your team (or set `DEVELOPMENT_TEAM` in `project.yml`) and run the
**VolumeEQ** scheme. You can also open `VolumeEQKit/Package.swift` directly in Xcode to work on the engine and
run its tests.

## Make it yours

1. Bundle ID: `com.fourtv.volumeeq` (`VolumeEQ/Resources/Info.plist`, `VolumeEQ/project.yml`; the Makefile and
   scripts read it from the plist). Changing it resets the macOS permissions; settings saved under the previous ID
   (`com.example.VolumeEQ`) are copied over once on first launch (`SettingsStore.legacyDomain`).
2. Signing: `make app` signs with the shared local identity from `../_cert` (see `../_cert/README.md`), so
   permissions survive rebuilds. `SIGN_IDENTITY=- make app` forces ad-hoc; `make signing-cert` checks the identity.

## Repository layout

```
volume/
├── README.md
├── LICENSE                       MIT
├── TODO.md                       the plan: known bugs, refactoring, tests, tooling, features
├── docs/                         documentation (index: docs/index.md)
│   └── screenshots/              the screenshots (listed in docs/screenshots.md)
├── Makefile                      make build | test | cli | app | run | release | install | signing-cert | xcodeproj | clean
├── scripts/
│   ├── bundle-app.sh             SwiftPM build → signed build/VolumeEQ.app (no Xcode needed); stamps the build
│   │                             number and release date; signs with the shared identity from ../_cert
│   ├── release.sh                tests → release/VolumeEQ-<version>.zip, .dmg, SHA256SUMS.txt
│   └── install-app.sh            build/VolumeEQ.app → /Applications, quits the old copy, relaunches
│
├── VolumeEQKit/                  ── Project 1: engine (Swift package)
│   ├── Package.swift
│   ├── Sources/
│   │   ├── AudioDevices/         HAL wrappers: AudioObject, AudioDevice, AudioSystem, listeners, errors
│   │   ├── AudioDSP/             Biquad, EqualizerSettings (auto preamp), EqualizerPreset, AutoEqImport,
│   │   │                         AudioProcessor (+ meters), BandAnalyzer, Decibels
│   │   ├── AudioTaps/            AudioProcess, AudioApp(+Resolver), ProcessTap, StereoBufferBridge,
│   │   │                         TapCoordinator, SilenceWatchdog, AudioCapturePermission
│   │   └── volumectl/            CLI to drive the engine without the UI
│   └── Tests/                    Swift Testing suites (DSP, device layer, taps)
│
└── VolumeEQ/                     ── Project 2: the menu bar app
    ├── Package.swift             SwiftPM build (Command Line Tools only)
    ├── project.yml               XcodeGen spec → VolumeEQ.xcodeproj (Xcode)
    ├── Resources/                Info.plist (NSAudioCaptureUsageDescription, LSUIElement), entitlements
    └── Sources/VolumeEQ/
        ├── VolumeEQApp.swift     @main (AppKit), main menu, volumeeq:// URLs
        ├── Model/                MixerModel, AppAudioSettings (+ OutputDeviceSettings, CustomPreset,
        │                         SettingsStore), LevelMeters
        ├── Views/                MenuBarContentView, Console/ (the panel's channel strips, faders, meters),
        │                         EqualizerView, EqualizerPresetMenu, PanelMenu, VerticalLevelMeter, VerticalSlider, ResponseCurveView,
        │                         Settings/ (sidebar: General, Devices, Permissions, About)
        └── Support/              StatusItemController (status item + panel), PanelRequest, WindowPresenter,
                                  WindowVisibilityReader, SingleInstanceLock, VolumeKeyMonitor (CGEventTap),
                                  VolumeHUD, LoginItemController, BuildInfo
```
