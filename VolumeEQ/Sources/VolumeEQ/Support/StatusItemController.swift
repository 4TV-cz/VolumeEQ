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
    /// The last click outside the panel that closed it: a click on another app's button that sends
    /// `volumeeq://panel` closes the panel first, and then the request must not open it again (a toggle).
    private var lastOutsideClose: (time: Date, location: NSPoint)?
    /// Whether the open panel hangs from the menu bar icon (it is placed again when the screens change).
    private var openedFromStatusItem = false
    private let layout = PanelLayout()

    init(model: MixerModel) {
        self.model = model
        let content = MenuBarContentView()
            .environment(model)
            .environment(layout)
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
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.screensChanged() }
        }
    }

    /// Resolution, arrangement or a display came or went: place the panel again under the icon; a panel opened
    /// for another app's button closes (that button may have moved).
    private func screensChanged() {
        guard panel.isVisible else { return }
        if openedFromStatusItem { openPanel() } else { closePanel() }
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

    /// Opens the panel under the menu bar icon.
    func openPanel() {
        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        show(beside: buttonFrame, edge: .top, screen: buttonWindow.screen ?? NSScreen.main, gap: 5)
        openedFromStatusItem = true
        button.highlight(true)
    }

    /// A `volumeeq://panel` request: toggles the panel, beside the caller's button when it says where that is.
    func handle(_ request: PanelRequest) {
        if panel.isVisible {
            closePanel()
            return
        }
        // The click on the caller's button already closed the panel (the global click monitor saw it first). Without
        // a rect the click can't be matched to the button, so any click in the last second counts.
        if let close = lastOutsideClose, Date().timeIntervalSince(close.time) < 1,
           request.rect.map({ $0.insetBy(dx: -2, dy: -2).contains(close.location) }) ?? true {
            lastOutsideClose = nil
            panelLog.debug("Panel request from the click that just closed it: staying closed")
            return
        }
        guard let rect = request.rect else {
            openPanel()
            return
        }
        let screen = PanelPlacement.screen(for: rect)
        let edge = request.resolvedEdge(in: screen?.frame ?? rect)
        show(beside: rect, edge: edge, screen: screen, gap: 6)
        openedFromStatusItem = false
    }

    private func show(beside rect: NSRect, edge: PanelRequest.Edge, screen: NSScreen?, gap: CGFloat) {
        // Size to the SwiftUI content before positioning (on first open AppKit hasn't measured it yet).
        if let content = panel.contentViewController?.view {
            let fitting = content.fittingSize
            if fitting.width > 0, fitting.height > 0 { panel.setContentSize(fitting) }
        }
        let visible = screen?.visibleFrame ?? rect
        let bounds = PanelPlacement.bounds(in: visible)
        panel.bounds = bounds
        // Short screen: limit the apps list so the whole panel fits (it scrolls). It applies on the next layout,
        // and the panel follows its content size.
        layout.appsMaxHeight = PanelPlacement.appsMaxHeight(
            panelHeight: panel.frame.height, appsHeight: layout.appsHeight, available: bounds.height
        )
        panel.anchor(PanelPlacement.anchor(for: panel.frame.size, beside: rect, edge: edge, in: visible, gap: gap))
        lastOutsideClose = nil
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        startWatchingForDismissal()
        panelLog.debug("Panel opened from the \(edge.rawValue, privacy: .public) edge (keep open while editing: \(self.model.keepsPanelOpenWhileEditing))")
    }

    func closePanel() {
        panelLog.debug("Panel closed")
        stopWatchingForDismissal()
        panel.orderOut(nil)
        statusItem.button?.highlight(false)
        model.saveSettings()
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
                self.lastOutsideClose = (Date(), NSEvent.mouseLocation)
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

/// Borderless, translucent panel that hangs from the menu bar and grows downwards as its content changes — or, opened
/// from a bar at the bottom of the screen, stands on it and grows upwards.
final class StatusPanel: NSPanel {
    /// The corner that stays put while the content grows or shrinks.
    enum Anchor: Equatable {
        case topLeft(NSPoint)
        case bottomLeft(NSPoint)
    }

    var onEscape: (() -> Void)?
    /// The area the panel must stay in while its content grows (see `PanelPlacement.bounds`).
    var bounds: NSRect?
    private var anchored: Anchor?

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

    func anchor(_ anchor: Anchor) {
        anchored = anchor
        setFrame(frame, display: false)
    }

    /// Keep the anchored corner in place when the content grows or shrinks.
    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        var frame = frameRect
        switch anchored {
        case .topLeft(let p): frame.origin = NSPoint(x: p.x, y: p.y - frame.height)
        case .bottomLeft(let p): frame.origin = p
        case nil: break
        }
        if let bounds {
            var keepBottom = false
            if case .bottomLeft = anchored { keepBottom = true }
            frame.origin = PanelPlacement.origin(of: frame, keptIn: bounds, keepBottom: keepBottom)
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
