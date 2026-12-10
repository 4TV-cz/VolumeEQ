import AudioDSP
import SwiftUI

/// An equalizer editor window. The output editor follows the current output device (title included); with no
/// output device it says so.
struct EqualizerView: View {
    @Environment(MixerModel.self) private var model
    let subject: EditorSubject
    /// Owned by the window for as long as it exists.
    let interaction: EditorInteraction

    static func present(_ subject: EditorSubject, model: MixerModel) {
        WindowPresenter.shared.show(
            id: subject.windowID, title: title(model.target(for: subject)),
            appearance: NSAppearance(named: .darkAqua), background: StudioPalette.backgroundNSColor
        ) {
            EqualizerView(subject: subject, interaction: EditorInteraction()).environment(model)
        }
    }

    static func present(_ target: EqualizerTarget, model: MixerModel) {
        present(EditorSubject(target), model: model)
    }

    static func title(_ target: EqualizerTarget?) -> String {
        target?.title ?? "Output EQ"
    }

    var body: some View {
        let target = model.target(for: subject)
        Group {
            if let target {
                EqualizerEditor(target: target)
            } else {
                Text("No output device")
                    .font(.system(size: 13))
                    .foregroundStyle(StudioPalette.label)
                    .frame(width: 640, height: 240)
            }
        }
        .padding(16)
        .background(StudioPalette.background)
        .environment(\.colorScheme, .dark)
        .environment(interaction)
        // The analyzer runs only while this window is on screen.
        .background(WindowVisibilityReader { visible in model.setEditorVisible(subject, visible) })
        .background(WindowTitleUpdater(title: Self.title(target)))
    }
}

/// The studio equalizer editor for one target: a live L / R spectrum with max and min traces behind the EQ curve
/// (drag its nodes), one fader per band with its level, and an output strip with meters, peak / max / min readouts
/// and the pan knob.
private struct EqualizerEditor: View {
    @Environment(MixerModel.self) private var model
    @Environment(EditorInteraction.self) private var interaction
    let target: EqualizerTarget

    var body: some View {
        let equalizer = model.equalizer(for: target)
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                header(equalizer)
                SpectrumChartView(target: target, equalizer: equalizer) { index, gain in
                    var updated = model.equalizer(for: target)
                    updated.setGain(gain, forBand: index)
                    model.setEqualizer(updated, for: target)
                }
                .frame(height: 280)
                ChartLegend(target: target)
                faders(equalizer)
            }
            .frame(width: max(620, EqualizerMetrics.faderBankWidth(bands: equalizer.bands.count)))
            OutputStripView(target: target)
        }
    }

    private func header(_ equalizer: EqualizerSettings) -> some View {
        HStack(spacing: 12) {
            PowerButton(isOn: binding({ $0.isEnabled }, { $0.isEnabled = $1 }))
            VStack(alignment: .leading, spacing: 1) {
                Text(target.name)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                Text("\(target.scope) · \(equalizer.presetName ?? (equalizer.isGraphic ? "Custom" : "Imported curve"))")
                    .font(.system(size: 11))
                    .foregroundStyle(StudioPalette.label)
            }
            Spacer()
            Toggle("Auto headroom", isOn: binding({ $0.isAutoPreampEnabled }, { $0.isAutoPreampEnabled = $1 }))
                .toggleStyle(.checkbox)
                .help("""
                    Keeps the preamp at 0 dB: only the frequencies you change get louder or quieter. If a boost \
                    would clip, the level is lowered just for those moments.
                    """)
            EqualizerPresetMenu(target: target)
                .fixedSize()
        }
    }

    private func faders(_ equalizer: EqualizerSettings) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: EqualizerMetrics.bandSpacing) {
                BandColumn(
                    label: "Pre",
                    detail: equalizer.isAutoPreampEnabled ? "auto" : nil,
                    name: "Preamp",
                    value: binding({ $0.effectivePreamp }, { $0.setPreamp($1) }),
                    range: EqualizerSettings.preampRange,
                    dragStart: interaction.drags.dragStart("preamp")
                )
                Rectangle().fill(StudioPalette.border).frame(width: 1)
                ForEach(equalizer.bands.indices, id: \.self) { index in
                    let band = equalizer.bands[index]
                    BandColumn(
                        label: Self.label(for: band.frequency),
                        detail: Self.detail(for: band.type),
                        name: Self.spokenName(for: band.frequency),
                        // The layout can change under a live binding (AutoEq import ↔ preset): read safely.
                        value: binding({ $0.bands.indices.contains(index) ? $0.bands[index].gain : 0 },
                                       { $0.setGain($1, forBand: index) }),
                        range: EqualizerSettings.gainRange,
                        isEditable: band.type.usesGain,
                        dragStart: interaction.drags.dragStart("band \(index)")
                    ) {
                        BandMeter(target: target, frequency: band.frequency)
                            .frame(width: EqualizerMetrics.meterWidth)
                    }
                }
            }
            .frame(height: EqualizerMetrics.faderBankHeight)
            .opacity(equalizer.isEnabled ? 1 : 0.5)
            Text("Drag a fader or a node on the curve · double-click either to reset it to 0 dB")
                .font(.system(size: 10))
                .foregroundStyle(StudioPalette.label)
        }
        .padding(EqualizerMetrics.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(StudioPalette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(StudioPalette.border))
    }

    // MARK: Helpers

    /// A binding that always reads the live settings from the model and writes a modified copy back.
    private func binding<Value>(
        _ get: @escaping (EqualizerSettings) -> Value,
        _ set: @escaping (inout EqualizerSettings, Value) -> Void
    ) -> Binding<Value> {
        Binding(
            get: { get(model.equalizer(for: target)) },
            set: { value in
                var updated = model.equalizer(for: target)
                set(&updated, value)
                model.setEqualizer(updated, for: target)
            }
        )
    }

    static func label(for frequency: Double) -> String {
        if frequency >= 1_000 {
            let k = frequency / 1_000
            return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return "\(Int(frequency.rounded()))"
    }

    /// "32 Hz band", "1 kHz band", "2.5 kHz band".
    static func spokenName(for frequency: Double) -> String {
        frequency >= 1_000 ? "\(label(for: frequency).dropLast()) kHz band" : "\(label(for: frequency)) Hz band"
    }

    static func detail(for type: FilterType) -> String? {
        switch type {
        case .peaking: nil
        case .lowShelf: "LS"
        case .highShelf: "HS"
        case .lowPass: "LP"
        case .highPass: "HP"
        }
    }
}

