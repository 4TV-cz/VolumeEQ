import AppKit
import SwiftUI

/// Opens regular windows (equalizer, settings) from the menu bar panel.
///
/// Managed with AppKit rather than SwiftUI `Window` scenes so an `LSUIElement` app has full control over
/// when windows appear and can bring itself to the front.
@MainActor
final class WindowPresenter {
    static let shared = WindowPresenter()

    private var windows: [String: NSWindow] = [:]
    static let editorPrefix = "eq."
    /// Posted (object: the window) whenever a window is shown, so the menu bar panel can decide whether to close even
    /// if macOS doesn't make the new window key (for example when VolumeEQ isn't allowed to activate).
    static let didShowWindow = Notification.Name("VolumeEQ.WindowPresenter.didShowWindow")

    /// Whether `window` is an equalizer editor.
    func isEditorWindow(_ window: NSWindow) -> Bool {
        windows.contains { $0.key.hasPrefix(Self.editorPrefix) && $0.value === window }
    }

    /// Whether any equalizer editor is on screen.
    var hasVisibleEditor: Bool {
        windows.contains { $0.key.hasPrefix(Self.editorPrefix) && $0.value.isVisible }
    }

    /// - Parameters:
    ///   - appearance: forces the window's appearance (the equalizer editor is always dark).
    ///   - background: window colour behind a transparent title bar, so the content runs up to the top.
    func show<Content: View>(id: String, title: String, appearance: NSAppearance? = nil, background: NSColor? = nil,
                             @ViewBuilder content: () -> Content) {
        if let window = windows[id] {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            NotificationCenter.default.post(name: Self.didShowWindow, object: window)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        if let appearance { window.appearance = appearance }
        if let background {
            window.backgroundColor = background
            window.titlebarAppearsTransparent = true
        }
        window.center()
        windows[id] = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        NotificationCenter.default.post(name: Self.didShowWindow, object: window)
    }
}
