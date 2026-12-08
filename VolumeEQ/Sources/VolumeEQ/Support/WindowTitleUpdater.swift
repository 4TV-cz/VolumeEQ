import AppKit
import SwiftUI

/// Keeps the hosting window's title in step with the content (the output EQ editor follows the current output).
struct WindowTitleUpdater: NSViewRepresentable {
    let title: String

    func makeNSView(context: Context) -> TitleView {
        TitleView(title: title)
    }

    func updateNSView(_ view: TitleView, context: Context) {
        view.title = title
    }

    final class TitleView: NSView {
        var title: String {
            didSet { apply() }
        }

        init(title: String) {
            self.title = title
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        private func apply() {
            if let window, window.title != title { window.title = title }
        }
    }
}
