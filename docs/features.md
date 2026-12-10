# Features and status

[← Documentation](index.md) · [VolumeEQ](../README.md)

What VolumeEQ does, how far each part is, and how it maps to Rogue Amoeba SoundSource's features.
Legend: ✅ done · 🟡 implemented, still being tested · ⏳ planned.

## Status

| Area | State |
| --- | --- |
| Device layer (list, default device, volume, mute, balance, sample rate, change listeners) | ✅ verified against real hardware via `volumectl` |
| DSP (EQ, automatic headroom, presets, AutoEq import, smoothed gain, balance, stereo-linked peak limiter, meters, stereo third-octave analyzer) | ✅ unit-tested (`make test`: 121 tests in 4 targets) |
| Per-app process discovery and grouping (helpers, WebKit, background agents → owning app) | ✅ verified with `volumectl apps` |
| **Output EQ per device** (device-scoped tap) | ✅ **verified end-to-end** with real audio (44.1 kHz interface, auto preamp, no clipping) |
| Per-app taps (volume, mute, boost to 200 %, EQ, balance, output routing) | 🟡 implemented; first end-to-end run pending ([TODO.md](../TODO.md), phase 0) |
| Software volume + volume keys for outputs without volume control | 🟡 implemented; needs a run with an HDMI/DisplayPort output |
| Silence watchdog, sample-rate tracking, sleep/wake & coreaudiod-restart recovery | ✅ implemented (watchdog logic unit-tested) |
| Menu bar panel laid out like a mixing console (channel strips with vertical faders and stereo meters), presets, persistence | ✅ |
| Studio EQ editor: live L/R spectrum with max/min traces, draggable curve nodes, faders with band meters, output meters with peak/max/min, pan knob | ✅ (checked on screen with a test signal) |
| Settings window (General, Devices, Permissions, About with build number and release date), launch at login, single instance | ✅ |
| Hide devices you don't use (for example virtual ones that other apps install) from the menu bar panel's pickers: Settings → Devices | ✅ |
| `volumeeq://panel` and `volumeeq://equalizer` URLs for other apps | ✅ |
| `make release` / `make install` (zip, DMG, checksums, locally signed) | ✅ notarization not yet |
| Known bugs, refactoring and planned features | ⏳ [TODO.md](../TODO.md) |

## Feature map (SoundSource → VolumeEQ)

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
| Level meters | Stereo L/R segmented meters (green < −20, yellow < −6, red ≤ 0 dBFS; 30 Hz, 20 dB/s release): `AudioProcessor.consumeMeters()` → `LevelMeters` → `ChannelMeter`; listen-only taps meter apps VolumeEQ doesn't process; EQ editor: 31-band third-octave analyzer per channel (`BandAnalyzer` → `SpectrumDisplay`) | — | ✅ |
| Headphone EQ | Import AutoEq `ParametricEQ.txt` profiles (PK/LS/HS/LP/HP bands, up to 64 filters per chain) as a device or app EQ | `AutoEqImport` | ✅ |
| EQ presets: custom | Save / apply / delete your own presets (any band layout) | `CustomPreset` | ✅ |
| Clipping protection | Automatic headroom: the preamp stays at 0 dB, so a boost or cut changes only its frequencies; the stereo-linked peak limiter (−1 dBFS, 0.5 s release) lowers the level only while a boost would clip | `AudioProcessor` | ✅ |
| Volume keys for HDMI/DisplayPort ("super volume keys") | Software volume in the device tap + media-key `CGEventTap` + on-screen HUD | `VolumeKeyMonitor`, Accessibility | 🟡 |
| Launch at login | `SMAppService.mainApp` | ServiceManagement | ✅ |

Planned SoundSource-style features (Audio Devices settings, hotkeys, Quick Configs, Audio Units, output groups,
AirPlay…) are in [TODO.md](../TODO.md), phase 8.
