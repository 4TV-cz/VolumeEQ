import AppKit
import os
import SwiftUI

// Note: this target avoids `@State`. In the macOS 27 SDK `@State` is a compiler macro whose plugin ships only
// with Xcode, so using it would break Command-Line-Tools-only builds. Long-lived state lives in `MixerModel`.
@main
struct VolumeEQApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    // The App value is created once per launch, so a plain reference keeps the model alive.
    private let model: MixerModel

    init() {
        // Exit before touching any audio if another VolumeEQ is already running: it owns the taps.
        guard SingleInstanceLock.acquire() else {
            Logger(subsystem: "VolumeEQ", category: "app")
                .notice("Another VolumeEQ is already running (see \(SingleInstanceLock.lockPath, privacy: .public)); exiting")
            exit(0)
        }
        model = MixerModel()
        model.start()
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView()
                .environment(model)
        } label: {
            Image(systemName: model.menuBarSymbol)
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // The bundled app sets LSUIElement; this also keeps unbundled `swift run` builds out of the Dock.
        NSApp.setActivationPolicy(.accessory)
    }
}
