# VolumeEQ

A native macOS menu bar app for **per-app volume, per-app equalizers, per-app output routing and system-wide EQ**,
written in Swift / SwiftUI on top of Core Audio. No Electron, no kernel extension, no audio driver to install.

Feature inspiration: [Rogue Amoeba SoundSource](https://rogueamoeba.com/soundsource/). This is an independent
project; it does not reuse any SoundSource code, assets or branding. `VolumeEQ` is a working name.

> **How it works in one sentence:** for every app you adjust, VolumeEQ creates a Core Audio *process tap*
> (macOS 14.2+) that mutes the app at the source, pulls its audio into a private aggregate device, runs it
> through our DSP chain (preamp → EQ → volume/balance → limiter) and plays it on the output device you picked.

---

## Contents

1. [Status](#status)
2. [Feature map (SoundSource → VolumeEQ)](#feature-map)
3. [Architecture](#architecture)
4. [Repository layout](#repository-layout)
5. [Requirements](#requirements)
6. [Quick start](#quick-start)
7. [Implementation notes](#implementation-notes)
8. [Opening the panel from other apps](#opening-the-panel-from-other-apps)
9. [Distribution](#distribution)
10. [Troubleshooting](#troubleshooting)
11. [Plan](#plan) → [TODO.md](TODO.md)
12. [References](#references)

---

## Status

| Area | State |
| --- | --- |
| Device layer (list, default device, volume, mute, balance, sample rate, change listeners) | ✅ verified against real hardware via `volumectl` |
| DSP (EQ, automatic headroom, presets, AutoEq import, smoothed gain, balance, stereo-linked peak limiter, meters, stereo third-octave analyzer) | ✅ unit-tested (`make test`: 121 tests in 4 targets) |
| Per-app process discovery and grouping (helpers, WebKit, background agents → owning app) | ✅ verified with `volumectl apps` |
| **Output EQ per device** (device-scoped tap) | ✅ **verified end-to-end** with real audio (44.1 kHz interface, auto preamp, no clipping) |
| Per-app taps (volume, mute, boost to 200 %, EQ, balance, output routing) | 🟡 implemented; first end-to-end run pending ([TODO.md](TODO.md), phase 0) |
| Software volume + volume keys for outputs without volume control | 🟡 implemented; needs a run with an HDMI/DisplayPort output |
| Silence watchdog, sample-rate tracking, sleep/wake & coreaudiod-restart recovery | ✅ implemented (watchdog logic unit-tested) |
| Menu bar panel, stereo meters, presets, persistence | ✅ |
| Studio EQ editor: live L/R spectrum with max/min traces, draggable curve nodes, faders with band meters, output meters with peak/max/min, pan knob | ✅ (checked on screen with a test signal) |
| Settings window (General, Permissions, About with build number and release date), launch at login, single instance | ✅ |
| `volumeeq://panel` and `volumeeq://equalizer` URLs for other apps | ✅ |
| `make release` / `make install` (zip, DMG, checksums, locally signed) | ✅ notarization not yet |
| Known bugs, refactoring and planned features | ⏳ [TODO.md](TODO.md) |

---

## Feature map

| SoundSource feature | VolumeEQ approach | Core API | Status |
| --- | --- | --- | --- |
| Per-app volume & mute | Process tap + gain in DSP chain | `AudioHardwareCreateProcessTap`, `CATapDescription` | 🟡 |
| Boost above 100 % | Gain up to 4× (UI: 200 %) + stereo-linked peak limiter at −1 dBFS | `AudioProcessor` | 🟡 |
| Per-app output routing | Aggregate device whose main sub-device is the chosen output | `AudioHardwareCreateAggregateDevice` | 🟡 |
| Per-app 10-band EQ + preamp | Biquad cascade (RBJ cookbook) | `AudioDSP` | 🟡 |
| System-wide EQ | **Output EQ per device**: device-scoped tap excluding own process and per-app-tapped apps | `CATapDescription(excludingProcesses:deviceUID:stream:)` + `isMixdown` | ✅ |
| Output / input device switching, volume, mute | HAL default-device + volume properties | `kAudioHardwarePropertyDefault*Device`, `VirtualMainVolume` | ✅ |
| Balance (device & per-app) | `VirtualMainBalance` / DSP balance; the editor's pan knob sets an app's or an output's balance in the DSP | HAL / `AudioProcessor` | ✅ / 🟡 |
| Sample rate per device | `kAudioDevicePropertyNominalSampleRate` | HAL | ✅ API (no UI) |
| Activity indicator / recent-noise list | `kAudioProcessPropertyIsRunningOutput` + 60 s retention | HAL | ✅ |
| Level meters | Stereo L/R segmented meters (green < −20, yellow < −6, red ≤ 0 dBFS; 30 Hz, 20 dB/s release): `AudioProcessor.consumeMeters()` → `LevelMeters` → `StereoLevelMeter`; listen-only taps meter apps VolumeEQ doesn't process; EQ editor: 31-band third-octave analyzer per channel (`BandAnalyzer` → `SpectrumDisplay`) | — | ✅ |
| Headphone EQ | Import AutoEq `ParametricEQ.txt` profiles (PK/LS/HS/LP/HP bands, up to 64 filters per chain) as a device or app EQ | `AutoEqImport` | ✅ |
| EQ presets: custom | Save / apply / delete your own presets (any band layout) | `CustomPreset` | ✅ |
| Clipping protection | Automatic headroom: the preamp stays at 0 dB, so a boost or cut changes only its frequencies; the stereo-linked peak limiter (−1 dBFS, 0.5 s release) lowers the level only while a boost would clip | `AudioProcessor` | ✅ |
| Volume keys for HDMI/DisplayPort ("super volume keys") | Software volume in the device tap + media-key `CGEventTap` + on-screen HUD | `VolumeKeyMonitor`, Accessibility | 🟡 |
| Launch at login | `SMAppService.mainApp` | ServiceManagement | ✅ |

Planned SoundSource-style features (Audio Devices settings, hotkeys, Quick Configs, Audio Units, output groups,
AirPlay…) are in [TODO.md](TODO.md), phase 8.

---

## Architecture

```
┌──────────────────────────── VolumeEQ.app (SwiftUI, LSUIElement) ────────────────────────────┐
│  Status panel ─ MenuBarContentView ─ AppRowView ─ EqualizerView ─ SettingsView              │
│        │                                                                                    │
│        ▼                                                                                    │
│  MixerModel (@MainActor @Observable) — single source of truth                               │
│   • mirrors HAL state via AudioPropertyListener (devices, defaults, volumes, processes)     │
│   • owns user settings (SettingsStore → UserDefaults JSON)                                  │
│   • reconcileTaps(): settings + devices + processes  →  [key: TapCoordinator.Route]        │
└────────┬──────────────────────────────────────────────┬─────────────────────────────────────┘
         │                                              │
┌────────▼─────────── VolumeEQKit ──────────────────────▼─────────────────────────────────────┐
│ AudioDevices            AudioTaps                                  AudioDSP                 │
│  AudioObject (typed      AudioProcessList / AudioAppResolver        BiquadCoefficients      │
│   property access)       TapCoordinator (diff desired → running)    EqualizerSettings/Preset│
│  AudioDevice / System    ProcessTap (tap + aggregate + IOProc)  ──▶ AudioProcessor (RT-safe)│
│  AudioPropertyListener   StereoBufferBridge (ABL ↔ stereo)                                  │
└─────────────────────────────────────────────────────────────────────────────────────────────┘
```

### Signal flow for one tapped app

```
 Spotify ──▶ (output muted by the tap: muteBehavior = .mutedWhenTapped)
    │
    └─▶ CATapDescription(stereoMixdownOfProcesses: [Spotify's process objects])
             │
             ▼
   private aggregate device  ─ main sub-device: chosen output (e.g. "MacBook Pro Speakers")
             │                ─ sub-tap: our tap (drift compensated)
             ▼
   IOProc on the HAL I/O thread (StereoBufferBridge)
     tap input ─▶ preamp ─▶ app EQ ─▶ system EQ ─▶ volume/balance (smoothed) ─▶ peak limiter ─▶ soft clip
             │
             ▼
     output device
```

Design rules baked into the code:

* **No tap unless needed.** An app only gets a tap when its settings differ audibly from default
  (`AppAudioSettings.needsTap`). Untouched apps play with zero added latency.
* **Never strand audio.** Taps and aggregates are *private*: macOS destroys them if VolumeEQ quits or crashes,
  so apps can't stay muted. Taps are also torn down when permission is denied.
* **Real-time safety.** The IOProc never allocates or blocks. Parameters reach the audio thread through a
  pre-allocated mailbox guarded by `os_unfair_lock_trylock` (see `AudioProcessor`).
* **Declarative reconciliation.** UI changes only edit settings; `MixerModel.reconcileTaps()` recomputes the
  desired set of routes and `TapCoordinator.apply(_:)` diffs it against what is running: parameter-only changes
  never touch the HAL, routing changes replace one tap (the new one starts before the old one stops), and a
  removed route drains for 3 s with its output device's chain before it is torn down. Failed starts back off.
* **No feedback loops.** The output-device tap excludes VolumeEQ's own process and every app that has its
  own tap; those apps apply their output device's chain (EQ, software volume) inside their own chain instead.
* **Device-scoped, not global.** The output tap only captures audio headed to the default output device, so apps
  that play to another device directly are left alone.
* **Watchdog.** A tap that receives pure digital silence for 5 s while its app plays (permission missing) is
  removed and the app plays normally again. Taps follow sample-rate changes, and everything is rebuilt after
  sleep/wake or a `coreaudiod` restart.

### Why process taps rather than a virtual audio driver?

Older tools (BackgroundMusic, eqMac, and historically SoundSource's ARK) install an **AudioServerPlugIn** (HAL
driver) and make it the default output. That works on old macOS versions, but it needs an installer with admin
rights, a `coreaudiod` restart, and the driver has to be maintained. Since **macOS 14.2** Apple provides
*process taps*, a supported way to capture and silence individual apps from a normal app. VolumeEQ uses taps
only. A HAL plug-in remains an option if pre-14.2 support is ever needed.

---

## Repository layout

```
volume/
├── README.md
├── TODO.md                       the plan: known bugs, refactoring, tests, tooling, features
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
        ├── Views/                MenuBarContentView, AppRowView, EqualizerView, EqualizerPresetMenu, PanelMenu,
        │                         StereoLevelMeter, VerticalLevelMeter, VerticalSlider, ResponseCurveView,
        │                         Settings/ (sidebar: General, Permissions, About)
        └── Support/              StatusItemController (status item + panel), PanelRequest, WindowPresenter,
                                  WindowVisibilityReader, SingleInstanceLock, VolumeKeyMonitor (CGEventTap),
                                  VolumeHUD, LoginItemController, BuildInfo
```

---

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

---

## Quick start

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

### Working in Xcode instead

```bash
brew install xcodegen
make xcodeproj                              # generates VolumeEQ/VolumeEQ.xcodeproj
open VolumeEQ/VolumeEQ.xcodeproj
```

Then open *Signing & Capabilities*, pick your team (or set `DEVELOPMENT_TEAM` in `project.yml`) and run the
**VolumeEQ** scheme. You can also open `VolumeEQKit/Package.swift` directly in Xcode to work on the engine and
run its tests.

### Make it yours

1. Bundle ID: `com.fourtv.volumeeq` (`VolumeEQ/Resources/Info.plist`, `VolumeEQ/project.yml`; the Makefile and
   scripts read it from the plist). Changing it resets the macOS permissions; settings saved under the previous ID
   (`com.example.VolumeEQ`) are copied over once on first launch (`SettingsStore.legacyDomain`).
2. Signing: `make app` signs with the shared local identity from `../_cert` (see `../_cert/README.md`), so
   permissions survive rebuilds. `SIGN_IDENTITY=- make app` forces ad-hoc; `make signing-cert` checks the identity.

---

## Implementation notes

What isn't obvious from the code. The [Architecture](#architecture) section has the big picture.

**Devices** (`AudioDevices`)
* Volume uses the *virtual main* selectors (`kAudioHardwareServiceDeviceProperty_VirtualMainVolume` / `…Balance`)
  through the normal `AudioObject*` API (the old `AudioHardwareService*` functions are deprecated), then the
  main-element and per-channel `VolumeScalar`.
* HDMI/DisplayPort and some USB outputs have no volume control. VolumeEQ applies a software volume in the output tap
  instead, and with *Settings → General → Volume keys* (Accessibility permission) it takes over the volume keys only
  while such a device is the default output (1/16 steps, Shift-Option 1/64), with its own HUD.
* VolumeEQ's private aggregate devices appear in its own device list; `AudioSystem.internalDeviceUIDPrefix` hides them.

**Permission** ("System Audio Recording")
* Needs `NSAudioCaptureUsageDescription`; macOS asks the first time a tap is created (*Privacy & Security → Screen &
  System Audio Recording → System Audio Recording Only*). There is no public status API: `AudioCapturePermission`
  uses the `TCCAccessPreflight` SPI and reports `.unknown` without it. No taps are created while it is `.denied`,
  because a muted-when-tapped app would go silent.
* The grant is tied to the code signature, so `bundle-app.sh` signs with the shared identity from `../_cert`
  (ad-hoc builds lose it on every rebuild). `volumectl` asks on behalf of your terminal app.

**Finding apps** (`AudioAppResolver`)
* Browsers and Electron apps play from helper processes, Safari through `com.apple.WebKit.GPU`. Each process is
  attributed to an owner: a regular app → the *responsible* PID (`responsibility_get_pid_responsible_for_pid` SPI)
  → a bundle-ID prefix (`com.google.Chrome.helper` → `com.google.Chrome`) → the enclosing `.app` bundle → the
  process's own bundle.
* Apps stay listed for 60 s after `kAudioProcessPropertyIsRunningOutput` goes false.

**Tap pipeline** (`ProcessTap`, `StereoBufferBridge`, `TapCoordinator`)
* `CATapDescription(stereoMixdownOfProcesses:)`, private, `muteBehavior = .mutedWhenTapped` (`.unmuted` for the
  listen-only meter taps) → private aggregate device (main sub-device = the output, tap list with drift
  compensation, tap auto-start) → `AudioDeviceCreateIOProcIDWithBlock` with a nil queue, so the block runs on the
  HAL I/O thread.
* In the aggregate's input, the tap's channels come after the output device's own input channels.
* Teardown order: `AudioDeviceStop` → `AudioDeviceDestroyIOProcID` → `AudioHardwareDestroyAggregateDevice` →
  `AudioHardwareDestroyProcessTap`.
* When an app spawns or loses helper processes, the tap is updated in place through `kAudioTapPropertyDescription`;
  a rebuild is the fallback. Changing an app's output device rebuilds its tap.
* Output EQ per device: `CATapDescription(excludingProcesses:deviceUID:stream:)` with `isMixdown`, excluding
  VolumeEQ itself and every app with its own tap. Per-app chains append their output device's chain (EQ, software
  volume), so each app is processed exactly once.

**Real time** (`AudioProcessor`, `BandAnalyzer`): nothing on the I/O thread allocates, logs, blocks or calls into
the Objective-C/Swift runtime. Parameters arrive through a preallocated mailbox guarded by `os_unfair_lock_trylock`.

**App**
* `StatusItemController` (an `NSStatusItem` plus a borderless `NSPanel` hosting SwiftUI) replaces `MenuBarExtra`,
  which closes whenever another window takes focus. The entry point is plain AppKit (`VolumeEQMain`), because
  SwiftUI's `App` lifecycle opens a placeholder window. EQ editors and Settings are AppKit-managed windows
  (`WindowPresenter`).
* Timers run in `RunLoop.Mode.common`, so meters keep moving while a slider is dragged.
* The output EQ editor follows the current output device (`EditorSubject.currentOutput`): when the output
  changes, the open window switches to that device's EQ, pan and spectrum, title included. Each device keeps its
  own EQ.
* The EQ editor (always dark) shows the analyzer of every tap that carries its audio. For an output device that is
  the output tap or its listen-only monitor plus each app with its own tap on that device, merged band by band.
  Each processor's analyzer is read once per tick and shared, because reading resets it. `SpectrumDisplay` adds the
  ballistics: bands fall at 30 dB/s; the max and min traces hold for 2 s, then move at 10 dB/s; silence doesn't
  count towards the min trace or the MIN readout.
* An app with its own tap applies its output device's balance too: `ProcessorParameters.combinedBalance` turns the
  two into one balance plus a gain.
* `SettingsStore` keeps JSON in UserDefaults (writes debounced 400 ms). Per-app settings are keyed by bundle ID and
  stored only when they differ from the defaults; device settings are keyed by device UID.
* Only one VolumeEQ runs, since two would both tap the same apps (`SingleInstanceLock`):
  * `LSMultipleInstancesProhibited`: opening the app again (Finder, Spotlight, `open -n`) reaches the running copy,
    which shows its panel.
  * A file lock with a fixed name (`$TMPDIR/VolumeEQ.lock`) catches every other way (another copy, the binary run
    directly, `swift run`): the second process asks the running one to show its panel and exits.
  * A copy with the old bundle ID (`com.example.VolumeEQ`) is asked to quit, and forced after 5 s; the new copy also
    holds the old lock name, so an old copy started later exits.

---

## Opening the panel from other apps

VolumeEQ handles `volumeeq://panel` URLs. Each one toggles the menu bar panel, and VolumeEQ starts first if it isn't
running:

```sh
open "volumeeq://panel"                                   # under the menu bar icon
open "volumeeq://panel?rect=3528,6,126,38&edge=bottom"    # beside a button on a dock / bar
```

- `rect` is the caller's button, as `x,y,width,height` in AppKit screen coordinates (points, origin at the
  bottom-left of the main screen).
- `edge` is the screen edge the caller sits on (`top`, `bottom`, `left` or `right`). The panel opens away from it:
  above a bottom bar, growing upwards, or beside a left or right bar. Without `edge`, the nearest screen edge is used.
- A click on the caller's button while the panel is open closes it, so the button works as a toggle.

`volumeeq://equalizer` opens the current output device's equalizer editor, and
`volumeeq://equalizer?app=<bundle ID>` (for example `com.spotify.client`) an app's.

AppBar's Volume widget (`../appBar`) shows a small arrow for this when VolumeEQ is installed. The code is in
`Support/PanelRequest.swift` (parsing and placement) and `StatusItemController.handle(_:)`.

## Distribution

| Channel | Viable? | Why |
| --- | --- | --- |
| **Developer ID + notarization** (website, Homebrew cask) | ✅ recommended | Hardened runtime, no sandbox; private SPI used for app grouping/permission status is acceptable outside the App Store. |
| Mac App Store | ⚠️ not as-is | Requires App Sandbox and forbids private SPI (`responsibility_get_pid_responsible_for_pid`, TCC preflight). Process taps under the sandbox are untested here. |

`make release` builds `release/VolumeEQ-<version>.zip` and `.dmg` signed with the local identity from `../_cert`.
They run on this Mac; other Macs need right-click → Open, because the certificate is only trusted here. For
public builds, sign with a Developer ID and notarize by hand until `release.sh` does it ([TODO.md](TODO.md), phase 7):

```bash
SIGN_IDENTITY="Developer ID Application: Your Company (TEAMID)" make app
ditto -c -k --keepParent build/VolumeEQ.app build/VolumeEQ.zip
xcrun notarytool submit build/VolumeEQ.zip --keychain-profile "notary" --wait
xcrun stapler staple build/VolumeEQ.app
```

---

## Troubleshooting

See what the taps are doing: start/stop/errors, plus each tap's input → output peak every 5 s. An input of
"silent" while the app plays means no audio is arriving. Use the full path, because in zsh `log` is a shell builtin:

```bash
/usr/bin/log stream --level info --predicate 'subsystem BEGINSWITH "VolumeEQ"'
/usr/bin/log show --last 30m --predicate 'subsystem BEGINSWITH "VolumeEQ"'     # persisted start/stop/errors
```

| Symptom | Cause / fix |
| --- | --- |
| App goes silent as soon as you touch its slider | Permission not granted, so the tap delivers silence while the app is muted. Grant System Audio Recording, or `tccutil reset AudioCapture com.fourtv.volumeeq` and retry. VolumeEQ removes taps when it detects `.denied`. |
| Permission prompt after every rebuild | Ad-hoc signature. Check `make signing-cert`; `make app` should print "Signing with identity: AppBar Local Signing". |
| "No audio reached VolumeEQ for 5 s…" under an app | The watchdog removed a silent tap (permission missing). Grant it, then move the app's slider to retry. |
| Music app (e.g. Spotify) pauses a few seconds after you press play or move a slider | Usually **not** VolumeEQ: connected Bluetooth headphones with a wear sensor / Speak-to-Chat send an AVRCP *Pause* while not worn. Check the sender with `/usr/bin/log show --last 10m --predicate 'process == "mediaremoted" AND eventMessage CONTAINS "command = Pause"' \| grep -o "SenderBundleIdentifier = <[^>]*>"`; `com.apple.bluetoothd` means the headphones. Disconnect them or turn off their auto-pause. |
| Volume keys do nothing / macOS shows its own HUD | Keys are only taken over while the default output has no volume control. Check *Settings → Volume Keys* and Accessibility permission. |
| `volumectl tap` meter says "silent" | Your terminal app lacks System Audio Recording permission. |
| App not listed | It only appears while playing (plus 60 s), or if it has saved settings. Check `volumectl processes`. |
| Browser tab audio listed under a helper name | No owner rule matched (see [Finding apps](#implementation-notes)); extend `AudioAppResolver.owningApplication`. |
| Volume slider disabled for a device | The device has no hardware volume control (common for HDMI/DisplayPort). |
| `swift test`: "plugin for module 'TestingMacros' not found" | Use `make test` (adds the CLT plugin path). |
| "plugin for module 'SwiftUIMacros' not found" | You used `@State` in a Command-Line-Tools build. See [Requirements](#requirements). |
| Crackles under heavy load | Increase the aggregate's buffer size; make sure nothing allocates in `AudioProcessor.process`. |

---

## Plan

Known bugs, refactoring, tests and new features are planned in [TODO.md](TODO.md).

---

## References

* Apple: [Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)
  and the headers `CoreAudio/AudioHardwareTapping.h`, `CoreAudio/CATapDescription.h`, `CoreAudio/AudioHardware.h`
* [AudioCap](https://github.com/insidegui/AudioCap): minimal process-tap sample (permission handling, tap → aggregate)
* [BackgroundMusic](https://github.com/kyleneideck/BackgroundMusic) and [eqMac](https://github.com/bitgapp/eqMac): the
  HAL-driver approach, for comparison
* Robert Bristow-Johnson: [Audio EQ Cookbook](https://www.w3.org/TR/audio-eq-cookbook/)
* [AutoEq](https://github.com/jaakkopasanen/AutoEq): headphone correction profiles
* Feature inspiration: [SoundSource](https://rogueamoeba.com/soundsource/) by Rogue Amoeba
