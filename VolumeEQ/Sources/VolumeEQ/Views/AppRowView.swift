import AudioDSP
import AudioTaps
import SwiftUI

/// One application: icon, mute, volume (0–200 %) and an expandable detail area.
struct AppRowView: View {
    @Environment(MixerModel.self) private var model
    let app: AudioApp

    var body: some View {
        let settings = model.settings(for: app)
        let isExpanded = model.expandedApps.contains(app.bundleID)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(nsImage: model.icon(for: app))
                    .resizable()
                    .frame(width: 20, height: 20)
                    .overlay(alignment: .bottomTrailing) {
                        if app.isPlaying {
                            Circle().fill(.green).frame(width: 6, height: 6)
                        }
                    }
                Text(app.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 92, alignment: .leading)
                    .help(app.bundleID)

                Button {
                    model.toggleMute(app)
                } label: {
                    Image(systemName: settings.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .foregroundStyle(settings.isMuted ? .red : .secondary)
                        .frame(width: 16)
                }
                .buttonStyle(.borderless)

                VStack(spacing: 2) {
                    Slider(
                        value: Binding(get: { model.settings(for: app).volume }, set: { model.setVolume($0, for: app) }),
                        in: AppAudioSettings.volumeRange
                    )
                    .controlSize(.small)
                    // Only apps with a tap are measured.
                    if let level = model.meters.levels[app.bundleID] {
                        StereoLevelMeter(level: level, rowHeight: 4, segmentPitch: 3.5)
                    }
                }

                Text("\(Int((settings.volume * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(settings.volume > 1 ? .orange : .secondary)
                    .frame(width: 40, alignment: .trailing)

                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { model.toggleExpanded(app) }
                } label: {
                    Image(systemName: "chevron.right")
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 12)
                }
                .buttonStyle(.borderless)
            }

            if isExpanded {
                AppDetailView(app: app, settings: settings)
                    .padding(.leading, 28)
            }
            if let error = model.tapErrors[app.bundleID] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 28)
            }
        }
    }
}

struct AppDetailView: View {
    @Environment(MixerModel.self) private var model
    let app: AudioApp
    let settings: AppAudioSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Output").font(.callout)
                Spacer()
                PanelMenu(title: outputTitle) {
                    CheckmarkItem(title: "System Default", isSelected: settings.outputDeviceUID == nil) {
                        model.setOutputDevice(nil, for: app)
                    }
                    Divider()
                    ForEach(model.outputDevices) { device in
                        CheckmarkItem(
                            title: device.name,
                            isSelected: settings.outputDeviceUID == device.uid,
                            systemImage: device.transportType.symbolName(for: .output)
                        ) {
                            model.setOutputDevice(device.uid, for: app)
                        }
                    }
                }
            }

            HStack {
                Text("Balance").font(.callout)
                Slider(
                    value: Binding(get: { settings.balance }, set: { model.setBalance($0, for: app) }),
                    in: -1...1
                ) {
                    EmptyView()
                } minimumValueLabel: {
                    Text("L").font(.caption2)
                } maximumValueLabel: {
                    Text("R").font(.caption2)
                }
                .controlSize(.small)
            }

            HStack {
                Toggle("Equalizer", isOn: Binding(
                    get: { settings.equalizer.isEnabled },
                    set: { enabled in
                        var equalizer = settings.equalizer
                        equalizer.isEnabled = enabled
                        model.setEqualizer(equalizer, for: target)
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                Text(settings.equalizer.presetName ?? "Custom")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Edit…") { EqualizerView.present(target, model: model) }
                Button("Reset") { model.reset(app) }
                    .disabled(settings.isDefault)
            }
            .buttonStyle(.borderless)
            .font(.callout)
        }
    }

    private var target: EqualizerTarget { .app(bundleID: app.bundleID, name: app.name) }

    private var outputTitle: String {
        guard let uid = settings.outputDeviceUID else { return "System Default" }
        return model.outputDevices.first { $0.uid == uid }?.name ?? "Unavailable device"
    }
}
