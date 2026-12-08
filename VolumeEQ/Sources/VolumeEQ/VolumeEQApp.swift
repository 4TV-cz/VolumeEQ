import AppKit
import os

// Note: this target avoids `@State`. In the macOS 27 SDK `@State` is a compiler macro whose plugin ships only
// with Xcode, so using it would break Command-Line-Tools-only builds. Long-lived state lives in `MixerModel`.

/// Plain AppKit entry point. VolumeEQ manages all of its windows itself (menu bar panel, equalizer editors,
/// settings), so it doesn't use SwiftUI's `App` lifecycle, which would open a placeholder window at launch.
/// SwiftUI is used for the views inside those windows.
@main
enum VolumeEQMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: MixerModel?
    private var statusItem: StatusItemController?
    /// A `volumeeq://panel` request that launched the app, handled once the panel exists.
    private var pendingPanelRequest: PanelRequest?
    /// A `volumeeq://equalizer` request that launched the app, handled once the model exists.
    private var pendingEditorRequest: EditorRequest?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Before touching any audio: only one VolumeEQ may run, since two would both tap the same apps.
        SingleInstanceLock.becomeTheOnlyInstance()
        // The bundled app sets LSUIElement; this also keeps unbundled `swift run` builds out of the Dock.
        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = Self.makeMainMenu()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = MixerModel()
        model.start()
        self.model = model
        statusItem = StatusItemController(model: model)
        if let request = pendingPanelRequest {
            pendingPanelRequest = nil
            statusItem?.handle(request)
        }
        if let request = pendingEditorRequest {
            pendingEditorRequest = nil
            openEditor(request)
        }
        // A second launch (another copy, `open -n`, the binary run directly) asks this one to show its panel.
        DistributedNotificationCenter.default().addObserver(
            forName: SingleInstanceLock.showPanelNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.showPanel() }
        }
    }

    /// Launched again from Finder or Spotlight while running: show the panel (there is no window to bring up).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return false
    }

    private func showPanel() {
        guard let statusItem, !statusItem.isPanelOpen else { return }
        statusItem.openPanel()
    }

    /// `volumeeq://panel[?rect=x,y,w,h&edge=bottom]` from another app (a dock or bar button): toggles the panel there.
    /// `volumeeq://equalizer[?app=<bundle ID>]` opens an equalizer editor.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let request = EditorRequest(url: url) {
                if model != nil { openEditor(request) } else { pendingEditorRequest = request }
                continue
            }
            guard let request = PanelRequest(url: url) else {
                Logger(subsystem: "VolumeEQ", category: "app").notice("Ignoring URL \(url.absoluteString, privacy: .public)")
                continue
            }
            if let statusItem { statusItem.handle(request) } else { pendingPanelRequest = request }
        }
    }

    private func openEditor(_ request: EditorRequest) {
        guard let model else { return }
        guard let target = model.target(for: request) else {
            Logger(subsystem: "VolumeEQ", category: "app").notice("No output device for an equalizer request")
            return
        }
        EqualizerView.present(target, model: model)
    }

    /// Never shown (menu bar app), but provides the standard shortcuts in VolumeEQ's windows:
    /// ⌘Q, ⌘W and text editing (⌘X/⌘C/⌘V/⌘A) in the preset-name field.
    private static func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Quit VolumeEQ", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "VolumeEQ", action: nil, keyEquivalent: "").submenu = appMenu

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = editMenu

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu

        return main
    }
}
