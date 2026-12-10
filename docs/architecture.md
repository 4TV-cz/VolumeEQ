# Architecture

[← Documentation](index.md) · [VolumeEQ](../README.md)

How the app, the engine and Core Audio fit together.

```
┌──────────────────────────── VolumeEQ.app (SwiftUI, LSUIElement) ────────────────────────────┐
│  Menu bar panel ─ MenuBarContentView ─ ChannelStrips ─ EqualizerView ─ SettingsView         │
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

## Signal flow for one tapped app

```
 Spotify ──▶ (output muted by the tap: muteBehavior = .mutedWhenTapped)
    │
    └─▶ CATapDescription(stereoMixdownOfProcesses: [Spotify's process objects])   (device format above 2 channels)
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

## Why process taps rather than a virtual audio driver?

Older tools (BackgroundMusic, eqMac, and historically SoundSource's ARK) install an **AudioServerPlugIn** (HAL
driver) and make it the default output. That works on old macOS versions, but it needs an installer with admin
rights, a `coreaudiod` restart, and the driver has to be maintained. Since **macOS 14.2** Apple provides
*process taps*, a supported way to capture and silence individual apps from a normal app. VolumeEQ uses taps
only. A HAL plug-in remains an option if pre-14.2 support is ever needed.
