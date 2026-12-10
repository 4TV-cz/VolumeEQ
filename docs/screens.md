# Screens and names

[← Documentation](index.md) · [VolumeEQ](../README.md)

Every part of VolumeEQ you can see has one name. Use these names in conversations, issues, commits and
[TODO.md](../TODO.md), so it's always clear which screen is meant. The **Code** column is where each one is built.
All screenshots, and how to take them again: [screenshots](screenshots.md).

## Windows and panels

| Name | What it is | How you open it | Code |
| --- | --- | --- | --- |
| **Menu bar icon** | VolumeEQ's speaker icon in the macOS menu bar. Its waves follow the output volume; it is crossed out when muted. | Always there while VolumeEQ runs | `StatusItemController` |
| **Menu bar panel** | The dark panel that drops down from the menu bar icon: a mixing console with the apps' channels on the left and the input and output devices on the right. Same background as the EQ editors, in light and dark mode. | Click the menu bar icon, or `open "volumeeq://panel"` | `StatusPanel` + `MenuBarContentView` |
| **Output EQ editor** | The dark studio window for the **current output device's** EQ. Title: `<device> — Output EQ`. It follows the output: switch outputs and it shows the new device's EQ. | The Edit button in the output channel, or `open "volumeeq://equalizer"` | `EqualizerView` with `EditorSubject.currentOutput` |
| **App EQ editor** | The same studio window for **one app's** EQ. Title: `<app> — App EQ`. One window per app. | The Edit button in the app channel, or `open "volumeeq://equalizer?app=<bundle ID>"` | `EqualizerView` with `EditorSubject.app` |
| **Settings window** | Title `VolumeEQ Settings`: a sidebar with the General, Devices, Permissions and About panes | Gear button in the menu bar panel's footer | `SettingsView` |
| **Volume HUD** | The small rounded overlay at the bottom centre of the screen (speaker symbol, volume bar, device name). It fades out after 1.3 s. | Volume keys, while the output has no volume control of its own (software volume) | `VolumeHUD` |
| **Save Preset dialog** | Asks for a name for the current EQ settings | Preset menu → **Save as Preset…** | `EqualizerPresetActions.saveAsPreset` |
| **Import AutoEq dialog** | File picker for an AutoEq `ParametricEQ.txt`. If the file can't be read, an alert follows: "Couldn't import the profile". | Preset menu → **Import AutoEq Profile…** | `EqualizerPresetActions.importAutoEq` |

"EQ editor" alone means either editor. There is no main window and no Dock icon. The prompts for **System Audio
Recording** and **Accessibility** permission are macOS's own dialogs, not VolumeEQ screens.

## Menu bar panel

![Menu bar panel: channel strips for Microsoft Teams and Spotify (playing, EQ on) on the left, the input and output channels on the right](screenshots/menu-bar-panel.png)

Laid out like a mixing console: the apps on the left, the devices on the right, the output last. Every channel runs
from top to bottom, and the same parts line up across channels.

```
┌─ Menu bar panel ──────────────────────────────────────────┐
│ APPLICATIONS                │ INPUT        OUTPUT         │
│ ┌──────────┐ ┌──────────┐   │ ┌──────────┐ ┌────────────┐ │
│ │Default ⌄ │ │Default ⌄ │   │ │MacBook… ⌄│ │RC-505mk2 ⌄ │ │  output / input picker
│ │[EQ] [☰]  │ │[EQ] [☰]  │   │ │          │ │[EQ]   [☰]  │ │  EQ button, Edit button
│ │Custom  ⌄ │ │Bass Bo…⌄ │   │ │          │ │Custom    ⌄ │ │  preset menu
│ │    ◯     │ │    ◯     │   │ │          │ │     ◯      │ │  pan knob
│ │    C     │ │   R 50   │   │ │          │ │     C      │ │
│ │[M]  [↺]  │ │[M]  [↺]  │   │ │   [🎤]   │ │    [M]     │ │  mute button, reset button
│ │ 6 ┃  ▯▯  │ │ 6 ┃  ▯▯  │   │ │100 ┃     │ │100 ┃  ▯ 0▯ │ │
│ │ 0 ▬  ▮▮  │ │ 0 ┃  ▮▮  │   │ │    ▬     │ │    ▬  ▮20▮ │ │  fader with its scale, channel meter
│ │12 ┃  ▮▮  │ │12 ▬  ▮▮  │   │ │    ┃     │ │    ┃  ▮40▮ │ │
│ │ ∞ ┃  ▮▮  │ │ ∞ ┃  ▮▮  │   │ │  0 ┃     │ │  0 ┃  ▮60▮ │ │
│ │  0.0 dB  │ │ −8.5 dB  │   │ │   59%    │ │    89%     │ │  level display
│ │ ◉ Chrome │ │ ◉ Spotify│   │ │ MacBook… │ │ RC-505mk2  │ │  name plate
│ └──────────┘ └──────────┘   │ └──────────┘ └────────────┘ │
│ ⚙                                                     ⇥   │  Footer
└───────────────────────────────────────────────────────────┘
```

