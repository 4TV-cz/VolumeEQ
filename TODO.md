# TODO — plan

All planned work in one place: known bugs, refactoring, tests, tooling and new features. The README and docs/ describe
only what exists. This plan comes from a full source review (2026-12-08) plus the SoundSource 6 comparison.

Work through the phases in order. Each item has a size (**S** < 2 h, **M** ≤ 1 day, **L** more) and a `file:line`
where it starts. **(verify)** means the problem follows from the code but hasn't been reproduced yet: confirm it
first.

---

## Phase 0 — Ship what's done

- [x] **S** Commit the uncommitted work on `feat/live-meters-menu-panel`: release tooling, the `volumeeq://panel` URL,
  the Settings sidebar, README + TODO (4 commits, 2026-12-08).
- [x] **M** Measure per-app processing with real audio (2026-12-08): a −40 dBFS test tone from `afplay` (grouped
  under iTerm2), tapped and routed to another device (Microsoft Teams Audio, which also has an input channel):
  - `volumectl tap … --volume 30` → −50.5 dBFS out, `--volume 50` → −46.0 dBFS (exact gain), with and without EQ.
  - Through the app (`MixerModel` → `TapCoordinator` → `ProcessTap`) with a saved 30 % + output-device setting:
    tap started in 18 ms, −40.0 → −50.5 dBFS.
  - Fixed: `volumectl tap` tapped its own process when it belonged to the same app (the terminal).
- [ ] **S** Listen: the tapped app's original sound is muted on the speakers, and the panel's per-app slider, EQ,
  output picker and reset behave. (A meter on the speakers can't prove the mute: taps see audio before it is
  muted.) Needs a person.
- [ ] **S** Verify software volume and the volume keys with an HDMI/DisplayPort output (the DELL U3818DW has no
  hardware volume). Needs a person.
- [x] **S** Bundle ID `com.fourtv.volumeeq` (was the placeholder `com.example.VolumeEQ`): Info.plist, `project.yml`,
  Makefile reads it from the plist. Settings are copied once from the old domain on first launch
  (`SettingsStore.legacyDomain`; verified). macOS asks for System Audio Recording (and Accessibility for the volume
  keys) again, and launch at login has to be switched on again.
- [ ] **M** Device hot-plug test: Bluetooth headphones connecting mid-playback, unplugging a USB interface while an
  app is processed. Needs a person.

## Phase 1 — Audible bugs

- [x] **S** **VolumeEQ froze: clicking the menu bar icon did nothing** (2026-12-09, after a day of running). Core Audio
  deadlock: Bluetooth headphones (WH-1000XM5) left headset mode (16 → 44.1 kHz), the HAL tore the old device down
  and called our listeners on the main queue with `dispatch_sync`, while the main thread, reacting to the device
  change, was creating a tap's aggregate device and waited for that same HAL lock. `AudioPropertyListener` now
  registers on a private queue and hands notifications on to the main queue asynchronously; handlers never run
  after `invalidate()`.
- [x] **M** **Multichannel outputs lost 12 dB when processed** (2026-12-10). On the Roland RC-505mk2 (one 8-channel
  stream) the system's stereo mixdown averages all channels, so stereo arrived at ×0.25: switching the Output EQ on
  made the speakers quieter, switching it off jumped back up 3 s later (when the tap stopped), and with the EQ off
  the meters, fed by the same mixdown, read 12 dB too low. Taps on devices with more than two channels now use the
  device's own format and read its stereo pair (`kAudioDevicePropertyPreferredChannelsForStereo`). Measured with a
  −50 dBFS tone: −62 before, −50.0 now, for the output tap, per-app taps and per-app routing to another device;
  2-channel devices are unchanged. Tests: `MultichannelTests`.
- [x] **S** **The output meter stood at the top (red) whatever played** (2026-12-10) on a WH-1000XM5 in headset mode: its
  driver reports its volume as 5.9e31 dB, and the output meter is scaled by the device volume. `hardwareOutputGain`
  now rejects values outside the device's range and lets the device convert its percentage instead (42 % = −18.5 dB).
  Only the meter was wrong, never the audio.
