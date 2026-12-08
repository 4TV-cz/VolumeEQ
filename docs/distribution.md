# Distribution

[← Documentation](index.md) · [VolumeEQ](../README.md)

| Channel | Viable? | Why |
| --- | --- | --- |
| **Developer ID + notarization** (website, Homebrew cask) | ✅ recommended | Hardened runtime, no sandbox; private SPI used for app grouping/permission status is acceptable outside the App Store. |
| Mac App Store | ⚠️ not as-is | Requires App Sandbox and forbids private SPI (`responsibility_get_pid_responsible_for_pid`, TCC preflight). Process taps under the sandbox are untested here. |

`make release` builds `release/VolumeEQ-<version>.zip` and `.dmg` signed with the local identity from `../_cert`.
They run on this Mac. On other Macs, macOS blocks the first launch, because the certificate is only trusted here and
the app isn't notarized: the user clicks **Open Anyway** in System Settings → Privacy & Security (the README's
Install section says how). These builds are attached to [GitHub Releases](https://github.com/4TV-cz/VolumeEQ/releases)
as they are, built on Apple Silicon (arm64 only).

To publish them as a GitHub Release: tag the release commit `v<version>`, then
`gh release create v<version> release/<version>/VolumeEQ-<version>.dmg release/<version>/VolumeEQ-<version>.zip
release/<version>/SHA256SUMS.txt`.

For builds that open without a warning, sign with a Developer ID and notarize by hand until `release.sh` does it
([TODO.md](../TODO.md), phase 7):

```bash
SIGN_IDENTITY="Developer ID Application: Your Company (TEAMID)" make app
ditto -c -k --keepParent build/VolumeEQ.app build/VolumeEQ.zip
xcrun notarytool submit build/VolumeEQ.zip --keychain-profile "notary" --wait
xcrun stapler staple build/VolumeEQ.app
```
