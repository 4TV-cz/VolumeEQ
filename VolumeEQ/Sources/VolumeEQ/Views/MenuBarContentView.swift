import AudioTaps
import SwiftUI

/// The menu bar panel: what drops down from the menu bar icon (docs/screens.md). A mixing console: the applications'
/// channel strips on the left, the input and output devices on the right.
struct MenuBarContentView: View {
    @Environment(MixerModel.self) private var model
    @Environment(PanelLayout.self) private var layout: PanelLayout?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: ConsoleMetrics.sectionGap) {
                AppsSection()
                Rectangle().fill(StudioPalette.border).frame(width: 1)
                DevicesSection()
            }
            .fixedSize()
            ErrorMessages()
            if model.permission == .denied {
                PermissionBanner()
            }
            footer
        }
        // As wide as the console: long messages wrap instead of stretching the panel.
        .frame(width: AppsSection.width(model, layout) + ConsoleMetrics.fixedWidth - 2 * ConsoleMetrics.padding)
        .padding(ConsoleMetrics.padding)
        // Meters (and their listen-only taps) run only while the panel is actually on screen.
        .background(WindowVisibilityReader { visible in
            if visible {
                model.refreshPermission()
                model.reloadProcesses()
            }
            model.setMetersVisible(visible)
        })
    }

    private var footer: some View {
        HStack {
            FooterIconButton(symbol: "gearshape", label: "Settings…") { SettingsView.present(model: model) }
            Spacer()
            FooterIconButton(symbol: "rectangle.portrait.and.arrow.right", label: "Quit VolumeEQ") { NSApp.terminate(nil) }
        }
    }
}

/// Icon-only footer button; the label is the tooltip and the VoiceOver name.
struct FooterIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(label)
        .accessibilityLabel(label)
    }
}

struct SectionHeader: View {
    let title: String

    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .bold))
            .tracking(1.2)
            .foregroundStyle(StudioPalette.label)
            .lineLimit(1)
            .frame(height: 12)
    }
}

/// Layout limits the panel controller sets for the content (absent outside the menu bar panel).
@MainActor @Observable
final class PanelLayout {
    /// The applications section never gets wider than this (less on narrow screens); more apps scroll.
    var appsMaxWidth = ConsoleMetrics.maxAppsWidth
}

/// The left side of the console: one channel strip per app.
struct AppsSection: View {
    @Environment(MixerModel.self) private var model
    @Environment(PanelLayout.self) private var layout: PanelLayout?

    /// All strips, up to what fits the screen.
    static func width(_ model: MixerModel, _ layout: PanelLayout?) -> CGFloat {
        min(ConsoleMetrics.appsWidth(count: model.apps.count), layout?.appsMaxWidth ?? ConsoleMetrics.maxAppsWidth)
    }

    var body: some View {
        let contentWidth = ConsoleMetrics.appsWidth(count: model.apps.count)
        let width = Self.width(model, layout)
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Applications")
            if model.apps.isEmpty {
                Text("Apps appear here while they play audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(12)
                    .frame(width: width)
                    .frame(maxHeight: .infinity)
                    .background(RoundedRectangle(cornerRadius: 8).fill(StudioPalette.panel.opacity(0.5)))
            } else {
                ScrollView(.horizontal, showsIndicators: contentWidth > width) {
                    HStack(alignment: .top, spacing: ConsoleMetrics.stripSpacing) {
                        ForEach(model.apps) { app in
                            AppChannelStrip(app: app)
                        }
                    }
                }
                .scrollDisabled(contentWidth <= width)
                .frame(width: width)
            }
        }
    }
}

/// The right side of the console: the current input and output device.
struct DevicesSection: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: ConsoleMetrics.stripSpacing) {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Input")
                DeviceChannelStrip(direction: .input)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    SectionHeader(title: "Output")
                    Spacer(minLength: 0)
                    if model.outputUsesSoftwareVolume {
                        Text("SOFTWARE")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.orange)
                            .help("This device has no volume control of its own; VolumeEQ adjusts the volume in software.")
                            .accessibilityLabel("Software volume")
                    }
                }
                .frame(width: ConsoleMetrics.outputWidth)
                DeviceChannelStrip(direction: .output)
            }
        }
    }
}

/// Why a strip's audio processing fails, in full under the console (the strip itself only has room for a mark).
struct ErrorMessages: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        let messages = [model.tapErrors[TapCoordinator.systemKey].map { "Output: \($0)" }].compactMap { $0 }
            + model.apps.compactMap { app in model.tapErrors[app.bundleID].map { "\(app.name): \($0)" } }
        if !messages.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(messages, id: \.self) { Text($0).font(.caption).foregroundStyle(.red) }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct PermissionBanner: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 4) {
                Text("Per-app control needs System Audio Recording permission.")
                    .font(.callout)
                Button("Open Privacy & Security…") { model.openPrivacySettings() }
                    .buttonStyle(.link)
            }
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 8).fill(.yellow.opacity(0.12)))
    }
}