- [ ] **M** Channels beyond the stereo pair (surround, extra interface outputs) are mixed into left and right at
  −3 dB while VolumeEQ processes a multichannel device. Pass them through on their own channels instead, with the
  volume and mute applied.
- [ ] **S** An app that stays on a multichannel device while another device is the default output still gets the
  stereo mixdown, 12 dB too quiet (`AudioApp.multichannelSource`).
- [x] **M** Switching an EQ on made everything quieter: automatic headroom lowered the whole signal by the curve's
  largest boost (−7.1 dB for Bass Boost), so the mids and highs dropped instead of the bass rising. Now the preamp
  stays at 0 dB, a boost or cut changes only its own frequencies, and the peak limiter (release now 0.5 s) catches
  what would clip. Built-in presets carry no preamp. Tests: `bassBoostLeavesMidsAndHighsAlone`,
  `quietBassGetsTheFullBoost`, `loudBassIsLimitedNotClipped`.

- [x] **M** Clicks when an EQ band crosses 0 dB, the EQ is toggled or a preset is applied: all filter state was
  cleared whenever the number of active filters changed. Now every band keeps a fixed filter slot
  (`EqualizerSettings.processingCoefficients`), state is reset only on a sample-rate change, and a layout change
  (EQ on/off, different bands) crossfades over 10 ms (`AudioProcessor.crossfadeTime`). Tests:
  `GlitchFreeUpdateTests` (fail on the old code).
- [x] **S** The preamp changed in one step (auto preamp moves on every band drag). It is now part of the smoothed
  output gain.
- [ ] **S** A band's own coefficient change is still applied in one step: moving a band by 6 dB at once gives a
  step about 2.7× a normal sample step (measured on a 200 Hz tone, 1 kHz band). Interpolate the coefficients
  over a block, or crossfade like a layout change, if it's audible while dragging.
