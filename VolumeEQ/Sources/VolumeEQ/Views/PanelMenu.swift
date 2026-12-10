import SwiftUI

/// The one dropdown style used throughout the menu bar panel: a dark slot as wide as its channel strip, like the
/// routing and insert slots of a mixing console. Device pickers, the EQ preset menu and app output pickers all use it.
struct PanelMenu<Items: View>: View {
    let title: String
    /// Tooltip with the full text, when the slot is too narrow for it.
    var help: String?
    @ViewBuilder let items: () -> Items

    var body: some View {
        Menu {
            items()
        } label: {
            HStack(spacing: 2) {
                Text(title)
                    .font(.system(size: 10, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(StudioPalette.label)
            }
            .foregroundStyle(.white.opacity(0.88))
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 4).fill(StudioPalette.plot))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(StudioPalette.border))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help(help ?? title)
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
