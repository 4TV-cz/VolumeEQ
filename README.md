# VolumeEQ

A native macOS menu bar app for **per-app volume, per-app equalizers, per-app output routing and system-wide EQ**,
written in Swift / SwiftUI on top of Core Audio. No Electron, no kernel extension, no audio driver to install.

Feature inspiration: [Rogue Amoeba SoundSource](https://rogueamoeba.com/soundsource/). This is an independent
project; it does not reuse any SoundSource code, assets or branding. `VolumeEQ` is a working name.

> **How it works in one sentence:** for every app you adjust, VolumeEQ creates a Core Audio *process tap*
> (macOS 14.2+) that mutes the app at the source, pulls its audio into a private aggregate device, runs it
> through our DSP chain (gain → EQ → balance → limiter) and plays it on the output device you picked.

---

## Contents

1. [Status](#status)
2. [Feature map (SoundSource → VolumeEQ)](#feature-map)
3. [Architecture](#architecture)
4. [Repository layout](#repository-layout)
5. [Requirements](#requirements)
6. [Quick start](#quick-start)
7. [Integration guide — step by step](#integration-guide)
8. [Distribution](#distribution)
9. [Troubleshooting](#troubleshooting)
10. [Roadmap](#roadmap)
11. [References](#references)

---

## Status

| Area | State |
| --- | --- |
| Device layer (list, default device, volume, mute, balance, sample rate, change listeners) | ✅ verified against real hardware via `volumectl` |
| DSP (EQ, automatic preamp headroom, presets, AutoEq import, smoothed gain, balance, soft limiter, meters) | ✅ 34 unit tests |
| Per-app process discovery and grouping (helpers, WebKit, background agents → owning app) | ✅ verified with `volumectl apps` |
| **Output EQ per device** (device-scoped tap) | ✅ **verified end-to-end** with real audio (44.1 kHz interface, auto preamp, no clipping) |
| Per-app taps (volume, mute, boost to 200 %, EQ, balance, output routing) | 🟡 implemented; **first end-to-end run pending** ([Step 5](#step-5--per-app-audio-pipeline-process-taps)) |
| Software volume + volume keys for outputs without volume control | 🟡 implemented; needs a run with an HDMI/DisplayPort output |
| Silence watchdog, sample-rate tracking, sleep/wake & coreaudiod-restart recovery | ✅ implemented (watchdog logic unit-tested) |
| Menu bar UI, meters, EQ editor, custom presets, settings, persistence, launch at login | ✅ app builds, bundles, launches |
| Everything in the [Roadmap](#roadmap) | ⏳ planned |

---

## Feature map

| SoundSource feature | VolumeEQ approach | Core API | Status |
| --- | --- | --- | --- |
| Per-app volume & mute | Process tap + gain in DSP chain | `AudioHardwareCreateProcessTap`, `CATapDescription` | 🟡 |
| Boost above 100 % | Gain up to 4× (UI: 200 %) + soft limiter | `AudioProcessor` | 🟡 |
| Per-app output routing | Aggregate device whose main sub-device is the chosen output | `AudioHardwareCreateAggregateDevice` | 🟡 |
| Per-app 10-band EQ + preamp | Biquad cascade (RBJ cookbook) | `AudioDSP` | 🟡 |
| System-wide EQ | **Output EQ per device**: device-scoped tap excluding own process and per-app-tapped apps | `CATapDescription(excludingProcesses:deviceUID:stream:)` + `isMixdown` | ✅ |
| Output / input device switching, volume, mute | HAL default-device + volume properties | `kAudioHardwarePropertyDefault*Device`, `VirtualMainVolume` | ✅ |
| Balance (device & per-app) | `VirtualMainBalance` / DSP balance | HAL / `AudioProcessor` | ✅ / 🟡 |
| Sample rate per device | `kAudioDevicePropertyNominalSampleRate` | HAL | ✅ API, ⏳ UI |
| Activity indicator / recent-noise list | `kAudioProcessPropertyIsRunningOutput` + 60 s retention | HAL | ✅ |
| Level meters | Stereo L/R segmented meters (green < −20, yellow < −6, red ≤ 0 dBFS; 30 Hz, 20 dB/s release): `AudioProcessor.consumeMeters()` → `LevelMeters` → `StereoLevelMeter` | — | ✅ (output + adjusted apps) |
| Audio Unit effects per app / system | Host AUv3 in the IOProc | `AVAudioUnitComponentManager`, `AUAudioUnit` | ⏳ |
| Headphone EQ | Import AutoEq `ParametricEQ.txt` profiles (any number of PK/LS/HS/LP/HP bands) as a device or app EQ | `AutoEqImport` | ✅ |
| EQ presets: custom | Save / apply / delete your own presets (any band layout) | `CustomPreset` | ✅ |
| Clipping protection | Automatic preamp = −(largest boost of the curve); soft limiter as a last resort | `EqualizerSettings.effectivePreamp` | ✅ |
| Output groups / multi-output | Stacked aggregate device with drift compensation | `kAudioAggregateDeviceIsStackedKey` | ⏳ |
| AirPlay per app | Route tap to AirPlay HAL device | HAL | ⏳ (research) |
| Keyboard shortcuts | Global hotkeys | Carbon `RegisterEventHotKey` / KeyboardShortcuts pkg | ⏳ |
| Volume keys for HDMI/DisplayPort ("super volume keys") | Software volume in the device tap + media-key `CGEventTap` + on-screen HUD | `VolumeKeyMonitor`, Accessibility | 🟡 |
| Shortcuts app actions | App Intents | `AppIntent`, `AppShortcutsProvider` | ⏳ |
| Quick configs / profiles | Snapshot of all settings, keyed by device/location | `SettingsStore` | ⏳ |
| Per-device max volume, nicknames, icons, preferred order | Per-device-UID settings + listeners | HAL | ⏳ |
| Launch at login | `SMAppService.mainApp` | ServiceManagement | ✅ |

---

## Architecture

```
┌──────────────────────────── VolumeEQ.app (SwiftUI, LSUIElement) ────────────────────────────┐
│  MenuBarExtra ─ MenuBarContentView ─ AppRowView ─ EqualizerView ─ SettingsView              │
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
     tap input ─▶ preamp ─▶ app EQ ─▶ system EQ ─▶ volume/balance (smoothed) ─▶ soft limiter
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
  never touch the HAL, routing changes rebuild one tap, removals fade to neutral and are torn down after 3 s.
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
├── Makefile                      make build | test | cli | app | run | xcodeproj | clean
├── scripts/bundle-app.sh         SwiftPM build → signed build/VolumeEQ.app (no Xcode needed)
│                                 (signs with the shared identity from ../_cert)
│
├── VolumeEQKit/                  ── Project 1: engine (Swift package)
│   ├── Package.swift
│   ├── Sources/
│   │   ├── AudioDevices/         HAL wrappers: AudioObject, AudioDevice, AudioSystem, listeners, errors
│   │   ├── AudioDSP/             Biquad, EqualizerSettings (auto preamp), EqualizerPreset, AutoEqImport,
│   │   │                         AudioProcessor (+ meters), Decibels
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
        ├── VolumeEQApp.swift     @main, MenuBarExtra
        ├── Model/                MixerModel, AppAudioSettings (+ OutputDeviceSettings, CustomPreset,
        │                         SettingsStore), LevelMeters
        ├── Views/                MenuBarContentView, AppRowView, EqualizerView, VerticalSlider,
        │                         ResponseCurveView, SettingsView
        └── Support/              WindowPresenter, VolumeKeyMonitor (CGEventTap), VolumeHUD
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
make test                                   # 43 tests (Swift Testing)

# 2. Poke at the engine from the terminal (read-only commands)
swift run --package-path VolumeEQKit volumectl devices
swift run --package-path VolumeEQKit volumectl apps
swift run --package-path VolumeEQKit volumectl eq "Bass Boost"

# 3. Build, sign and launch the menu bar app
make run                                    # → build/VolumeEQ.app (ad-hoc signed)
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

1. Rename: replace `VolumeEQ` / `com.example.VolumeEQ` in `VolumeEQ/Resources/Info.plist`,
   `VolumeEQ/project.yml` and `scripts/bundle-app.sh` (and `AudioSystem.internalDeviceUIDPrefix`).
2. Signing: `make app` signs with the shared local identity from `../_cert` (see `../_cert/README.md`), so
   permissions survive rebuilds. `SIGN_IDENTITY=- make app` forces ad-hoc; `make signing-cert` checks the identity.

---

## Integration guide

Work through these steps in order. Each step says what to integrate, which APIs are involved, where the code
lives and how to verify it before moving on.

### Step 1 — Device layer (Core Audio HAL)

**Goal:** list devices, read/set default output & input, read/set volume, mute, balance, sample rate, and get
notified about changes.

* **APIs:** `AudioObjectGetPropertyData` / `SetPropertyData` / `AddPropertyListenerBlock`,
  `kAudioHardwarePropertyDevices`, `kAudioHardwarePropertyDefaultOutputDevice`,
  `kAudioHardwarePropertyDefaultInputDevice`, `kAudioHardwarePropertyDefaultSystemOutputDevice`,
  `kAudioDevicePropertyStreamConfiguration`, `kAudioDevicePropertyVolumeScalar`, `kAudioDevicePropertyMute`,
  `kAudioDevicePropertyNominalSampleRate`, and the *virtual main* selectors
  `kAudioHardwareServiceDeviceProperty_VirtualMainVolume` / `…VirtualMainBalance`.
* **Code:** `VolumeEQKit/Sources/AudioDevices/`.
* **Gotchas:**
  * Use `VirtualMainVolume` first. It is what the Sound menu and volume keys drive, and it keeps channel
    balance. The old `AudioHardwareService*` functions are deprecated; the HAL now answers these selectors through
    the normal `AudioObject*` API. Fall back to main-element, then per-channel `VolumeScalar`.
  * Many devices (HDMI, DisplayPort, some USB interfaces) have **no** hardware volume. The UI disables the slider.
    Software volume for those is a roadmap item.
  * Hide this app's own private aggregate devices from pickers (`AudioSystem.internalDeviceUIDPrefix`).
* **Verify:** `volumectl devices`, `volumectl volume output`, `volumectl volume output 40`, `volumectl mute output toggle`,
  `volumectl default output <UID>`.

### Step 2 — DSP engine

**Goal:** a real-time-safe stereo chain: preamp → N biquads → smoothed gain/balance → soft limiter.

* **Code:** `VolumeEQKit/Sources/AudioDSP/`.
  * `BiquadCoefficients`: RBJ Audio-EQ-Cookbook peaking, low/high shelf, low/high pass, plus
    `magnitude(at:)` for drawing curves.
  * `EqualizerSettings`: 10-band graphic layout (32 Hz … 16 kHz, Q ≈ 1.41, ±12 dB), preamp, `responseDB(at:)`.
  * `EqualizerPreset`: built-in presets.
  * `AudioProcessor`: the chain. Control thread calls `update(_:)`; the I/O thread calls `process(left:right:frameCount:)`.
* **Rules for anything that runs in `process`:** no allocation, no locks other than `trylock`, no Objective-C/Swift
  runtime calls (no `print`, no array appends, no class allocation), no I/O.
* **Verify:** `make test`; `volumectl eq "Vocal Booster" 44100`.

### Step 3 — Permission ("System Audio Recording")

**Goal:** the app is allowed to tap other apps' audio.

* `Info.plist` must contain **`NSAudioCaptureUsageDescription`** (already in `VolumeEQ/Resources/Info.plist`).
* The system prompt appears the first time a tap is created. Users manage it in *System Settings → Privacy &
  Security → Screen & System Audio Recording → System Audio Recording Only*.
* There is no public API to query the status. `AudioCapturePermission` uses the TCC framework's `TCCAccessPreflight`
  SPI via `dlopen` and reports `.unknown` if it is unavailable. `MixerModel` **refuses to create taps while the status is
  `.denied`**, because a muted-when-tapped app would otherwise go silent.
* The grant is tied to the **code signature**. With ad-hoc signing every rebuild looks like a new app. `bundle-app.sh`
  therefore signs with the shared identity from `../_cert/signing-cert.sh identity` (one self-signed certificate for
  all local apps; each app still has its own permissions).
* Reset during testing: `tccutil reset AudioCapture com.example.VolumeEQ`.
* For CLI experiments the permission is requested on behalf of your **terminal app** (Terminal, iTerm, …).

### Step 4 — Discover audio apps

**Goal:** know which apps are producing audio and which process objects belong to each.

* **APIs (macOS 14+):** `kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyPID`,
  `kAudioProcessPropertyBundleID`, `kAudioProcessPropertyIsRunningOutput`,
  `kAudioHardwarePropertyTranslatePIDToProcessObject`.
* **Grouping** (`AudioAppResolver`): browsers and Electron apps play from helper processes, and Safari plays through
  `com.apple.WebKit.GPU`. Each process is attributed to an owning app by:
  1. the process itself being a regular app,
  2. the *responsible* PID (`responsibility_get_pid_responsible_for_pid`, private SPI looked up with `dlsym`),
  3. a bundle-ID prefix match (`com.google.Chrome.helper` → `com.google.Chrome`),
  4. the process's own bundle.
* **Code:** `AudioTaps/AudioProcess.swift`, `AudioTaps/AudioApp.swift`. `MixerModel` listens to the process list and
  to each process's `IsRunningOutput`, and keeps apps listed for 60 s after they go quiet.
* **Verify:** play something in Music, a browser tab and a Chrome/Electron app, then run `volumectl apps`.

### Step 5 — Per-app audio pipeline (process taps)

**Goal:** capture one app, process it, play it back, with the original muted.

1. Build a `CATapDescription(stereoMixdownOfProcesses: processObjectIDs)` with `uuid`, `isPrivate = true` and
   `muteBehavior = .mutedWhenTapped`, then call `AudioHardwareCreateProcessTap`.
2. Create a **private aggregate device** with `AudioHardwareCreateAggregateDevice`:
   main sub-device = target output UID, `kAudioAggregateDeviceTapListKey = [[uid: tap UUID, drift: true]]`,
   `kAudioAggregateDeviceTapAutoStartKey = true`.
3. Read the aggregate's nominal sample rate and recompute coefficients (`processor.setSampleRate`).
4. `AudioDeviceCreateIOProcIDWithBlock(…, queue: nil, …)` (nil means the block runs directly on the HAL real-time
   thread), then `AudioDeviceStart`.
5. In the IOProc (`StereoBufferBridge`): the tap's channels come **after** the output device's own input channels
   (matters for audio interfaces that also have inputs). Read them into stereo scratch
   buffers, run `AudioProcessor`, then write L/R to the first two output channels (mono devices get L+R, extra
   channels get silence).
6. Teardown in reverse order: `AudioDeviceStop` → `AudioDeviceDestroyIOProcID` → `AudioHardwareDestroyAggregateDevice`
   → `AudioHardwareDestroyProcessTap`.
7. When an app spawns or loses helper processes, update the tap in place by setting `kAudioTapPropertyDescription`
   (`ProcessTap.updateTarget`); fall back to a rebuild.

* **Code:** `AudioTaps/ProcessTap.swift`, `AudioTaps/StereoBufferBridge.swift`, `AudioTaps/TapCoordinator.swift`.
* **Verify (first end-to-end run, do this next):**
  ```bash
  swift run --package-path VolumeEQKit volumectl apps                     # find a playing app's bundle ID
  swift run --package-path VolumeEQKit volumectl tap com.spotify.client --volume 30
  swift run --package-path VolumeEQKit volumectl tap com.apple.Music --eq "Bass Boost"
  swift run --package-path VolumeEQKit volumectl tap com.apple.Music --device <other output UID>
  ```
  Expected: the volume/EQ change is audible, a peak meter prints every second, and Ctrl-C restores normal playback.
  If the meter reports silence, grant your terminal app System Audio Recording permission.

### Step 6 — Routing, output EQ and software volume

* **Per-app routing:** the aggregate's main sub-device is the chosen output. Changing it rebuilds the tap
  (`TapCoordinator` compares `outputDeviceUID`). If the chosen device disappears, `MixerModel` falls back to the
  default output.
* **Output EQ per device:** each output device has its own `OutputDeviceSettings` (EQ, software volume), stored by
  device UID, so switching from speakers to headphones switches the EQ too. One route keyed
  `TapCoordinator.systemKey` uses `CATapDescription(excludingProcesses: [own process] + per-app-tapped processes,
  deviceUID: defaultOutput, stream: 0)` with `isMixdown = true`, so it only captures audio going to that device
  (falls back to a global tap if the HAL rejects it). Per-app chains append their output device's chain themselves,
  so every app is processed exactly once.
* **Software volume:** for devices with no volume control (`canSetVolume == false`, typical for HDMI/DisplayPort
  monitors) the output slider drives a gain stage in the device tap. With *Settings → Volume Keys* on (Accessibility
  permission), `VolumeKeyMonitor` swallows the volume/mute keys **only while such a device is the default output**,
  adjusts in 1/16 steps (Shift-Option: 1/64) and shows `VolumeHUD`. Other devices stay with macOS.
* **Verify:** enable the output EQ with an extreme preset (for example *Treble Reducer*) while two apps play, then
  give one of them its own volume. Both should stay equalized, neither doubled. Switch the default output to the
  monitor and press the volume keys.

### Step 7 — UI and state

* Menu bar panel (`StatusItemController`: an `NSStatusItem` plus a borderless, translucent `NSPanel` hosting SwiftUI):
  output/input pickers and sliders, output EQ with preset dropdown, per-app rows (mute, 0–200 % slider with a snap at
  100 %, expandable output picker, balance, EQ toggle, reset), stereo meters. It replaces SwiftUI's `MenuBarExtra`,
  which always closes when another window takes focus: *Settings → Keep the menu panel open while an equalizer editor
  is open* (default on) keeps it up next to the EQ editor. The app uses a plain AppKit entry point (`VolumeEQMain`),
  because SwiftUI's `App` lifecycle would open a placeholder window at launch.
* EQ editor and Settings open as AppKit-managed windows (`WindowPresenter`), so this `LSUIElement` app controls
  activation itself.
* Persistence: `SettingsStore` (UserDefaults, JSON). Per-app settings are keyed by bundle ID and only stored when they
  differ from defaults.
* **Verify:** `make run`, change an app's volume, quit and relaunch. The setting should be restored and the tap recreated
  as soon as the app plays.

### Step 8 — Hardening checklist (before calling it 1.0)

- [x] Follow the output device's **sample rate changes** (`ProcessTap` listens to the aggregate's nominal rate and
      recomputes coefficients).
- [x] Rebuild everything after **sleep/wake** and on `kAudioHardwarePropertyServiceRestarted` (`coreaudiod` restart).
- [x] **Silence watchdog**: remove taps that only receive silence while the app plays (`SilenceWatchdog`).
- [x] Coalesce `SettingsStore` writes (400 ms) and process-list reloads (150 ms).
- [ ] Test **device hot-plug** (Bluetooth headphones connecting mid-playback, unplugging a USB interface).
- [ ] Measure and display the **added latency** (`kAudioDevicePropertyLatency`, safety offset, buffer size), and offer a
      buffer-size setting (`kAudioDevicePropertyBufferFrameSize`).
- [ ] Coefficient changes switch filters abruptly. Add a short crossfade or per-sample coefficient interpolation if
      zipper noise is audible while dragging EQ sliders.
- [ ] Unit-test `TapCoordinator` by putting `ProcessTap` behind a protocol and using a fake.
- [ ] Ensure denormals cannot slow the IOProc during silence (flush-to-zero or a tiny DC offset).

---

## Distribution

| Channel | Viable? | Why |
| --- | --- | --- |
| **Developer ID + notarization** (website, Homebrew cask) | ✅ recommended | Hardened runtime, no sandbox; private SPI used for app grouping/permission status is acceptable outside the App Store. |
| Mac App Store | ⚠️ not as-is | Requires App Sandbox and forbids private SPI (`responsibility_get_pid_responsible_for_pid`, TCC preflight). Process taps under the sandbox are untested here. |

Release steps (Developer ID):

```bash
SIGN_IDENTITY="Developer ID Application: Your Company (TEAMID)" make app
ditto -c -k --keepParent build/VolumeEQ.app build/VolumeEQ.zip
xcrun notarytool submit build/VolumeEQ.zip --keychain-profile "notary" --wait
xcrun stapler staple build/VolumeEQ.app
```

Then package as a DMG and add an updater (e.g. [Sparkle](https://sparkle-project.org)). An app icon
(`AppIcon.icns` in `Contents/Resources` + `CFBundleIconFile`, or an asset catalog in the Xcode project) is still to do.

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
| App goes silent as soon as you touch its slider | Permission not granted, so the tap delivers silence while the app is muted. Grant System Audio Recording, or `tccutil reset AudioCapture com.example.VolumeEQ` and retry. VolumeEQ removes taps when it detects `.denied`. |
| Permission prompt after every rebuild | Ad-hoc signature. Check `make signing-cert`; `make app` should print "Signing with identity: AppBar Local Signing". |
| "No audio reached VolumeEQ for 5 s…" under an app | The watchdog removed a silent tap (permission missing). Grant it, then move the app's slider to retry. |
| Music app (e.g. Spotify) pauses a few seconds after you press play or move a slider | Usually **not** VolumeEQ: connected Bluetooth headphones with a wear sensor / Speak-to-Chat send an AVRCP *Pause* while not worn. Check the sender with `/usr/bin/log show --last 10m --predicate 'process == "mediaremoted" AND eventMessage CONTAINS "command = Pause"' \| grep -o "SenderBundleIdentifier = <[^>]*>"`; `com.apple.bluetoothd` means the headphones. Disconnect them or turn off their auto-pause. |
| Volume keys do nothing / macOS shows its own HUD | Keys are only taken over while the default output has no volume control. Check *Settings → Volume Keys* and Accessibility permission. |
| `volumectl tap` meter says "silent" | Your terminal app lacks System Audio Recording permission. |
| App not listed | It only appears while playing (plus 60 s), or if it has saved settings. Check `volumectl processes`. |
| Browser tab audio listed under a helper name | Grouping fell through to step 4; extend `AudioAppResolver.owningApplication`. |
| Volume slider disabled for a device | The device has no hardware volume control (common for HDMI/DisplayPort). |
| `swift test`: "plugin for module 'TestingMacros' not found" | Use `make test` (adds the CLT plugin path). |
| "plugin for module 'SwiftUIMacros' not found" | You used `@State` in a Command-Line-Tools build. See [Requirements](#requirements). |
| Crackles under heavy load | Increase the aggregate's buffer size; make sure nothing allocates in `AudioProcessor.process`. |

---

## Roadmap

**Phase 1: make the core solid** (Steps 5–8 above)
end-to-end verification of per-app taps and volume keys, device hot-plug tests, latency display, app icon,
notarization pipeline.

**Phase 2: effects**
* Audio Unit hosting per app and system-wide: enumerate with `AVAudioUnitComponentManager`, instantiate
  `AUAudioUnit` (out-of-process for safety), call its `renderBlock` from the IOProc with pre-allocated buffers, show its
  UI via `requestViewController`.
* Preset export/import as JSON, renaming; a built-in browser for AutoEq profiles (imports already work).
* "Magic boost"-style loudness / dynamics for small speakers.

**Phase 3: devices and routing**
* Output groups: stacked aggregate devices (`kAudioAggregateDeviceIsStackedKey`) with drift compensation, system-wide
  or per app.
* Per-device settings: max volume, nickname, icon, preferred fallback order, sample-rate picker.
* "Bluetooth output only": keep headsets in high-quality A2DP by moving the default input elsewhere.
* AirPlay receivers per app (research the AirPlay HAL device and its data sources).

**Phase 4: automation and polish**
* Global keyboard shortcuts (per-app volume/mute, set default output/input, toggle mic mute).
* Shortcuts app actions with App Intents (get/set app volume, mute, set output, set effect parameter).
* Quick configs: named snapshots of all settings, switched manually or when a device appears.
* Per-app menu bar icons, compact mode, accent colours, onboarding for the permission.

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
