# Screens and names

[← Documentation](index.md) · [VolumeEQ](../README.md)

Every part of VolumeEQ you can see has one name. Use these names in conversations, issues, commits and
[TODO.md](../TODO.md), so it's always clear which screen is meant. The **Code** column is where each one is built.
All screenshots, and how to take them again: [screenshots](screenshots.md).

## Windows and panels

| Name | What it is | How you open it | Code |
| --- | --- | --- | --- |
| **Menu bar icon** | VolumeEQ's speaker icon in the macOS menu bar. Its waves follow the output volume; it is crossed out when muted. | Always there while VolumeEQ runs | `StatusItemController` |
| **Menu bar panel** | The dark panel that drops down from the menu bar icon: devices, Output EQ, apps. Same background as the EQ editors, in light and dark mode. | Click the menu bar icon, or `open "volumeeq://panel"` | `StatusPanel` + `MenuBarContentView` |
| **Output EQ editor** | The dark studio window for the **current output device's** EQ. Title: `<device> — Output EQ`. It follows the output: switch outputs and it shows the new device's EQ. | **Edit…** in the Output EQ row, or `open "volumeeq://equalizer"` | `EqualizerView` with `EditorSubject.currentOutput` |
| **App EQ editor** | The same studio window for **one app's** EQ. Title: `<app> — App EQ`. One window per app. | **Edit…** in the app details, or `open "volumeeq://equalizer?app=<bundle ID>"` | `EqualizerView` with `EditorSubject.app` |
| **Settings window** | Title `VolumeEQ Settings`: a sidebar with the General, Permissions and About panes | Gear button in the menu bar panel's footer | `SettingsView` |
| **Volume HUD** | The small rounded overlay at the bottom centre of the screen (speaker symbol, volume bar, device name). It fades out after 1.3 s. | Volume keys, while the output has no volume control of its own (software volume) | `VolumeHUD` |
| **Save Preset dialog** | Asks for a name for the current EQ settings | Preset menu → **Save as Preset…** | `EqualizerPresetActions.saveAsPreset` |
| **Import AutoEq dialog** | File picker for an AutoEq `ParametricEQ.txt`. If the file can't be read, an alert follows: "Couldn't import the profile". | Preset menu → **Import AutoEq Profile…** | `EqualizerPresetActions.importAutoEq` |

"EQ editor" alone means either editor. There is no main window and no Dock icon. The prompts for **System Audio
Recording** and **Accessibility** permission are macOS's own dialogs, not VolumeEQ screens.

## Menu bar panel

<p>
  <img src="screenshots/menu-bar-panel.png" width="380" alt="Menu bar panel as it opens, app rows collapsed">
  <img src="screenshots/menu-bar-panel-app-details.png" width="380" alt="Menu bar panel with both app rows expanded, showing their app details">
</p>

As it opens, with every app row collapsed:

```
┌─ Menu bar panel ──────────────────────────────────┐
│ OUTPUT                          WH-1000XM5 ⌄      │ ┐
│ 🔊 ─────────────●──────────────────   40%         │ │ Output section
│ ▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▮▯▯▯▯▯  (output meter, L and R)  │ ┘
│ INPUT                           WH-1000XM5 ⌄      │ ┐ Input section
│ 🎤 ────────────────────────────────●  100%        │ ┘
│───────────────────────────────────────────────────│
│ Output EQ  (●)               Custom ⌄    Edit…    │   Output EQ row
│───────────────────────────────────────────────────│
│ APPLICATIONS                                      │ ┐ Applications list
│ ◉ Spotify     🔊 ─────●─────  100%  ›             │ ┘  └ app row (› opens its app details)
│───────────────────────────────────────────────────│
│ ⚙                                             ⇥   │   Footer
└───────────────────────────────────────────────────┘
```

The app details are hidden until you click the **›** at the end of an app row. The chevron then points down, and
the app details open under the row (click it again to close them):

```
│ ◉ Spotify     🔊 ─────●─────  100%  ⌄             │   app row, expanded
│     Output                  System Default ⌄      │ ┐
│     Balance   L ─────●───── R                     │ │ app details
│     Equalizer  (●)  Custom         Edit…  Reset   │ ┘
```

