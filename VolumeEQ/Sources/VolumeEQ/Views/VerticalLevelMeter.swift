import SwiftUI

/// Colours shared by all LED-style meters.
enum MeterPalette {
    static let green = Color(red: 0.36, green: 0.95, blue: 0.16)
    static let yellow = Color(red: 1.0, green: 0.89, blue: 0.0)
    static let red = Color(red: 1.0, green: 0.16, blue: 0.10)
    static let background = Color(white: 0.06)
    static let unlitOpacity = 0.13

    /// Zone colour for a position on a meter whose scale runs from `floor` dBFS to 0 dBFS:
    /// green below −20 dBFS, yellow below −6 dBFS, red above.
    static func color(atFraction position: Double, floor: Double) -> Color {
        let decibels = floor * (1 - position)
        return decibels >= -6 ? red : decibels >= -20 ? yellow : green
    }
}

/// Vertical segmented level meter for one equalizer band. Lit segments show the level after the EQ; the white
/// mark shows the level before it, so the EQ's effect on that band is visible at a glance.
struct VerticalLevelMeter: View {
    /// After processing (linear). nil = no measurement (drawn unlit).
    var level: Float?
    /// Before processing (linear), drawn as a white mark.
    var marker: Float?
    /// Bands carry less energy than the full signal, so the scale reaches lower than the panel meters.
    var floorDecibels: Double = -48
    var segmentPitch: CGFloat = 4

    var body: some View {
        Canvas { context, size in
            let count = max(6, Int(size.height / segmentPitch))
            let pitch = size.height / CGFloat(count)
            let lit = Int((LevelMeters.displayFraction(level ?? 0, floor: floorDecibels) * Double(count)).rounded(.up))
            for index in 0..<count { // 0 = bottom
                let position = (Double(index) + 0.5) / Double(count)
                let color = MeterPalette.color(atFraction: position, floor: floorDecibels)
                let rect = CGRect(x: 1, y: size.height - CGFloat(index + 1) * pitch + 0.75,
                                  width: size.width - 2, height: pitch - 1.5)
                context.fill(Path(rect), with: .color(index < lit ? color : color.opacity(MeterPalette.unlitOpacity)))
            }
            if let marker, marker > 0 {
                let y = size.height * (1 - LevelMeters.displayFraction(marker, floor: floorDecibels))
                context.fill(Path(CGRect(x: 0, y: y - 0.75, width: size.width, height: 1.5)), with: .color(.white.opacity(0.9)))
            }
        }
        .background(RoundedRectangle(cornerRadius: 2).fill(MeterPalette.background))
        .accessibilityElement()
        .accessibilityLabel("Band level")
        .accessibilityValue(level.map { $0 > 0 ? String(format: "%.0f dB", 20 * log10($0)) : "silent" } ?? "No signal")
    }
}

/// The live meter beside one fader of an open equalizer editor: the analyzer band nearest to the fader's frequency.
struct BandMeter: View {
    @Environment(MixerModel.self) private var model
    let target: EqualizerTarget
    let frequency: Double

    var body: some View {
        let levels = model.meters.spectra[target]?.levels(near: frequency)
        VerticalLevelMeter(
            level: levels.map { OutputStripView.linear($0.output) },
            marker: levels.map { OutputStripView.linear($0.input) },
            floorDecibels: -60,
            segmentPitch: 3.5
        )
    }
}

/// Whether the editor's analyzer is live, or why it's dark.
struct LiveMeterCaption: View {
    @Environment(MixerModel.self) private var model
    let target: EqualizerTarget

    var body: some View {
        HStack(spacing: 5) {
            if model.meters.spectra[target] != nil {
                Circle().fill(MeterPalette.green).frame(width: 6, height: 6)
                    .shadow(color: MeterPalette.green.opacity(0.8), radius: 3)
                Text("LIVE").font(.system(size: 10, weight: .bold)).tracking(1)
            } else {
                Circle().fill(Color.white.opacity(0.25)).frame(width: 6, height: 6)
                Text(idleText)
            }
        }
        .font(.system(size: 10))
        .foregroundStyle(StudioPalette.label)
    }

    private var idleText: String {
        switch target {
        case .device(let uid, let name):
            uid == model.defaultOutput?.uid
                ? "Play something to see the spectrum."
                : "Live when \(name) is the current output."
        case .app(_, let name):
            "Play something in \(name) to see the spectrum."
        }
    }
}
