import AppKit
import Observation
import os
import SwiftUI

private let panelLog = Logger(subsystem: "VolumeEQ", category: "panel")

/// VolumeEQ's menu bar icon and its drop-down panel.
///
/// Replaces SwiftUI's `MenuBarExtra`, which always closes its panel when another window takes focus. This one closes
/// on the usual triggers (click elsewhere, another app activates, another VolumeEQ window takes focus, Esc, clicking
/// the icon), except that it can stay open while an equalizer editor is open (Settings → "Keep the menu panel open…").
@MainActor
final class StatusItemController: NSObject {
    private let model: MixerModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let panel: StatusPanel
    private var globalClickMonitor: Any?
    private var observers: [NSObjectProtocol] = []

    init(model: MixerModel) {
        self.model = model
        let content = MenuBarContentView()
            .environment(model)
            .background(VisualEffectBackground(material: .popover))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
        panel = StatusPanel(rootView: content)
        super.init()

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
            button.setAccessibilityTitle("VolumeEQ")
        }
        panel.onEscape = { [weak self] in self?.closePanel() }
        updateIcon()
        observeIcon()
    }

    var isPanelOpen: Bool { panel.isVisible }

    // MARK: Icon

    private func updateIcon() {
        let image = NSImage(systemSymbolName: model.menuBarSymbol, accessibilityDescription: "VolumeEQ")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    /// Re-renders the icon whenever the output volume / mute changes.
    private func observeIcon() {
        withObservationTracking {
            _ = model.menuBarSymbol
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.updateIcon()
                self?.observeIcon()
            }
        }
    }

    // MARK: Open / close

    @objc private func togglePanel() {
        if panel.isVisible { closePanel() } else { openPanel() }
    }

    func openPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        // Size to the SwiftUI content before positioning (on first open AppKit hasn't measured it yet).
        if let content = panel.contentViewController?.view {
            let fitting = content.fittingSize
            if fitting.width > 0, fitting.height > 0 { panel.setContentSize(fitting) }
        }
        let width = panel.frame.width
        let x = min(max(buttonFrame.midX - width / 2, screenFrame.minX + 8), screenFrame.maxX - width - 8)
        panel.anchorTopLeft(NSPoint(x: x, y: buttonFrame.minY - 5))

        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        button.highlight(true)
        startWatchingForDismissal()
        panelLog.debug("Panel opened (keep open while editing: \(self.model.keepsPanelOpenWhileEditing))")
    }

    func closePanel() {
        panelLog.debug("Panel closed")
        stopWatchingForDismissal()
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
    }

    /// The panel stays up while an equalizer editor is open, if the user asked for that.
    private func shouldStayOpen(focusing window: NSWindow? = nil) -> Bool {
        guard model.keepsPanelOpenWhileEditing else { return false }
        if let window, WindowPresenter.shared.isEditorWindow(window) { return true }
        return WindowPresenter.shared.hasVisibleEditor
    }

    private func startWatchingForDismissal() {
        stopWatchingForDismissal()
        // Clicks in other apps, the desktop or other menu bar items.
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.shouldStayOpen() else { return }
                self.closePanel()
            }
        }
        let center = NotificationCenter.default
        // Another VolumeEQ window is shown (editor, settings) or takes focus (also alerts, clicks on open windows).
        for name in [WindowPresenter.didShowWindow, NSWindow.didBecomeKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let window, window !== self.panel, self.panel.isVisible else { return }
                    let stay = self.shouldStayOpen(focusing: window)
                    panelLog.debug("Window '\(window.title, privacy: .public)' shown/focused → \(stay ? "keep panel" : "close panel", privacy: .public)")
                    if !stay { self.closePanel() }
                }
            })
        }
        // Another app becomes active.
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.shouldStayOpen() else { return }
                self.closePanel()
            }
        })
    }

    private func stopWatchingForDismissal() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        globalClickMonitor = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }
}

/// Borderless, translucent panel that hangs from the menu bar and grows downwards as its content changes.
final class StatusPanel: NSPanel {
    var onEscape: (() -> Void)?
    private var anchoredTopLeft: NSPoint?

    init<Content: View>(rootView: Content) {
        super.init(contentRect: .zero, styleMask: [.borderless, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: rootView)
        host.sizingOptions = [.preferredContentSize] // the panel follows the SwiftUI content size
        contentViewController = host
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .ignoresCycle, .transient]
        animationBehavior = .utilityWindow
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    func anchorTopLeft(_ point: NSPoint) {
        anchoredTopLeft = point
        setFrameTopLeftPoint(point)
    }

    /// Keep the top edge under the menu bar when the content grows or shrinks.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        if let anchor = anchoredTopLeft {
            frame.origin = NSPoint(x: anchor.x, y: anchor.y - frame.height)
        }
        super.setFrame(frame, display: flag)
        invalidateShadow()
    }
}

/// AppKit vibrancy behind SwiftUI content.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
    }
}
