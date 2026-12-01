import SwiftUI

/// A compact vertical slider for EQ bands. The fill grows from the 0 dB line towards the knob.
struct VerticalSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step = 0.5

    private let knobSize: CGFloat = 14

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height
            let usable = max(1, height - knobSize)
            let span = range.upperBound - range.lowerBound
            let fraction = (value - range.lowerBound) / span
            let zero = min(max((0 - range.lowerBound) / span, 0), 1)
            // Distance from the bottom edge for a given fraction of the range.
            let position = { (f: Double) in CGFloat(f) * usable + knobSize / 2 }

            ZStack(alignment: .bottom) {
                Capsule()
                    .fill(Color.secondary.opacity(0.25))
                    .frame(width: 4)
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 4, height: abs(position(fraction) - position(zero)))
                    .offset(y: -position(min(fraction, zero)))
                    .frame(maxHeight: .infinity, alignment: .bottom)
                Circle()
                    .fill(.white)
                    .overlay(Circle().stroke(Color.secondary.opacity(0.4), lineWidth: 0.5))
                    .shadow(radius: 1, y: 0.5)
                    .frame(width: knobSize, height: knobSize)
                    .offset(y: -(position(fraction) - knobSize / 2))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let fromBottom = height - drag.location.y - knobSize / 2
                        let f = min(max(Double(fromBottom / usable), 0), 1)
                        let raw = range.lowerBound + f * span
                        value = min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
                    }
            )
        }
        .frame(width: 24)
        .accessibilityElement()
        .accessibilityValue(String(format: "%+.1f dB", value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: break
            }
        }
    }
}