Shown only some of the time:

- **SOFTWARE VOLUME** badge after OUTPUT, for an output without its own volume control (HDMI, DisplayPort).
- **App meter** under an app's slider, while VolumeEQ can measure that app.
- **Permission banner** under the Applications list, while System Audio Recording is denied:
  "⚠ Per-app control needs System Audio Recording permission. Open Privacy & Security…".
- Red error text under the Output EQ row or an app row when its audio processing fails.

| Name | What's in it | Code |
| --- | --- | --- |
| **Output section** | OUTPUT header, **SOFTWARE VOLUME** badge (only for outputs without volume control), **output picker**, mute button, volume slider, percentage, **output meter** (stereo) | `DeviceVolumeSection(direction: .output)` |
| **Input section** | INPUT header, **input picker**, microphone mute, input volume slider, percentage | `DeviceVolumeSection(direction: .input)` |
| **Output EQ row** | **Output EQ switch** for the device in the output picker above, **preset menu**, **Edit…** (opens the Output EQ editor) | `OutputEqualizerRow` |
| **Applications list** | APPLICATIONS header and one app row per app that is playing (or has saved settings); scrolls when long | `AppsSection` |
| **App row** | App icon (green dot while it plays), name, mute, volume slider (0–200 %), app meter, percentage, and the **›** chevron that opens and closes its app details | `AppRowView` |
| **App details** | Hidden until you click the app row's **›**; then, under the row: **app output picker** (System Default or a device), **Balance** slider, **Equalizer** switch with the preset name, **Edit…** (opens the App EQ editor), **Reset** | `AppDetailView` |
| **Permission banner** | Yellow warning with **Open Privacy & Security…**, only while System Audio Recording is denied | `PermissionBanner` |
| **Footer** | **Settings…** (gear) and **Quit VolumeEQ** buttons | `MenuBarContentView.footer` |

The **preset menu** is the same dropdown everywhere: **Built-in** presets, **My Presets**, **Save as Preset…**,
**Delete "…"** (for a saved preset) and **Import AutoEq Profile…** (`EqualizerPresetMenu`).

## EQ editor

![App EQ editor for Spotify: EQ on, live spectrum, output strip with the pan knob](screenshots/app-eq-editor.png)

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
│ │ +0.0  +0.0  +0.0  +3.5  ...                                           │ │ MIN  −41.0 −40.2│
│ │  ┃    ┃▮   ┃▮   ┃▮   ...   (fader + band meter per band)             │ │─────────────────│
│ │ Pre │ 32   64   125   ...  16k                                        │ │      PAN        │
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
| **Fader bank** | The **Pre** (preamp) fader, then one **band fader** per band with its value, frequency, filter type (LS, HS, LP, HP) and **band meter** | `EqualizerEditor.faders`, `BandColumn`, `BandMeter` |
| **Output strip** | The right-hand column: OUTPUT label, **reset button** (↺, restarts MAX / MIN and the traces), L and R **channel meters** with peak hold, **level readouts** (PEAK, MAX, MIN per channel) | `OutputStripView` |
| **Pan knob** | Bottom of the output strip: turns the balance of the device or the app (C, L 35, R 100…), with a caption saying what it affects | `PanControl`, `RotaryKnob` |

## Settings window

<p>
  <img src="screenshots/settings-general.png" width="270" alt="Settings window, General pane">
  <img src="screenshots/settings-permissions.png" width="270" alt="Settings window, Permissions pane">
  <img src="screenshots/settings-about.png" width="270" alt="Settings window, About pane">
</p>

| Pane | What's in it | Code |
| --- | --- | --- |
| **General** | Launch at login; **Menu Bar Panel**: keep it open while an EQ editor is open; volume keys for outputs without volume control; **Reset All App Settings** | `GeneralSettingsPane` |
| **Permissions** | System Audio Recording and Accessibility, each with its state and a button to open System Settings | `PermissionsSettingsPane` |
| **About** | Version, build, release (or build) date | `AboutSettingsPane` |
