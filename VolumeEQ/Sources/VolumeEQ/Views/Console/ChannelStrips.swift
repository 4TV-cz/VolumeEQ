import AudioDevices
import AudioDSP
import AudioTaps
import SwiftUI

/// One vertical channel of the menu bar panel's mixer console. From top to bottom, like the signal: routing, EQ, pan,
/// buttons, fader with meter, level, name. Every part has a fixed height, so the same parts line up across strips.
private struct ChannelStrip<Routing: View, Processing: View, Buttons: View, Fader: View, Readout: View, Name: View>: View {
    let width: CGFloat
    var isMain = false
    @ViewBuilder let routing: Routing
    @ViewBuilder let processing: Processing
    @ViewBuilder let buttons: Buttons
    @ViewBuilder let fader: Fader
    @ViewBuilder let readout: Readout
    @ViewBuilder let name: Name

    var body: some View {
        VStack(spacing: 7) {
            routing.frame(height: 20)
            processing.frame(height: 112, alignment: .top)
            HStack(spacing: 4) { buttons }
            fader.frame(height: ConsoleMetrics.faderHeight)
            readout
            name
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(isMain ? 0.12 : 0.07)))
        }
        .padding(6)
        .frame(width: width)
        .background(StudioPalette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(isMain ? 0.2 : 0.08)))
    }
}

/// A strip's equalizer (switch, Edit, preset) and pan knob: the same for an app and for the output.
private struct ChannelProcessing: View {
    @Environment(MixerModel.self) private var model
    @Environment(ConsoleInteraction.self) private var interaction
    let target: EqualizerTarget
    let id: String
    let equalizerHelp: String
    let editor: EditorSubject

    var body: some View {
        let equalizer = model.equalizer(for: target)
        let balance = model.balance(for: target)
        VStack(spacing: 4) {
            HStack(spacing: 4) {
                ConsoleButton(face: .text("EQ"), isOn: equalizer.isEnabled, label: equalizerHelp,
                              valueText: equalizer.isEnabled ? "On" : "Off") {
                    var updated = model.equalizer(for: target)
                    updated.isEnabled.toggle()
                    model.setEqualizer(updated, for: target)
                }
                ConsoleButton(face: .symbol("slider.vertical.3"), label: "Edit the equalizer…") {
                    EqualizerView.present(editor, model: model)
                }
            }
            EqualizerPresetMenu(target: target, style: .panel)
                .opacity(equalizer.isEnabled ? 1 : 0.55)
            RotaryKnob(
                value: Binding(get: { model.balance(for: target) }, set: { model.setBalance($0, for: target) }),
                dragStart: interaction.dragStart("pan \(id)"),
                accessibilityLabel: "Pan", accessibilityValue: PanFormat.label(balance)
            )
            .frame(width: 40, height: 40)
            .help("Pan: drag up or right to pan right · double-click to centre")
            .padding(.top, 2)
            Text(PanFormat.label(balance))
                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                .foregroundStyle(balance == 0 ? StudioPalette.label : .white.opacity(0.9))
        }
    }
}

private struct NamePlate<Icon: View>: View {
    let title: String
    @ViewBuilder let icon: Icon

    var body: some View {
        VStack(spacing: 2) {
            icon.frame(width: 18, height: 18)
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.9))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 3)
        }
    }
}

/// One application's channel.
struct AppChannelStrip: View {
    @Environment(MixerModel.self) private var model
    @Environment(ConsoleInteraction.self) private var interaction
    let app: AudioApp

