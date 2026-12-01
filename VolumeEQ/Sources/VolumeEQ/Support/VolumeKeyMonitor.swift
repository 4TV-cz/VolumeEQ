import AppKit
import ApplicationServices

enum VolumeKey: Sendable {
    case up, down, mute
}

/// Intercepts the keyboard's volume keys with a Core Graphics event tap.
///
/// The handler decides per key press whether VolumeEQ handles it (it then swallows the event, so macOS doesn't
/// show its "volume not supported" HUD) or lets it through to macOS. Requires the Accessibility permission.
@MainActor
final class VolumeKeyMonitor {
    /// Returns true if the key press was handled.
    typealias Handler = @MainActor (VolumeKey, _ fineStep: Bool) -> Bool

    private let handler: Handler
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Key-ups are swallowed exactly when the matching key-down was.
    private var handledKeyDown = false

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var isRunning: Bool { tap != nil }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that sends the user to Privacy & Security → Accessibility.
    static func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static let accessibilitySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
    )!

    /// Starts intercepting. Returns false if Accessibility permission is missing (and asks for it).
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard Self.isTrusted else {
            Self.requestTrust()
            return false
        }
        let systemDefined = CGEventMask(1) << 14 // NX_SYSDEFINED: media keys
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: systemDefined,
            callback: volumeKeyTapCallback,
            userInfo: refcon
        ) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        return true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
    }

    fileprivate func reenable() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    /// Returns true to swallow the event.
    fileprivate func handle(keyCode: Int, isKeyDown: Bool, fineStep: Bool) -> Bool {
        let key: VolumeKey
        switch keyCode {
        case 0: key = .up    // NX_KEYTYPE_SOUND_UP
        case 1: key = .down  // NX_KEYTYPE_SOUND_DOWN
        case 7: key = .mute  // NX_KEYTYPE_MUTE
        default: return false
        }
        if isKeyDown {
            handledKeyDown = handler(key, fineStep)
            return handledKeyDown
        }
        return handledKeyDown
    }
}

/// C callback for the event tap. Runs on the main run loop (the tap's source is added there).
private func volumeKeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let monitor = Unmanaged<VolumeKeyMonitor>.fromOpaque(refcon).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { monitor.reenable() }
        return Unmanaged.passUnretained(event)
    }
    guard type.rawValue == 14, let nsEvent = NSEvent(cgEvent: event), nsEvent.subtype.rawValue == 8 else {
        return Unmanaged.passUnretained(event)
    }
    let data = nsEvent.data1
    let keyCode = (data & 0xFFFF_0000) >> 16
    let isKeyDown = ((data & 0xFF00) >> 8) == 0xA
    let fineStep = nsEvent.modifierFlags.contains([.shift, .option])
    let swallow = MainActor.assumeIsolated {
        monitor.handle(keyCode: keyCode, isKeyDown: isKeyDown, fineStep: fineStep)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}
