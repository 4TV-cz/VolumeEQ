import AudioDevices
import AudioTaps
import SwiftUI

/// The panel shown from the menu bar icon.
struct MenuBarContentView: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DeviceVolumeSection(direction: .output)
            DeviceVolumeSection(direction: .input)
            Divider()
            OutputEqualizerRow()
            Divider()
            AppsSection()
            if model.permission == .denied {
                PermissionBanner()
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 380)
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
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

/// Default output or input device: picker, volume slider and mute.
struct DeviceVolumeSection: View {
    @Environment(MixerModel.self) private var model
    let direction: AudioDirection

    private var devices: [AudioDevice] { direction == .output ? model.outputDevices : model.inputDevices }
    private var current: AudioDevice? { direction == .output ? model.defaultOutput : model.defaultInput }
    private var volume: Float { direction == .output ? model.outputVolume : model.inputVolume }
    private var isMuted: Bool { direction == .output ? model.outputMuted : model.inputMuted }
    private var isSoftware: Bool { direction == .output && model.outputUsesSoftwareVolume }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                SectionHeader(title: direction == .output ? "Output" : "Input")
                if isSoftware {
                    Text("SOFTWARE VOLUME")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                        .help("This device has no volume control of its own; VolumeEQ adjusts the volume in software.")
                }
                Spacer()
                PanelMenu(title: current?.name ?? "No device") {
                    ForEach(devices) { device in
                        CheckmarkItem(
                            title: device.name,
                            isSelected: device.id == current?.id,
                            systemImage: device.transportType.symbolName(for: direction)
                        ) {
                            model.selectDefault(device, direction: direction)
                        }
                    }
                }
            }
            HStack(spacing: 8) {
                Button {
                    model.toggleMute(direction: direction)
                } label: {
                    Image(systemName: muteSymbol)
                        .frame(width: 18)
                }
                .buttonStyle(.borderless)
                .help(isMuted ? "Unmute" : "Mute")

                Slider(
                    value: Binding(get: { Double(volume) }, set: { model.setVolume(Float($0), direction: direction) }),
                    in: 0...1
                )
                Text("\(Int((volume * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
            .disabled(current == nil || !model.canAdjustVolume(direction))
            if direction == .output {
                StereoLevelMeter(level: model.meters.levels[TapCoordinator.systemKey], rowHeight: 8, segmentPitch: 4.5)
                    .help("Output level (left / right). Measured while VolumeEQ processes this output, e.g. with Output EQ on.")
            }
        }
    }

    private var muteSymbol: String {
        if direction == .input { return isMuted ? "mic.slash.fill" : "mic.fill" }
        return isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
    }
}

/// EQ of the current default output device (each device remembers its own).
struct OutputEqualizerRow: View {
    @Environment(MixerModel.self) private var model

    var body: some View {
        if let target = model.defaultOutputTarget, let device = model.defaultOutput {
            let equalizer = model.equalizer(for: target)
            HStack {
                Toggle(isOn: Binding(
                    get: { model.equalizer(for: target).isEnabled },
                    set: { enabled in
                        var updated = model.equalizer(for: target)
                        updated.isEnabled = enabled
                        model.setEqualizer(updated, for: target)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Output EQ")
                        Text(device.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)
                Spacer(minLength: 8)
                EqualizerPresetMenu(target: target, style: .panel)
                    .opacity(equalizer.isEnabled ? 1 : 0.6)
                Button("Edit…") { EqualizerView.present(.currentOutput, model: model) }
                    .buttonStyle(.borderless)
            }
            if let error = model.tapErrors[TapCoordinator.systemKey] {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }
}

/// Layout limits the panel controller sets for the content (absent outside the menu bar panel).
@MainActor @Observable
final class PanelLayout {
    /// The apps list never grows beyond this (lower on short screens).
    var appsMaxHeight = AppsSection.maxHeight
    /// The apps list's current height, as laid out.
    var appsHeight: CGFloat = 0
}

struct AppsSection: View {
    static let maxHeight: CGFloat = 360

    @Environment(MixerModel.self) private var model
    @Environment(PanelLayout.self) private var layout: PanelLayout?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Applications")
            if model.apps.isEmpty {
                Text("Apps appear here while they play audio.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(model.apps) { app in
                            AppRowView(app: app)
                        }
                    }
                }
                .frame(maxHeight: layout?.appsMaxHeight ?? Self.maxHeight)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { layout?.appsHeight = $0 }
            }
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
