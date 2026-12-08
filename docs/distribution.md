# Distribution

[← Documentation](index.md) · [VolumeEQ](../README.md)

| Channel | Viable? | Why |
| --- | --- | --- |
| **Developer ID + notarization** (website, Homebrew cask) | ✅ recommended | Hardened runtime, no sandbox; private SPI used for app grouping/permission status is acceptable outside the App Store. |
| Mac App Store | ⚠️ not as-is | Requires App Sandbox and forbids private SPI (`responsibility_get_pid_responsible_for_pid`, TCC preflight). Process taps under the sandbox are untested here. |

`make release` builds `release/VolumeEQ-<version>.zip` and `.dmg` signed with the local identity from `../_cert`.
They run on this Mac; other Macs need right-click → Open, because the certificate is only trusted here. For
public builds, sign with a Developer ID and notarize by hand until `release.sh` does it ([TODO.md](../TODO.md), phase 7):

```bash
SIGN_IDENTITY="Developer ID Application: Your Company (TEAMID)" make app
ditto -c -k --keepParent build/VolumeEQ.app build/VolumeEQ.zip
xcrun notarytool submit build/VolumeEQ.zip --keychain-profile "notary" --wait
xcrun stapler staple build/VolumeEQ.app
```
