# VolumeEQ

A native macOS menu bar app for **per-app volume, per-app equalizers, per-app output routing and an equalizer for
every output device**. Written in Swift and SwiftUI on top of Core Audio: no Electron, no kernel extension, no audio
driver to install.

<p>
  <img src="docs/screenshots/menu-bar-panel.png" height="360" alt="Menu bar panel: a mixing console with a channel strip per app on the left and the input and output devices on the right">
  <img src="docs/screenshots/app-eq-editor.png" height="360" alt="App EQ editor: live L/R spectrum with max and min traces, EQ curve, faders with band meters, output meters and pan knob">
</p>

*Left: the menu bar panel, a mixing console with a channel for each app. Right: the App EQ editor.*

## Features

- **A mixing console in the menu bar**: a channel strip per app with routing, EQ, pan, mute, fader and meter; the input
  and output devices on the right.
- **Per-app volume and mute**, with a boost up to 200 %.
- **Per-app output**: send each app to its own output device, or let it follow the current output.
- **Per-app equalizer and balance.**
- **Output EQ**: an equalizer for everything played on an output device. Each device keeps its own.
- **Studio EQ editor**: a live left / right spectrum with max and min traces, an EQ curve you drag, faders with
  band meters, output meters with peak / max / min readouts, and a pan knob.
- **Presets**: built-in ones, your own, and [AutoEq](https://github.com/jaakkopasanen/AutoEq) headphone profiles.
- **Boosts don't make everything quieter**: a boost or cut changes only its frequencies, and a peak limiter stops
  clipping.
- **Devices from the menu bar**: switch the output and input device, set their volume, mute them, watch the level.
  Hide the ones you don't use, such as the virtual devices meeting apps install.
- **Volume keys for HDMI and DisplayPort** outputs that macOS can't change the volume of, with an on-screen HUD.
- Launch at login, and `volumeeq://` URLs to open the panel or an EQ editor from other apps.

More screens: [Screens and names](docs/screens.md).

## How it works

For every app you adjust, VolumeEQ creates a Core Audio *process tap* (macOS 14.2+) that mutes the app at the
source, pulls its audio into a private aggregate device, runs it through VolumeEQ's DSP chain (preamp → EQ →
volume / balance → limiter) and plays it on the output device you picked. Apps you don't touch are left alone, with
no added latency. Details: [Architecture](docs/architecture.md).

## Requirements

- macOS 14.2 or later.
- **System Audio Recording** permission. macOS asks the first time VolumeEQ processes an app.
- **Accessibility** permission, only for the volume keys on HDMI / DisplayPort outputs.

## Install

1. Download `VolumeEQ-<version>.dmg` from [Releases](https://github.com/4TV-cz/VolumeEQ/releases), open it and drag
   VolumeEQ to Applications. The download runs on Apple Silicon Macs; on an Intel Mac, build it yourself (below).
2. VolumeEQ isn't notarized by Apple yet, so the first time you open it macOS says it can't check it for malicious
   software. Click **Done**, open **System Settings → Privacy & Security**, and click **Open Anyway** next to
   VolumeEQ. (Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/VolumeEQ.app`.)
3. Click the speaker icon in the menu bar. macOS asks for System Audio Recording permission the first time
   VolumeEQ processes an app.

### Build it yourself

Only the Command Line Tools are needed (`xcode-select --install`), not Xcode:

```bash
make release    # runs the tests, then builds release/<version>/VolumeEQ-<version>.zip and .dmg
make install    # copies VolumeEQ to /Applications and starts it
```

Signing, Xcode and the other build commands: [Development](docs/development.md).

## Status

In development (0.3). The Output EQ is verified end to end with real audio; per-app processing is implemented and
being tested; the volume keys haven't been tried on an HDMI / DisplayPort display yet. Details:
[Features and status](docs/features.md). Planned work: [TODO.md](TODO.md).

## Documentation

| Document | What's in it |
| --- | --- |
| [Screens and names](docs/screens.md) | Every window, panel and part of the app, with screenshots |
| [Features and status](docs/features.md) | How far each part is, and how VolumeEQ maps to SoundSource's features |
| [Architecture](docs/architecture.md) | App, engine and Core Audio; signal flow; design rules; why process taps |
| [Implementation notes](docs/implementation-notes.md) | What isn't obvious from the code |
| [Development](docs/development.md) | Requirements, building, testing, signing, repository layout |
| [Opening VolumeEQ from other apps](docs/url-scheme.md) | The `volumeeq://` URLs |
| [Distribution](docs/distribution.md) | Release builds, signing and notarization |
| [Troubleshooting](docs/troubleshooting.md) | Logs, and common problems with their fixes |
| [References](docs/references.md) | Apple documentation, sample code, related projects |
| [Screenshots](docs/screenshots.md) | All screenshots, and how to take them again |
| [TODO.md](TODO.md) | The plan: known bugs, refactoring, tests, tooling, features |

## License

[MIT](LICENSE).
