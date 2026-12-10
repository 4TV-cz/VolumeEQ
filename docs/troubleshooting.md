# Troubleshooting

[← Documentation](index.md) · [VolumeEQ](../README.md)

See what the taps are doing: start/stop/errors, plus each tap's input → output peak every 5 s. An input of
"silent" while the app plays means no audio is arriving. Use the full path, because in zsh `log` is a shell builtin:

```bash
/usr/bin/log stream --level info --predicate 'subsystem BEGINSWITH "VolumeEQ"'
/usr/bin/log show --last 30m --predicate 'subsystem BEGINSWITH "VolumeEQ"'     # persisted start/stop/errors
```

| Symptom | Cause / fix |
| --- | --- |
| App goes silent as soon as you touch its slider | Permission not granted, so the tap delivers silence while the app is muted. Grant System Audio Recording, or `tccutil reset AudioCapture com.fourtv.volumeeq` and retry. VolumeEQ removes taps when it detects `.denied`. |
| Permission prompt after every rebuild | Ad-hoc signature. Check `make signing-cert`; `make app` should print "Signing with identity: AppBar Local Signing". |
| "No audio reached VolumeEQ for 5 s…" under an app | The watchdog removed a silent tap (permission missing). Grant it, then move the app's slider to retry. |
| Music app (e.g. Spotify) pauses a few seconds after you press play or move a slider | Usually **not** VolumeEQ: connected Bluetooth headphones with a wear sensor / Speak-to-Chat send an AVRCP *Pause* while not worn. Check the sender with `/usr/bin/log show --last 10m --predicate 'process == "mediaremoted" AND eventMessage CONTAINS "command = Pause"' \| grep -o "SenderBundleIdentifier = <[^>]*>"`; `com.apple.bluetoothd` means the headphones. Disconnect them or turn off their auto-pause. |
| Volume keys do nothing / macOS shows its own HUD | Keys are only taken over while the default output has no volume control. Check *Settings window → General* (volume keys) and *Permissions* (Accessibility). |
| VolumeEQ doesn't respond: clicking the menu bar icon does nothing | Save what it's doing before you quit it: `/usr/bin/sample VolumeEQ 3 -file ~/Desktop/VolumeEQ-sample.txt`. The main thread (`com.apple.main-thread`) shows where it's stuck; a frozen app logs nothing, so the log ends where it froze. Then `pkill -9 VolumeEQ` and open it again. |
| The output meter is lower than the meter of the only app playing | Normal: an app's meter shows what the app plays, the output meter what is left after the device's own volume (a headset at 42 % is about 18 dB lower). `volumectl volume output` prints that difference. |
| `volumectl tap` meter says "silent" | Your terminal app lacks System Audio Recording permission. |
| App not listed | It only appears while playing (plus 60 s), or if it has saved settings. Check `volumectl processes`. |
| Browser tab audio listed under a helper name | No owner rule matched (see [Finding apps](implementation-notes.md#finding-apps-audioappresolver)); extend `AudioAppResolver.owningApplication`. |
| Volume slider disabled for a device | The device has no hardware volume control (common for HDMI/DisplayPort). |
| `swift test`: "plugin for module 'TestingMacros' not found" | Use `make test` (adds the CLT plugin path). |
| "plugin for module 'SwiftUIMacros' not found" | You used `@State` in a Command-Line-Tools build. See [Requirements](development.md#requirements). |
| Crackles under heavy load | Increase the aggregate's buffer size; make sure nothing allocates in `AudioProcessor.process`. |
