import AudioDSP
import SwiftUI

/// Plots the equalizer's combined magnitude response on a log-frequency axis (20 Hz – 20 kHz, ±15 dB).
struct ResponseCurveView: View {
    let equalizer: EqualizerSettings

    private let minFrequency = 20.0
    private let maxFrequency = 20_000.0
    private let decibelRange = 15.0

    var body: some View {
        Canvas { context, size in
            func x(_ frequency: Double) -> CGFloat {
                CGFloat(log10(frequency / minFrequency) / log10(maxFrequency / minFrequency)) * size.width
            }
            func y(_ decibels: Double) -> CGFloat {
                let clamped = min(max(decibels, -decibelRange), decibelRange)
                return CGFloat(0.5 - clamped / (2 * decibelRange)) * size.height
            }

            var grid = Path()
            for decibels in [-12.0, -6, 6, 12] {
                grid.move(to: CGPoint(x: 0, y: y(decibels)))
                grid.addLine(to: CGPoint(x: size.width, y: y(decibels)))
            }
            for frequency in [100.0, 1_000, 10_000] {
                grid.move(to: CGPoint(x: x(frequency), y: 0))
                grid.addLine(to: CGPoint(x: x(frequency), y: size.height))
            }
            context.stroke(grid, with: .color(.secondary.opacity(0.2)), lineWidth: 0.5)

            var zeroLine = Path()
            zeroLine.move(to: CGPoint(x: 0, y: y(0)))
            zeroLine.addLine(to: CGPoint(x: size.width, y: y(0)))
            context.stroke(zeroLine, with: .color(.secondary.opacity(0.5)), lineWidth: 0.5)

            var curve = Path()
            let steps = 240
            let frequencies = (0...steps).map { minFrequency * pow(maxFrequency / minFrequency, Double($0) / Double(steps)) }
            let response = equalizer.isEnabled
                ? equalizer.responseDB(at: frequencies)
                : [Double](repeating: 0, count: frequencies.count)
            for (index, frequency) in frequencies.enumerated() {
                let point = CGPoint(x: x(frequency), y: y(response[index]))
                if index == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            context.stroke(
                curve,
                with: .color(equalizer.isEnabled ? .accentColor : .secondary),
                style: StrokeStyle(lineWidth: 2, lineJoin: .round)
            )

            for (label, frequency) in [("100", 100.0), ("1k", 1_000), ("10k", 10_000)] {
                context.draw(
                    Text(label).font(.caption2).foregroundStyle(.secondary),
                    at: CGPoint(x: x(frequency) + 3, y: size.height - 2),
                    anchor: .bottomLeading
                )
            }
        }
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .controlBackgroundColor)))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Equalizer response curve")
    }
}
