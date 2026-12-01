import SwiftUI

/// The one dropdown style used throughout the menu bar panel: plain text with a chevron, no button border and no
/// focus ring (like Control Center). Device pickers, the EQ preset picker and app output pickers all use it so they
/// look identical.
struct PanelMenu<Items: View>: View {
    let title: String
    var maxCharacters = 26
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            // The menu button is AppKit-backed and ignores SwiftUI frames on its label, so shorten long names here.
            Text(Self.shortened(title, to: maxCharacters))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .focusEffectDisabled()
        .fixedSize()
        .help(title)
    }

    static func shortened(_ text: String, to limit: Int) -> String {
        guard text.count > limit, limit > 1 else { return text }
        return String(text.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// A menu item that shows a checkmark when selected (for pickers built from `Menu`).
struct CheckmarkItem: View {
    let title: String
    let isSelected: Bool
    var systemImage: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else if let systemImage {
                Label(title, systemImage: systemImage)
            } else {
                Text(title)
            }
        }
    }
}