/// One channel of the fader bank, built like a channel of the menu bar panel: fader with its scale (and the band's
/// live meter), level display, name.
private struct BandColumn<Meter: View>: View {
    /// On the name plate: "1k".
    let label: String
    var detail: String?
    /// For VoiceOver: "1 kHz band".
    let name: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isEditable = true
    @Binding var dragStart: Double?
    @ViewBuilder var meter: Meter

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                ConsoleFader(
                    position: FaderLaw.position(decibels: value, in: range), ticks: FaderLaw.equalizerTicks(in: range),
                    dragStart: $dragStart, label: name, valueText: FaderLaw.label(decibels: value) + " dB",
                    accessibilityStep: FaderLaw.equalizerStep / (range.upperBound - range.lowerBound),
                    onReset: { set(0) }
                ) { set(FaderLaw.decibels(at: $0, in: range)) }
                .disabled(!isEditable)
                meter
            }
            ConsoleReadout(text: FaderLaw.label(decibels: value))
            VStack(spacing: 1) {
                Text(label)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                Text(detail ?? " ")
                    .font(.system(size: 9, weight: .medium))
                    .foregroundStyle(StudioPalette.label)
            }
        }
        .frame(width: Meter.self == EmptyView.self ? EqualizerMetrics.preampWidth : EqualizerMetrics.bandWidth)
    }

    /// Every write reaches the audio engine, so only real changes are written.
    private func set(_ decibels: Double) {
        if decibels != value, isEditable { value = decibels }
    }
}

extension BandColumn where Meter == EmptyView {
    init(label: String, detail: String? = nil, name: String, value: Binding<Double>, range: ClosedRange<Double>,
         dragStart: Binding<Double?>) {
        self.init(label: label, detail: detail, name: name, value: value, range: range, dragStart: dragStart) { EmptyView() }
    }
}

/// Sizes of the EQ editor's fader bank.
enum EqualizerMetrics {
    static let meterWidth: CGFloat = 8
    static let preampWidth = ConsoleFader.scaleWidth + ConsoleFader.capWidth
    static let bandWidth = preampWidth + 3 + meterWidth
    static let bandSpacing: CGFloat = 7
    static let padding: CGFloat = 12
    static let faderBankHeight: CGFloat = 244

    /// The bank with all its bands: Pre, the line, one column per band.
    static func faderBankWidth(bands: Int) -> CGFloat {
        2 * padding + preampWidth + bandSpacing + 1 + CGFloat(bands) * (bandSpacing + bandWidth)
    }
}

/// The equalizer's on / bypass switch.
private struct PowerButton: View {
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "power")
                    .font(.system(size: 11, weight: .bold))
                Text(isOn ? "ON" : "BYPASS")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
            }
            .foregroundStyle(isOn ? Color.black : .white.opacity(0.6))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Capsule().fill(isOn ? StudioPalette.power : Color.white.opacity(0.08)))
            .shadow(color: isOn ? StudioPalette.power.opacity(0.5) : .clear, radius: 6)
        }
        .buttonStyle(.plain)
        .help(isOn ? "Equalizer on: click to bypass it" : "Equalizer bypassed: click to switch it on")
        .accessibilityLabel("Equalizer")
        .accessibilityValue(isOn ? "On" : "Bypassed")
    }
}

/// What the chart's lines mean, and whether it's live.
private struct ChartLegend: View {
    let target: EqualizerTarget

    var body: some View {
        HStack(spacing: 14) {
            swatch(StudioPalette.left, "Left")
            swatch(StudioPalette.right, "Right")
            line(dash: [], "Max")
            line(dash: [3, 3], "Min")
            swatch(StudioPalette.input, "Before EQ", filled: false)
            swatch(StudioPalette.curve, "EQ curve", filled: false)
            Spacer()
            LiveMeterCaption(target: target)
        }
        .font(.system(size: 10))
        .foregroundStyle(StudioPalette.label)
    }

    private func swatch(_ color: Color, _ title: String, filled: Bool = true) -> some View {
        HStack(spacing: 5) {
            if filled {
                RoundedRectangle(cornerRadius: 2).fill(color.opacity(0.6)).frame(width: 10, height: 8)
            } else {
                Capsule().fill(color).frame(width: 12, height: 2)
            }
            Text(title)
        }
    }

    private func line(dash: [CGFloat], _ title: String) -> some View {
        HStack(spacing: 5) {
            Canvas { context, size in
                var path = Path()
                path.move(to: CGPoint(x: 0, y: size.height / 2))
                path.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                context.stroke(path, with: .color(.white.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: dash))
            }
            .frame(width: 14, height: 6)
            Text(title)
        }
    }
}