    var body: some View {
        let settings = model.settings(for: app)
        let target = EqualizerTarget.app(bundleID: app.bundleID, name: app.name)
        ChannelStrip(width: ConsoleMetrics.appWidth) {
            PanelMenu(title: outputTitle(settings), help: "Where \(app.name) plays: \(outputName(settings))") {
                CheckmarkItem(title: "System Default", isSelected: settings.outputDeviceUID == nil) {
                    model.setOutputDevice(nil, for: app)
                }
                Divider()
                ForEach(model.pickerDevices(.output, keeping: settings.outputDeviceUID)) { device in
                    CheckmarkItem(
                        title: device.name, isSelected: settings.outputDeviceUID == device.uid,
                        systemImage: device.transportType.symbolName(for: .output)
                    ) {
                        model.setOutputDevice(device.uid, for: app)
                    }
                }
            }
        } processing: {
            ChannelProcessing(target: target, id: app.bundleID, equalizerHelp: "Equalizer for \(app.name)",
                              editor: EditorSubject(target))
        } buttons: {
            ConsoleButton(face: .text("M"), isOn: settings.isMuted, tint: MeterPalette.red, label: "Mute \(app.name)",
                          valueText: settings.isMuted ? "On" : "Off") { model.toggleMute(app) }
            ConsoleButton(face: .symbol("arrow.counterclockwise"), label: "Reset \(app.name): volume, pan, equalizer and output") {
                model.reset(app)
            }
            .disabled(settings.isDefault)
        } fader: {
            HStack(spacing: 5) {
                ConsoleFader(
                    position: FaderLaw.position(for: settings.volume), ticks: FaderLaw.gainTicks,
                    dragStart: interaction.dragStart("volume \(app.bundleID)"),
                    label: "\(app.name) volume", valueText: "\(percent(settings))%",
                    onReset: { model.setVolume(1, for: app) }
                ) { model.setVolume(FaderLaw.gain(at: $0), for: app) }
                .help("\(percent(settings))% · double-click for 0 dB (100%)")
                ChannelMeter(key: app.bundleID)
            }
        } readout: {
            ConsoleReadout(text: FaderLaw.decibels(settings.volume) + " dB",
                           tint: settings.volume > 1 ? .orange : .white.opacity(0.9))
        } name: {
            NamePlate(title: app.name) {
                Image(nsImage: model.icon(for: app))
                    .resizable()
                    .overlay(alignment: .bottomTrailing) {
                        if app.isPlaying { Circle().fill(.green).frame(width: 6, height: 6) }
                    }
            }
            .overlay(alignment: .topTrailing) {
                if let error = model.tapErrors[app.bundleID] { ErrorMark(message: error) }
            }
            .help("\(app.name) (\(app.bundleID))")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(app.name) channel")
    }

    private func percent(_ settings: AppAudioSettings) -> Int { Int((settings.volume * 100).rounded()) }

    private func outputTitle(_ settings: AppAudioSettings) -> String {
        settings.outputDeviceUID == nil ? "Default" : outputName(settings)
    }

    private func outputName(_ settings: AppAudioSettings) -> String {
        guard let uid = settings.outputDeviceUID else { return "System Default" }
        return model.outputDevices.first { $0.uid == uid }?.name ?? "Unavailable device"
    }
}

/// The current input or output device's channel. The output is the console's main channel: everything ends there.
struct DeviceChannelStrip: View {
    @Environment(MixerModel.self) private var model
    @Environment(ConsoleInteraction.self) private var interaction
    let direction: AudioDirection

    private var isOutput: Bool { direction == .output }
    private var current: AudioDevice? { isOutput ? model.defaultOutput : model.defaultInput }
    private var volume: Float { isOutput ? model.outputVolume : model.inputVolume }
    private var isMuted: Bool { isOutput ? model.outputMuted : model.inputMuted }
    private var percent: String { "\(Int((volume * 100).rounded()))%" }
    private var isAdjustable: Bool { current != nil && model.canAdjustVolume(direction) }

    var body: some View {
        ChannelStrip(width: isOutput ? ConsoleMetrics.outputWidth : ConsoleMetrics.inputWidth, isMain: isOutput) {
            PanelMenu(title: current?.name ?? "No device", help: "\(isOutput ? "Output" : "Input") device: \(current?.name ?? "none")") {
                ForEach(model.pickerDevices(direction, keeping: current?.uid)) { device in
                    CheckmarkItem(
                        title: device.name, isSelected: device.id == current?.id,
                        systemImage: device.transportType.symbolName(for: direction)
                    ) {
                        model.selectDefault(device, direction: direction)
                    }
                }
            }
        } processing: {
            if isOutput, let target = model.defaultOutputTarget, let device = current {
                ChannelProcessing(target: target, id: "output", equalizerHelp: "Equalizer for everything played on \(device.name)",
                                  editor: .currentOutput)
            } else {
                Color.clear
            }
        } buttons: {
            ConsoleButton(
                face: isOutput ? .text("M") : .symbol(isMuted ? "mic.slash.fill" : "mic.fill"), isOn: isMuted,
                tint: MeterPalette.red, label: isOutput ? "Mute the output" : "Mute the input", valueText: isMuted ? "On" : "Off"
            ) { model.toggleMute(direction: direction) }
            .disabled(!isAdjustable)
        } fader: {
            HStack(spacing: isOutput ? 10 : 5) {
                ConsoleFader(
                    position: Double(volume), ticks: FaderLaw.percentTicks,
                    capTint: isOutput ? StudioPalette.curve : .white,
                    dragStart: interaction.dragStart(isOutput ? "output" : "input"),
                    label: isOutput ? "Output volume" : "Input volume", valueText: percent
                ) { model.setVolume(Float($0), direction: direction) }
                .disabled(!isAdjustable)
                if isOutput {
                    ChannelMeter(key: TapCoordinator.systemKey, barWidth: 11, showsScale: true)
                        .help("Output level (left / right), after the volume.")
                }
            }
        } readout: {
            ConsoleReadout(text: percent)
        } name: {
            NamePlate(title: current?.name ?? "No device") {
                Image(systemName: current?.transportType.symbolName(for: direction) ?? "questionmark")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .overlay(alignment: .topTrailing) {
                if isOutput, let error = model.tapErrors[TapCoordinator.systemKey] { ErrorMark(message: error) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isOutput ? "Output channel" : "Input channel")
    }
}

/// Marks the strip an error message under the console belongs to.
private struct ErrorMark: View {
    let message: String

    var body: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 10))
            .foregroundStyle(.yellow)
            .padding(3)
            .help(message)
            .accessibilityLabel(message)
    }
}
