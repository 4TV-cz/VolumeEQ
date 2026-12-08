import SwiftUI

/// Segmented stereo peak meter ("LED ladder"): one row per channel, green → yellow → red, unlit segments dimmed.
///
/// Scale −40 … 0 dBFS: green up to −20 dBFS, yellow up to −6 dBFS, red above.
struct StereoLevelMeter: View {
    /// nil = no measurement available (drawn fully unlit).
    var level: StereoLevel?
    var rowHeight: CGFloat = 5
    /// Width of one segment plus the gap after it.
    var segmentPitch: CGFloat = 4

    static let yellowFrom = LevelMeters.displayFraction(powf(10, -20 / 20)) // −20 dBFS
    static let redFrom = LevelMeters.displayFraction(powf(10, -6 / 20))     // −6 dBFS

    private static let green = MeterPalette.green
    private static let yellow = MeterPalette.yellow
    private static let red = MeterPalette.red

    private let inset: CGFloat = 2
    private let rowGap: CGFloat = 2
    private let segmentGap: CGFloat = 1.5

    var body: some View {
        Canvas { context, size in
            let usableWidth = size.width - 2 * inset
            let count = max(8, Int(usableWidth / segmentPitch))
            let pitch = usableWidth / CGFloat(count)
            let channels = [level?.left ?? 0, level?.right ?? 0]

            for (row, value) in channels.enumerated() {
                let lit = Int((LevelMeters.displayFraction(value) * Double(count)).rounded(.up))
                let y = inset + CGFloat(row) * (rowHeight + rowGap)
                for index in 0..<count {
                    let position = (Double(index) + 0.5) / Double(count)
                    let color = position >= Self.redFrom ? Self.red : position >= Self.yellowFrom ? Self.yellow : Self.green
                    let rect = CGRect(x: inset + CGFloat(index) * pitch, y: y, width: pitch - segmentGap, height: rowHeight)
                    context.fill(
                        Path(roundedRect: rect, cornerRadius: min(1, rect.width / 2)),
                        with: .color(index < lit ? color : color.opacity(MeterPalette.unlitOpacity))
                    )
                }
            }
        }
        .frame(height: 2 * rowHeight + rowGap + 2 * inset)
        .background(RoundedRectangle(cornerRadius: 3).fill(MeterPalette.background))
        .accessibilityElement()
        .accessibilityLabel("Level meter")
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        guard let level else { return "No signal" }
        func describe(_ value: Float) -> String {
            value > 0 ? String(format: "%.0f dB", 20 * log10(value)) : "silent"
        }
        return "Left \(describe(level.left)), right \(describe(level.right))"
    }
}
