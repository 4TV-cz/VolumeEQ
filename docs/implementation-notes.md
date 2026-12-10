# Implementation notes

[← Documentation](index.md) · [VolumeEQ](../README.md)

What isn't obvious from the code. [Architecture](architecture.md) has the big picture.

## Devices (`AudioDevices`)
* Volume uses the *virtual main* selectors (`kAudioHardwareServiceDeviceProperty_VirtualMainVolume` / `…Balance`)
  through the normal `AudioObject*` API (the old `AudioHardwareService*` functions are deprecated), then the
  main-element and per-channel `VolumeScalar`.
* HDMI/DisplayPort and some USB outputs have no volume control. VolumeEQ applies a software volume in the output tap
  instead, and with *Settings → General → Volume keys* (Accessibility permission) it takes over the volume keys only
  while such a device is the default output (1/16 steps, Shift-Option 1/64), with its own HUD.
* VolumeEQ's private aggregate devices appear in its own device list; `AudioSystem.internalDeviceUIDPrefix` hides them.

## Permission ("System Audio Recording")
* Needs `NSAudioCaptureUsageDescription`; macOS asks the first time a tap is created (*Privacy & Security → Screen &
  System Audio Recording → System Audio Recording Only*). There is no public status API: `AudioCapturePermission`
  uses the `TCCAccessPreflight` SPI and reports `.unknown` without it. No taps are created while it is `.denied`,
  because a muted-when-tapped app would go silent.
* The grant is tied to the code signature, so `bundle-app.sh` signs with the shared identity from `../_cert`
  (ad-hoc builds lose it on every rebuild). `volumectl` asks on behalf of your terminal app.

## Finding apps (`AudioAppResolver`)
* Browsers and Electron apps play from helper processes, Safari through `com.apple.WebKit.GPU`. Each process is
  attributed to an owner: a regular app → the *responsible* PID (`responsibility_get_pid_responsible_for_pid` SPI)
  → a bundle-ID prefix (`com.google.Chrome.helper` → `com.google.Chrome`) → the enclosing `.app` bundle → the
  process's own bundle.
* Apps stay listed for 60 s after `kAudioProcessPropertyIsRunningOutput` goes false.

## Tap pipeline (`ProcessTap`, `StereoBufferBridge`, `TapCoordinator`)
* `CATapDescription(stereoMixdownOfProcesses:)`, private, `muteBehavior = .mutedWhenTapped` (`.unmuted` for the
  listen-only meter taps) → private aggregate device (main sub-device = the output, tap list with drift
  compensation, tap auto-start) → `AudioDeviceCreateIOProcIDWithBlock` with a nil queue, so the block runs on the
  HAL I/O thread.
* In the aggregate's input, the tap's channels come after the output device's own input channels.
* Teardown order: `AudioDeviceStop` → `AudioDeviceDestroyIOProcID` → `AudioHardwareDestroyAggregateDevice` →
  `AudioHardwareDestroyProcessTap`.
* When an app spawns or loses helper processes, the tap is updated in place through `kAudioTapPropertyDescription`;
  a rebuild is the fallback. Changing an app's output device rebuilds its tap.
* The stereo mixdown averages *all* channels of the device the app plays to, so stereo on an 8-channel interface
  arrives at a quarter of its level (−12 dB). If that device's first output stream has more than two channels, the
  tap is bound to the device instead (`CATapDescription(processes:deviceUID:stream:)`, no mixdown) and delivers the
  device's own format; `StereoBufferBridge` reads the device's stereo pair and mixes any other channels into both
  sides at −3 dB. Such a tap hears only that one device, so it is used only while the app plays to the default
  output and nowhere else (`AudioApp.multichannelSource`); otherwise the mixdown follows the app anywhere.
* Output EQ per device: `CATapDescription(excludingProcesses:deviceUID:stream:)` with `isMixdown` (device format
  above two channels), excluding
  VolumeEQ itself and every app with its own tap. Per-app chains append their output device's chain (EQ, software
  volume), so each app is processed exactly once.

## Real time (`AudioProcessor`, `BandAnalyzer`)

Nothing on the I/O thread allocates, logs, blocks or calls into the Objective-C/Swift runtime. Parameters arrive
through a preallocated mailbox guarded by `os_unfair_lock_trylock`.

## App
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
