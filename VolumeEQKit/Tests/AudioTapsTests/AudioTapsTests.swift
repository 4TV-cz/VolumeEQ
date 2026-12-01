import Foundation
import Testing
@testable import AudioTaps

@Suite struct SilenceWatchdogTests {
    @Test func tripsAfterThresholdOfSilenceWhilePlaying() {
        var watchdog = SilenceWatchdog(threshold: 5)
        for _ in 0..<4 {
            let tripped = watchdog.update(key: "app", inputPeak: 0, sourceIsPlaying: true, elapsed: 1)
            #expect(!tripped)
        }
        let tripped = watchdog.update(key: "app", inputPeak: 0, sourceIsPlaying: true, elapsed: 1)
        #expect(tripped)
    }

    @Test func audioOrPausedSourceResetsTheTimer() {
        var watchdog = SilenceWatchdog(threshold: 3)
        _ = watchdog.update(key: "app", inputPeak: 0, sourceIsPlaying: true, elapsed: 2)
        _ = watchdog.update(key: "app", inputPeak: 0.01, sourceIsPlaying: true, elapsed: 1) // audio arrived
        let afterAudio = watchdog.update(key: "app", inputPeak: 0, sourceIsPlaying: true, elapsed: 2)
        #expect(!afterAudio)
        _ = watchdog.update(key: "app", inputPeak: 0, sourceIsPlaying: false, elapsed: 10) // not playing
        let afterPause = watchdog.update(key: "app", inputPeak: 0, sourceIsPlaying: true, elapsed: 2)
        #expect(!afterPause)
    }

    @Test func keysAreIndependent() {
        var watchdog = SilenceWatchdog(threshold: 1)
        let silent = watchdog.update(key: "a", inputPeak: 0, sourceIsPlaying: true, elapsed: 1)
        let audible = watchdog.update(key: "b", inputPeak: 0.5, sourceIsPlaying: true, elapsed: 1)
        #expect(silent)
        #expect(!audible)
    }
}

@Suite struct AppResolverTests {
    @Test(arguments: [
        ("/Applications/Google Drive.app/Contents/MacOS/Google Drive", "/Applications/Google Drive.app"),
        ("/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper", "/Applications/Google Chrome.app"),
    ])
    func outermostAppBundle(path: String, expected: String) {
        #expect(AudioAppResolver.outermostAppBundle(forExecutable: path)?.path == expected)
    }

    @Test func systemServicesHaveNoAppBundle() {
        let path = "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.GPU.xpc/Contents/MacOS/com.apple.WebKit.GPU"
        #expect(AudioAppResolver.outermostAppBundle(forExecutable: path) == nil)
    }
}
