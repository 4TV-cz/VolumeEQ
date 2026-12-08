import AudioDSP
import SwiftUI

/// Equalizer editor: preamp (automatic or manual), presets (built-in and your own), AutoEq import,
/// one slider per band and a live response curve.
struct EqualizerView: View {
    @Environment(MixerModel.self) private var model
    let target: EqualizerTarget

    static func present(_ target: EqualizerTarget, model: MixerModel) {
        WindowPresenter.shared.show(id: target.windowID, title: target.title) {
            EqualizerView(target: target).environment(model)
        }
    }

    var body: some View {
        let equalizer = model.equalizer(for: target)
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Toggle("Enabled", isOn: binding({ $0.isEnabled }, { $0.isEnabled = $1 }))
                    .toggleStyle(.switch)
                Toggle("Auto headroom", isOn: binding({ $0.isAutoPreampEnabled }, { $0.isAutoPreampEnabled = $1 }))
                    .toggleStyle(.checkbox)
                    .help("""
                        Keeps the preamp at 0 dB: only the frequencies you change get louder or quieter. If a boost \
                        would clip, the level is lowered just for those moments.
                        """)
                Spacer()
                EqualizerPresetMenu(target: target)
            }

            ResponseCurveView(equalizer: equalizer)
                .frame(height: 110)
            LiveMeterCaption(target: target)

            HStack(alignment: .bottom, spacing: 6) {
                BandColumn(
                    label: "Pre",
                    detail: equalizer.isAutoPreampEnabled ? "auto" : nil,
                    value: binding({ $0.effectivePreamp }, { $0.setPreamp($1) }),
                    range: EqualizerSettings.preampRange
                )
                Divider().padding(.horizontal, 4)
                ForEach(equalizer.bands.indices, id: \.self) { index in
                    let band = equalizer.bands[index]
                    BandColumn(
                        label: Self.label(for: band.frequency),
                        detail: Self.detail(for: band.type),
                        value: binding({ $0.bands[index].gain }, { $0.setGain($1, forBand: index) }),
                        range: EqualizerSettings.gainRange,
                        isEditable: band.type.usesGain
                    ) {
                        BandMeter(target: target, index: index)
                            .frame(width: 7)
                    }
                }
            }
            .frame(height: 220)
            .opacity(equalizer.isEnabled ? 1 : 0.5)

            Text("Drag a slider to adjust · double-click to reset it to 0 dB")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(width: max(640, CGFloat(equalizer.bands.count) * 56 + 160))
        // Live band meters run only while this window is on screen.
        .background(WindowVisibilityReader { visible in model.setEditorVisible(target, visible) })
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

/// One slider column: value, slider (with an optional live meter beside it), frequency label.
struct BandColumn<Meter: View>: View {
    let label: String
    var detail: String?
    @Binding var value: Double
    let range: ClosedRange<Double>
    var isEditable = true
    @ViewBuilder var meter: Meter

    var body: some View {
        VStack(spacing: 6) {
            Text(String(format: "%+.1f", value))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            HStack(spacing: 3) {
                VerticalSlider(value: $value, range: range)
                    .onTapGesture(count: 2) { value = 0 }
                    .disabled(!isEditable)
                meter
            }
            Text(label)
                .font(.caption.monospacedDigit())
            Text(detail ?? " ")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(width: Meter.self == EmptyView.self ? 40 : 50)
    }
}

extension BandColumn where Meter == EmptyView {
    init(label: String, detail: String? = nil, value: Binding<Double>, range: ClosedRange<Double>) {
        self.init(label: label, detail: detail, value: value, range: range) { EmptyView() }
    }
}
