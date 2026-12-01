import AppKit
import SwiftUI

/// Reports whether the window hosting this view is on screen.
///
/// `MenuBarExtra` panels are ordered out rather than closed, and SwiftUI's `onAppear`/`onDisappear` don't fire
/// reliably for them — so watch the hosting window's key and occlusion state instead.
///
/// It also clears the initial keyboard focus whenever the window becomes key: otherwise AppKit focuses the first
/// control (the Output device dropdown) and draws a focus ring around it. Tab still moves focus into the controls.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        ObserverView(onChange: onChange)
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: @MainActor (Bool) -> Void
        private var observers: [NSObjectProtocol] = []
        private var lastReported: Bool?

        init(onChange: @escaping @MainActor (Bool) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
            guard let window else {
                report(false)
                return
            }
            let names = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.willCloseNotification,
            ]
            for name in names {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    let becameKey = note.name == NSWindow.didBecomeKeyNotification
                    MainActor.assumeIsolated {
                        self?.evaluate(closing: closing)
                        if becameKey { self?.clearInitialFocus() }
                    }
                })
            }
            evaluate(closing: false)
            if window.isKeyWindow { clearInitialFocus() }
        }

        /// Runs after AppKit has picked its initial first responder for the newly key window.
        private func clearInitialFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let window = self?.window else { return }
                window.makeFirstResponder(nil)
            }
        }

        private func evaluate(closing: Bool) {
            guard let window, !closing else {
                report(false)
                return
            }
            report(window.isVisible && window.occlusionState.contains(.visible))
        }

        private func report(_ visible: Bool) {
            guard visible != lastReported else { return }
            lastReported = visible
            onChange(visible)
        }
    }
}
