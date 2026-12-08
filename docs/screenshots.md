# Screenshots

[← Documentation](index.md) · [VolumeEQ](../README.md)

Screenshots of VolumeEQ's screens, in the [screenshots](screenshots/) folder, named as in
[Screens and names](screens.md). Taken 2026-12-08 from a build after 0.3.1 (dark menu bar panel,
Output EQ row without the device name), 1× display.

| File | Screen |
| --- | --- |
| [`menu-bar-panel.png`](screenshots/menu-bar-panel.png) | **Menu bar panel** as it opens: Output and Input sections, Output EQ row, Applications list with every app row collapsed, footer |
| [`menu-bar-panel-app-details.png`](screenshots/menu-bar-panel-app-details.png) | **Menu bar panel** with both app rows expanded: each one's **app details** (app output picker, Balance, Equalizer, Edit…, Reset) |
| [`output-eq-editor.png`](screenshots/output-eq-editor.png) | **Output EQ editor** for WH-1000XM5 (EQ bypassed) |
| [`app-eq-editor.png`](screenshots/app-eq-editor.png) | **App EQ editor** for Spotify (EQ on), with the live spectrum and the output strip |
| [`settings-general.png`](screenshots/settings-general.png) | **Settings window**, General pane |
| [`settings-permissions.png`](screenshots/settings-permissions.png) | **Settings window**, Permissions pane |
| [`settings-about.png`](screenshots/settings-about.png) | **Settings window**, About pane |

Not captured yet: the **Volume HUD** (it needs an output without volume control, such as HDMI), the **Save Preset
dialog** and the **Import AutoEq dialog**.

## Taking them again

Each one is a single window captured without its shadow: `screencapture -x -o -l <window ID> <file>.png`. A window's
ID comes from `CGWindowListCopyWindowInfo` (owner `VolumeEQ`; the menu bar panel is the window at layer 25).

- Menu bar panel: `open "volumeeq://panel"`. The panel closes when another app takes focus, so capture it right
  away. An app row's › opens its app details.
- EQ editors: `open "volumeeq://equalizer"` and `open "volumeeq://equalizer?app=com.spotify.client"`. Play some
  music first and wait a few seconds, so the spectrum and its max / min traces fill in.
- Settings window: the gear button in the menu bar panel's footer; then select each pane in the sidebar.