| Name | What's in it | Code |
| --- | --- | --- |
| **Applications section** | The left side: one app channel per app that is playing (or has saved settings). Up to six fit; more scroll sideways. While the panel is open the channels keep their places and new apps are added at the end | `AppsSection` |
| **App channel** | One app: output picker, EQ, pan, mute, reset, fader, channel meter, level display, name plate | `AppChannelStrip` |
| **Devices section** | The right side: the input channel and the output channel | `DevicesSection` |
| **Input channel** | The current input device: input picker, microphone mute, fader, level display, name plate | `DeviceChannelStrip(direction: .input)` |
| **Output channel** | The current output device, the console's main channel: output picker, Output EQ, pan, mute, fader (yellow line), channel meter with a dBFS scale, level display, name plate | `DeviceChannelStrip(direction: .output)` |
| **Permission banner** | Yellow warning under the console with **Open Privacy & Security…**, only while System Audio Recording is denied | `PermissionBanner` |
| **Footer** | **Settings…** (gear) and **Quit VolumeEQ** buttons | `MenuBarContentView.footer` |

The parts of a channel, from top to bottom:

| Name | What it does | Code |
| --- | --- | --- |
| **Output picker** / **input picker** | In an app channel: where the app plays (Default = System Default, or a device). In a device channel: the current device | `PanelMenu` |
| **EQ button** | Switches the equalizer on (green) and off | `ChannelProcessing`, `ConsoleButton` |
| **Edit button** | Opens the App EQ editor or the Output EQ editor | `ChannelProcessing` |
| **Pan knob** | Balance: drag up or right to pan right; double-click for the centre | `RotaryKnob` |
| **Mute button** | **M** (a microphone in the input channel); red = muted | `ConsoleButton` |
| **Reset button** | ↺, app channels only: volume, pan, equalizer and output back to their defaults | `ConsoleButton` |
| **Fader** | Moves by the distance you drag, so touching it never makes the volume jump. App channels: −∞ to +6 dB (0–200 %), 0 dB = unchanged; double-click for 0 dB. Device channels: 0–100 %, as in macOS | `ConsoleFader`, `FaderLaw` |
| **Channel meter** | Peak level, left and right, −60 to 0 dBFS. Dark while there is nothing to measure | `ChannelMeter` |
| **Level display** | The fader's value: dB for apps (orange above 0 dB), percent for devices | `ConsoleReadout` |
| **Name plate** | Icon and name; a green dot while the app plays | `NamePlate` |

Shown only some of the time:

- **SOFTWARE** badge next to OUTPUT, for an output without its own volume control (HDMI, DisplayPort): VolumeEQ
  adjusts the volume in software.
- ⚠ on a name plate when that channel's audio processing fails, with the reason in red under the console.

The **preset menu** is the same dropdown everywhere: **Built-in** presets, **My Presets**, **Save as Preset…**,
**Delete "…"** (for a saved preset) and **Import AutoEq Profile…** (`EqualizerPresetMenu`).

## EQ editor

![App EQ editor for Spotify: EQ on with the Bass Boost preset, the fader bank, output strip with the pan knob](screenshots/app-eq-editor.png)

The Output EQ editor looks the same, with the output device's name in the title and the header
([screenshot](screenshots/output-eq-editor.png)).