- [x] **M** Removing a per-app route played the app with *neutral* parameters for 3 s (on an HDMI output it jumped
  to 100 %), and the output tap stopped excluding it at once (heard twice: a device tap does see a process that
  another tap mutes, measured 2026-12-08). Routes now carry `drainParameters` (the output device's chain), draining
  processes stay excluded from output taps, and when the drain ends the output tap takes them back *before* the
  app's tap stops.
- [x] **S** A tap restart stopped the old tap before starting the new one (app heard unprocessed for 50–300 ms).
  Now the old one is muted, the new one started, then the old one stopped. Per-app routes are applied before
  output routes.
- [x] **S** A failed tap start was retried on every `apply` (every slider tick). Now an identical route is retried
  after 5 s, doubling up to 60 s; a changed route (other device) is tried at once.
- [x] **S** Device-list changes that only add or remove VolumeEQ's own aggregates triggered a full reload and
  reconcile. Now only a change in the visible devices does (`MixerModel.deviceListChanged`).
- [x] **S** Applying a built-in preset left auto preamp off after an AutoEq import or a manual preamp change, so
  "Bass Boost" ran into the soft clip. `apply(_:)` now turns automatic headroom on (the preset's preamp stays as the
  manual value).
- [x] **S** Auto preamp sampled the curve at 161 points and missed narrow peaks by up to 0.7 dB. It now also
  evaluates every band's centre frequency.
- [x] **M** The limiter was a per-channel tanh soft clip from −1 dBFS: at 200 % every peak distorted, and left
  and right differently. Now a stereo-linked peak limiter (no latency: instant attack, 25 ms hold, 80 ms release)
  keeps peaks at −1 dBFS with one gain; tanh stays behind it as a safety net. `LimiterTests` (fail on the old code).
- [x] **S** One NaN/Inf in filter state kept the tap outputting NaN, and denormals lingered after silence. Filter
  memory is now sanitized at the end of every block (`BiquadState.sanitize`).
- [x] **S** The IOProc found the tap's audio by channel arithmetic; it now finds the tap's stream by index.
  **Don't set `kAudioDevicePropertyIOProcStreamUsage` on the aggregate:** tried on 2026-12-08 to switch the device's
  own inputs off, it didn't remove the orange dot, and with the Roland USB interface the set call blocked the main
  thread and left coreaudiod unable to stop any tap until it was restarted. Removed.
- [ ] **L** Processing an app on an output device that has an input (USB/Bluetooth headset) shows the orange
  microphone indicator. Measured 2026-12-08 with "Microsoft Teams Audio" (1 in / 1 out): on while a tap runs, off
  for plain playback to that device and for taps on the built-in speakers; turning the device's inputs off for the
  IOProc doesn't help (the HAL still runs them) and can hang coreaudiod (see above). The HAL also asks TCC for
  *Microphone* access for such an aggregate; tccd refuses it without a prompt because `Info.plist` has no
  `NSMicrophoneUsageDescription` (seen in the tccd log with the Roland interface, auth reason 8). A fix needs an aggregate without the output device (tap only) plus
  a second IOProc on the device fed through a ring buffer, with drift handling. Check a real headset first.
- [x] **S** If the HAL rejected a device-scoped output tap, the fallback was a *global muting* tap. Now only
  listen-only meter taps fall back, and their later updates keep asking for the global form.
- [x] **M** No detection of a dead device: a sub-device that died without a device-list change left its app
  muted. `ProcessTap` now watches `kAudioDevicePropertyDeviceIsAlive` on the aggregate and the output device, stops
  itself (the app is audible again) and reports it; the coordinator shows the error and retries with backoff.
  Covered by `TapCoordinatorTests` with a fake session; the HAL side needs a device that really dies (Phase 0
  hot-plug test).
- [x] **S** The sample-rate listener was only on the aggregate and registered with `try?`. Now also on the output
  device, and failures are logged.
- [x] **S** If the output buffers were missing, the frame count was 0 and the watchdog saw silence. The frame
  count now comes from the tap input.
- [x] **S** Two copies could run at once after the bundle-ID change: the single-instance lock was named after the
  bundle ID. The lock now has a fixed name and also holds the legacy one. (On 2026-12-08 coreaudiod hung while two
  copies tapped Spotify; the cause turned out to be the stream-usage call above, which hung it again with one copy.)
- [x] **S** `ProcessTap.startIO` looked up the output device by enumerating all devices (`AudioSystem.device(uid:)`),
  reading the stream layout of every aggregate, our own mid-restart ones included; that read blocked the main thread.
  It now asks the system object (`kAudioHardwarePropertyTranslateUIDToDevice`), and `AudioSystem.devices()` skips
  our aggregates by UID before reading anything else from them.
- [ ] **M** Every HAL call runs on the main thread: when coreaudiod is slow (see above) the menu, the panel and
  quitting all freeze. Start and stop taps on a serial background queue and let the coordinator apply the results.

## Phase 2 — Data safety and app bugs

- [x] **M** One settings entry that failed to decode wiped *all* per-app settings, device EQs or presets. Now
  every entry is decoded on its own; unreadable ones are logged and dropped, and the stored data is first kept as
  `<key>.unreadable.<timestamp>`. Volume, balance and software volume are clamped; a preset without an id loads.
- [x] **S** The legacy-EQ migration deleted the old key before checking for a default output. Now it's deleted
  only once migrated (or deliberately dropped), and the migration runs on every device reload.
- [x] **S** Settings were JSON-encoded on every change and only flushed on `willTerminate`. Now they're encoded in
  `flush()`, which also runs when the panel or any window closes.
- [x] **S** `volumeeq://panel?rect=` accepted `nan`, `inf` and empty fields. It now needs exactly four finite
  numbers.
- [x] **M** Panel placement was only clamped along the bar. Now both axes are clamped (`PanelPlacement.anchor`),
  `StatusPanel.setFrame` keeps the panel inside the screen while its content grows, the apps list gets shorter on
  short screens, and the panel is placed again (or, for another app's button, closed) when the screens change.
  Covered by `PanelPlacementTests`; not yet tried on a real short screen or a bottom bar.
- [x] **S** A plain `volumeeq://panel` (no `rect`) from another app's button reopened the panel its own click just
  closed. The time-based toggle check now applies without a rect too.
- [ ] **S** **(verify)** After closing the panel VolumeEQ stays the active app with no key window, so keystrokes go
  nowhere (`StatusItemController.swift:112`). Give activation back to the previous app.
- [ ] **S** `WindowPresenter` keeps every window forever (`WindowPresenter.swift:35`): each EQ editor ever opened
  keeps observing the model, and the cached Settings window never re-reads the login item or permission state on
  reopen. Drop editors on close; refresh Settings when its window is shown.
- [ ] **S** **(verify)** Double-click to reset an EQ band likely never fires: the parent's tap gesture loses to the
  slider's drag gesture (`EqualizerView.swift:120`, `VerticalSlider.swift:39`). Move it into `VerticalSlider`.
- [x] **S** An open output EQ editor stayed on the device it was opened for when the output changed (reported
  2026-12-08). It now follows the current output (`EditorSubject`), title, pan and spectrum included; verified by
  switching RC-505 → MacBook Pro Speakers → RC-505 with the editor open.
- [x] **S** The EQ band binding getter had no bounds check and could crash when the band count changed (AutoEq
  import ↔ graphic preset). It now reads 0 for a band that is gone.
- [x] **S** The band analyzer capped at 32 bands but the app compared against the full count, so editor meters
  never moved for imports with more than 32 bands. The analyzer now always measures the 31 third-octave bands and
  each fader's meter reads the nearest one.
- [ ] **S** More than 64 filters are cut off silently while the preamp is computed from all of them
  (`AudioProcessor.swift:246`). Warn or reject on import.
- [ ] **M** AutoEq import (`AutoEqImport.swift`):
  - error line numbers skip blank lines;
  - `Filter: ON PK …` (unnumbered APO) is ignored and REW headers / `None` slots abort the import;
  - an unparseable Gain/Q silently becomes 0 dB / the default Q (`3,5 dB`);
  - `BW Oct` is ignored, several `Preamp:` lines don't add up, and `Channel:` is ignored.
- [ ] **M** Volume keys (`VolumeKeyMonitor.swift:43`): the event tap filters every media key on the main thread; a
  tap killed by revoking Accessibility is never recreated; `stop()` doesn't invalidate the mach port; the trust
  prompt shows on every launch while missing.
- [x] **S** A second launch blocked 3 s and then exited silently. Now Launch Services never starts a second copy
  (`LSMultipleInstancesProhibited`; the running one shows its panel on reopen), and any other second process asks the
  running one to show its panel at once before it exits. A copy with the old bundle ID is asked to quit (forced after
  5 s). All four cases tried with the real app on 2026-12-08. A `volumeeq://` URL that launches a second process is
  still not forwarded (Launch Services normally sends it to the running copy).
- [ ] **S** **(verify)** A URL that launches the app is handled before the menu bar has placed the status item
  (`VolumeEQApp.swift:45`). Defer one run-loop turn.
- [ ] **S** Silence watchdog false positives (`MixerModel.swift:554`, `:569`, `SilenceWatchdog.swift:17`):
  permission `.unknown` is treated as denied, apps playing on *other* devices count as sources of the output tap,
  and `elapsed` isn't clamped after sleep. Count only apps on the default output, don't remove on `.unknown`,
  clamp `elapsed`.
- [ ] **S** For helpers resolved by enclosing bundle, `AudioApp.pid` is the helper's PID (`AudioApp.swift:86`).
  Use the owning app's PID.
- [x] **S** Stale tap errors: a failed route's error was never cleared after the route went away.

## Phase 3 — Performance

- [ ] **M** Meters re-render the whole panel 30× a second: `LevelMeters.levels` is one observed dictionary
  (`LevelMeters.swift:30`), read in every `AppRowView` and the output section. Use one observable channel per key
  and leaf meter views. Always reserve the meter's space, which also stops the panel from jumping when it opens.
- [ ] **M** Every slider drag event runs a full reconcile (`MixerModel.swift:716` → `reconcileTaps` →
  `coordinator.apply` + `updateVisibleApps` + `reconcileMonitors`), and `VerticalSlider` writes even unchanged
  values (`VerticalSlider.swift:41`). Add a parameter-only path straight to the route's processor.
- [ ] **S** Cache `AudioProcessList.currentProcessObjectID`: about 0.44 ms per Core Audio query, two per reconcile.
  Cache only non-nil, clear on a `coreaudiod` restart.
- [ ] **M** Coarse observation: views read whole dictionaries (`settings(for:)`, `equalizer(for:)`), so one app's
  slider re-renders every row and open editor; device volume and EQ share `deviceSettings`.
- [ ] **S** Meters draw about 1,000 rects per frame (`StereoLevelMeter.swift:31`, `VerticalLevelMeter.swift:31`).
  Batch into a few paths per colour; one shared zone function.
- [ ] **S** Meter taps run full output I/O writing zeros and keep Bluetooth devices awake 15 s after the panel
  closes (`StereoBufferBridge.swift:36`). Disable their output streams.
- [ ] **S** `AudioSystem.device(uid:)` builds every device to find one (`AudioSystem.swift:43`). Use
  `kAudioHardwarePropertyTranslateUIDToDevice`.
- [ ] **S** `effectivePreamp` (161 × bands trig evaluations) runs in a SwiftUI binding getter
  (`EqualizerView.swift:37`); cache it per settings value.
- [ ] **M** Band meters are 2nd-order band-passes on an L+R mono sum (`BandAnalyzer.swift:13`): neighbours leak
  ~5 dB, hard-panned audio reads 6 dB low. Cascade sections and measure max(L, R).

## Phase 4 — Refactoring

- [ ] **M** Extract tap planning from `MixerModel.reconcileTaps()` (`MixerModel.swift:764`) into a pure
  `TapPlanner.plan(input) -> (routes, errors)`, so the routing rules get unit tests.
- [ ] **L** Split the rest of `MixerModel` (849 lines) into `DeviceController` (devices, volume, listeners),
  `AppCatalog` (processes, grouping, recent activity, icons), `MeterService` (monitor taps, meter timer, spectra),
  `SilenceGuard` (watchdog, blocked keys) and `VolumeKeysController` (keys + HUD). `MixerModel` stays the façade.
- [x] **M** `TapCoordinator`: a `TapSession` protocol with an injected factory; drain parameters, exclusion of
  draining processes, retry/backoff and update order now live in the coordinator.
- [ ] **M** `ProcessTap`: pure builders for the tap description and aggregate composition, a resource owner that
  tears down in order, a `@MainActor` lifecycle object with health callbacks; log the destroy calls' status codes.
- [ ] **S** Concurrency: `ProcessTap` and `AudioPropertyListener` are `@unchecked Sendable` with unsynchronized
  state (`ProcessTap.swift:23`, `AudioPropertyListener.swift:7`). Make them `@MainActor`; add a main-queue listener
  factory that does the `assumeIsolated` wrap.
- [ ] **S** The EQ read-modify-write (toggle, apply preset) is duplicated in four views (`OutputEqualizerRow`,
  `AppDetailView`, `EqualizerView`, `EqualizerPresetActions`). Add `MixerModel.updateEqualizer(for:_:)`.
- [ ] **S** Shared helpers and constants: `VolumeSymbol` (copied in `MixerModel.swift:202`, `VolumeHUD.swift:87`),
  `PercentLabel`, `PanelMetrics` (380 width, 92 name width…), meter floors, `48_000`, the 0.05 dB neutral
  threshold; `OSAllocatedUnfairLock` for the duplicated mailbox code in `AudioProcessor` and `BandAnalyzer`.
- [ ] **S** Stop swallowing errors with `try?` (`MixerModel.swift:174`, `:176`, `:188`, `:198`, `SettingsStore`,
  `VolumeKeyMonitor.swift:51`); one `Logger` extension with fixed categories.
- [ ] **S** Localization readiness: pass `LocalizedStringResource` through `SectionHeader`, `PanelMenu`,
  `FooterIconButton`, `SettingsPane.title`, `EqualizerTarget.title`; move user-facing strings out of the model
  (`MixerModel.silenceMessage`); `defaultLocalization` in the package.
- [ ] **S** `EqualizerTarget` hashes the display name (`MixerModel.swift:9`); identity should be uid / bundle ID.
- [ ] **S** Remove dead code (`TapCoordinator.hasSession` done): `AudioDevice.availableSampleRates`,
  `setNominalSampleRate`, `manufacturer`, `AudioApp.isRecording`, `StatusItemController.isPanelOpen`; later
  `migrateLegacySystemEqualizer()`.

## Phase 5 — Tests

`make test` runs 93 tests in 4 targets (DSP 50, taps 17, devices 4, app 22).

- [x] **S** A test target for the app package. SwiftPM tests the executable target directly (`@testable import
  VolumeEQ`, no library split needed); `make test` runs it. `SettingsStoreTests` (8 tests): round trip, deferred
  writes, old payloads, one unreadable entry, unreadable list, garbage, clamping, legacy EQ.
- [x] **S** `PanelRequestTests` and `PanelPlacementTests` (each edge, panel taller than the screen, negative
  screen origins, growing content, apps list limit).
- [ ] **M** More app suites: `BuildInfo`, `LevelMeters`, `TapPlanner`.
- [ ] **M** `StereoBufferBridge`: interleaved / non-interleaved, input channel offset, mono tap and mono output,
  more than 2 output channels, > 4096 frames, NULL buffers, `writesOutput: false`.
- [x] **M** `TapCoordinator` diffing with a fake session (`TapCoordinatorTests`, 10 tests): parameter-only → no
  restart, in-place target update, rejected update → restart, make-before-break, update order, drain, cancelled
  removal, failure backoff and retry, error clearing.
- [ ] **M** DSP: state continuity across updates, preamp smoothing, `setSampleRate`, the 64-filter cap, AutoEq
  edge cases, filter output vs `magnitude(at:)` for every type, a `--sanitize=thread` stress test. Fix weak tests
  (`stateProcessesImpulseResponse` uses passthrough coefficients; the Nyquist test only checks finiteness).

## Phase 6 — Accessibility

- [ ] **M** Labels and values: mute buttons ("Mute Spotify"), the app/device/balance sliders (percent value), the
  expand chevron (expanded state), meters (app name) — `AppRowView.swift:29`, `MenuBarContentView.swift:109`.
- [ ] **M** `VerticalSlider`: a band label ("1 kHz") and keyboard focus with arrow-key steps
  (`VerticalSlider.swift:50`); a value summary on `ResponseCurveView`.
- [ ] **S** Focus: `.focusEffectDisabled()` hides the focus ring for keyboard users (`PanelMenu.swift:20`), and
  `clearInitialFocus()` runs on every `didBecomeKey` (`WindowVisibilityReader.swift:55`). Clear focus only on first
  show; use `Toggle` in menus for native checked state; VoiceOver announcement for the volume HUD.

## Phase 7 — Tooling and distribution

- [ ] **S** CI: a GitHub Actions workflow on `macos-26` that runs `make build`, `make test` and
  `SIGN_IDENTITY=- make app` with the Command Line Tools selected.
- [ ] **S** `Makefile:7` adds the CLT Testing plugin path whatever toolchain is active; derive it from
  `xcrun -f swift`.
- [x] **S** `scripts/release.sh` deleted earlier releases, reused the build number for a dirty tree and aborted
  outside a git checkout. Now `release/<version>/`, a dirty tree is refused unless `ALLOW_DIRTY=1`.
- [ ] **M** Notarization in `release.sh` (`NOTARY_PROFILE`): sign → zip → `notarytool --wait` → staple → DMG →
  sign, notarize, staple. Needs a Developer ID certificate.
- [ ] **S** `scripts/install-app.sh:9` reads the Info.plist before checking the app exists; warn when the build is
  ad-hoc signed (permissions won't carry over).
- [ ] **S** `scripts/bundle-app.sh:45` timestamps with Apple's server for the self-signed identity too, so local
  builds need network. Timestamp only `Developer ID Application` identities.
- [ ] **S** The app is arm64-only while `LSMinimumSystemVersion` 14.2 allows Intel Macs: build universal or
  declare arm64-only.
- [ ] **S** Delete `VolumeEQ/project.yml` and `make xcodeproj` (never generated; Xcode isn't used), or test them.
- [ ] **S** App icon (`AppIcon.icns`, `CFBundleIconFile`); About shows an SF Symbol tile until then.
- [ ] **S** `CFBundleURLName` in reverse-DNS form; ⌘W on the panel should close it instead of beeping.
- [ ] **M** Updates: Sparkle (or a GitHub Releases check).

## Phase 8 — Features

From the SoundSource 6 comparison and the earlier roadmap. Recommended order: A → B → C.

**A. Audio Devices (per-device settings)**
- [ ] **M** "Bluetooth output only": when headphones become the input, switch the input back so they stay in
  high-quality A2DP.
- [ ] **S** Lock input volume: undo mic-gain changes made by Zoom / Teams.
- [ ] **M** Per-device max volume, nickname, icon, hide device. (A per-device balance exists since 0.3.0: the
  output EQ editor's pan knob, done in the DSP.)
- [ ] **M** Preferred device order: pick the next output from the list when the current one disconnects.
- [ ] **S** Hide devices that can't be a system output (`kAudioDevicePropertyDeviceCanBeDefaultDevice`, e.g.
  "Microsoft Teams Audio").
- [ ] **S** Sample-rate picker (API exists), forced software volume.
- [ ] **M** Show the added latency (`kAudioDevicePropertyLatency`, safety offset, buffer size) and a buffer-size
  setting.
- [ ] **M** An Audio Devices window that holds all of the above.

**B. Shortcuts and menus**
- [ ] **M** Global hotkeys: mic mute everywhere, set system output / input, per-app volume and mute.
- [ ] **S** ⌘, opens Settings (the app menu in `VolumeEQApp.swift:68` only has Quit).
- [ ] **S** Confirmation for "Reset All App Settings" (`GeneralSettingsPane.swift`).
- [ ] **M** Right-click menu on the status item: larger volume slider, inputs always shown.
- [ ] **S** Menu bar icon options (volume-level speaker, device type, VolumeEQ icon); outlined meter for apps
  that went quiet less than 60 s ago; volume feedback sound.

**C. Quick Configs**
- [ ] **L** Named snapshots of all settings (app volumes and EQs, device settings, default devices), switched by
  click or applied when a device connects.

**D. Automation**
- [x] **S** `volumeeq://equalizer[?app=<bundle ID>]` opens an equalizer editor.
- [ ] **M** More `volumeeq://` actions (open settings, set volume, mute) and matching `volumectl` commands for
  Shortcuts' "Run Shell Script".
- [ ] **M** Shortcuts actions with App Intents — check first whether they build with the Command Line Tools.

**E. Effects**
- [ ] **L** Audio Unit hosting per app and on outputs (`AVAudioUnitComponentManager`, out-of-process `AUAudioUnit`,
  `renderBlock` from the IOProc with preallocated buffers).
- [ ] **M** Preset export / import as JSON, renaming; a browser for AutoEq profiles.
- [ ] **M** Loudness / "magic boost" for small speakers.

**G. Studio EQ editor** (0.3.0: live L/R third-octave spectrum with max/min traces, draggable nodes, output
meters with peak/max/min, pan knob)
- [ ] **M** Parametric editing on the chart: drag a node sideways for frequency, scroll or ⌥-drag for Q, add and
  remove bands.
- [ ] **S** Scroll wheel and arrow keys on the pan knob; ⌥-click to centre.
- [ ] **M** Finer analyzer at low frequencies (FFT with 1/6-octave smoothing) and a freeze button.
- [ ] **S** Not yet tried by hand: dragging nodes and the knob, double-click resets.

**F. Routing**
- [ ] **L** Output groups: stacked aggregate devices with drift compensation, system-wide or per app.
- [ ] **S** AirPlay picker button (`AVRoutePickerView`); receivers appear as Core Audio devices once selected.
- [ ] **L** Per-app AirPlay (research).
- [ ] **L** More than two channels (the pipeline is stereo; 5.1/7.1 is folded to front L/R).

**G. Polish**
- [ ] **S** Permission onboarding on first launch.
- [ ] **M** Per-app menu bar icons, compact mode, accent colours.
