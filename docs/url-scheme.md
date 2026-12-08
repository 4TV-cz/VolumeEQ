# Opening VolumeEQ from other apps

[← Documentation](index.md) · [VolumeEQ](../README.md)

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

`volumeeq://equalizer` opens the Output EQ editor, and `volumeeq://equalizer?app=<bundle ID>` (for example
`com.spotify.client`) that app's App EQ editor.

AppBar's Volume widget (`../appBar`) shows a small arrow for this when VolumeEQ is installed. The code is in
`Support/PanelRequest.swift` (parsing and placement) and `StatusItemController.handle(_:)`.