```
┌─ RC-505mk2 — Output EQ ───────────────────────────────────────────────────┬─────────────────┐
│ [⏻ ON]  RC-505mk2                              ☐ Auto headroom   Flat ⌄  │ OUTPUT        ↺ │ Header │ Output strip
│         Output EQ · everything on this device · Flat                      │                 │
│ ┌───────────────────────────────────────────────────────────────────────┐ │   ▮   0   ▮     │
│ │ +15 dB                                                       0 dBFS   │ │   ▮   6   ▮     │ channel meters
│ │      ●───●───●─── EQ curve and nodes ───●───●───●                     │ │   ▮  20   ▮     │ (L and R)
│ │  ▒▒▓▓▓▒▒▒░░ live spectrum, max / min traces ░░▒▒▓▒▒░                  │ │   ▮  60   ▮     │
│ │ −15 dB  20     100      1k       10k  20k                   −90 dBFS  │ │                 │
│ └───────────────────────────────────────────────────────────────────────┘ │       L     R   │
│ ■ Left ■ Right ─ Max ┄ Min ─ Before EQ ─ EQ curve                   LIVE  │ PEAK  −8.1 −8.4 │ level readouts
│ ┌───────────────────────────────────────────────────────────────────────┐ │ MAX   −3.2 −3.0 │
│ │ 12 ┃ │ 12 ┃ ▮  12 ┃ ▮  12 ▬ ▮  ...  (fader + band meter per band)     │ │ MIN  −41.0 −40.2│
│ │  0 ▬ │  0 ▬ ▮   0 ▬ ▮   0 ┃ ▮  ...                                     │ │─────────────────│
│ │  0.0 │   0.0      0.0     +3.5  ...                                   │ │      PAN        │
│ │  Pre │   32       64      125   ...  16k                              │ │                 │
│ └───────────────────────────────────────────────────────────────────────┘ │   L   ◯   R     │ pan knob
│ Drag a fader or a node on the curve · double-click either to reset it    │       C         │
└───────────────────────────────────────────────────────────────────────────┴─────────────────┘
```

| Name | What's in it | Code |
| --- | --- | --- |
| **Header** | **Power button** (ON / BYPASS), the target's name and scope with the preset name, **Auto headroom** checkbox, **preset menu** | `EqualizerEditor.header`, `PowerButton` |
| **Spectrum chart** | The big chart. Left axis: EQ gain (±15 dB); right axis: level (0 to −90 dBFS); 20 Hz–20 kHz along the bottom. | `SpectrumChartView` |
| ↳ **EQ curve** and **curve nodes** | The response of the EQ, with one draggable node per band (double-click a node to reset it) | `EqualizerCurveLayer` |
| ↳ **Live spectrum** | Third-octave level per channel: **Left**, **Right**, and **Before EQ** (the input) | `SpectrumLayer` |
| ↳ **Max trace** / **Min trace** | Per channel: the solid line holds the loudest level per band, the dashed line the quietest | `SpectrumLayer` |
| ↳ **Cursor readout** | Frequency and gain under the mouse pointer | `CursorReadout` |
| **Chart legend** | The key to the chart's colours and lines, and **LIVE** (or why the chart is idle) at the right | `ChartLegend`, `LiveMeterCaption` |
| **Fader bank** | The **Pre** (preamp) fader, then one **band fader** per band with its **band meter**, level display, frequency and filter type (LS, HS, LP, HP). The same fader as in the menu bar panel: it moves by the distance you drag, in steps of 0.5 dB; double-click for 0 dB | `EqualizerEditor.faders`, `BandColumn`, `ConsoleFader`, `BandMeter` |
| **Output strip** | The right-hand column: OUTPUT label, **reset button** (↺, restarts MAX / MIN and the traces), L and R **channel meters** with peak hold, **level readouts** (PEAK, MAX, MIN per channel) | `OutputStripView` |
| **Pan knob** | Bottom of the output strip: turns the balance of the device or the app (C, L 35, R 100…), with a caption saying what it affects | `PanControl`, `RotaryKnob` |

## Settings window

<p>
  <img src="screenshots/settings-general.png" width="270" alt="Settings window, General pane">
  <img src="screenshots/settings-devices.png" width="270" alt="Settings window, Devices pane: a switch per output and input device; Microsoft Teams Audio switched off">
  <img src="screenshots/settings-permissions.png" width="270" alt="Settings window, Permissions pane">
  <img src="screenshots/settings-about.png" width="270" alt="Settings window, About pane">
</p>

| Pane | What's in it | Code |
| --- | --- | --- |
| **General** | Launch at login; **Menu Bar Panel**: keep it open while an EQ editor is open; volume keys for outputs without volume control; **Reset All App Settings** | `GeneralSettingsPane` |
| **Devices** | **Output Devices** and **Input Devices**: one switch per device (name, connection type). A device switched off is hidden in the menu bar panel's output and input pickers and in each app's output picker; it keeps working, and the device in use is always listed | `DevicesSettingsPane` |
| **Permissions** | System Audio Recording and Accessibility, each with its state and a button to open System Settings | `PermissionsSettingsPane` |
| **About** | Version, build, release (or build) date | `AboutSettingsPane` |
