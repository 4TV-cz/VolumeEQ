import Foundation

/// Status of the "System Audio Recording" privacy permission (TCC service `kTCCServiceAudioCapture`).
///
/// There is no public API to query it. This uses the TCC framework's preflight SPI when available and
/// reports `.unknown` otherwise. Creating the first process tap triggers the system prompt; the app must
/// have `NSAudioCaptureUsageDescription` in its Info.plist.
public enum AudioCapturePermission {
    public enum Status: String, Sendable, Equatable {
        case unknown
        case notDetermined
        case authorized
        case denied
    }

    public static var status: Status {
        guard let preflight = preflightFunction else { return .unknown }
        switch preflight(service, nil) {
        case 0: return .authorized
        case 1: return .denied
        default: return .notDetermined
        }
    }

    /// Deep link to System Settings → Privacy & Security → Screen & System Audio Recording.
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
    )!

    private static var service: CFString { "kTCCServiceAudioCapture" as CFString }

    private typealias PreflightFunction = @convention(c) (CFString, CFDictionary?) -> Int32

    private static let preflightFunction: PreflightFunction? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW),
              let symbol = dlsym(handle, "TCCAccessPreflight")
        else { return nil }
        return unsafeBitCast(symbol, to: PreflightFunction.self)
    }()
}
