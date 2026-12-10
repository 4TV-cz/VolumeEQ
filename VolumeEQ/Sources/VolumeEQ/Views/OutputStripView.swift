import SwiftUI

/// The equalizer editor's right-hand strip: output meters per channel with held peak, the loudest and quietest
/// level since the last reset, and the pan (balance) knob.
struct OutputStripView: View {
    @Environment(MixerModel.self) private var model
    let target: EqualizerTarget

    static let meterFloor = -60.0

    var body: some View {
        let display = model.meters.spectra[target]
        VStack(spacing: 12) {
            HStack {
                Text("OUTPUT")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(StudioPalette.label)
                Spacer()
                Button {
                    model.meters.resetStatistics(target)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(StudioPalette.label)
                .help("Reset the max / min readouts and traces")
            }

            HStack(alignment: .top, spacing: 5) {
                channelMeter(display?.left)
                MeterScale(floor: Self.meterFloor)
                    .frame(width: 22)
                channelMeter(display?.right)
            }
            .frame(height: 196)

            readouts(display)

            Spacer(minLength: 0)
            Rectangle().fill(StudioPalette.border).frame(height: 1)

            PanControl(target: target)
        }
        .padding(12)
        .frame(width: 172)
        .frame(maxHeight: .infinity)
        .background(StudioPalette.panel)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(StudioPalette.border))
    }

    private func channelMeter(_ channel: SpectrumDisplay.Channel?) -> some View {
        VerticalLevelMeter(
            level: channel.map { Self.linear($0.level) },
            marker: channel.map { Self.linear($0.peakHold) },
            floorDecibels: Self.meterFloor,
            segmentPitch: 4
        )
        .frame(width: 18)
        .frame(maxWidth: .infinity)
    }

    private func readouts(_ display: SpectrumDisplay?) -> some View {
        Grid(horizontalSpacing: 6, verticalSpacing: 4) {
            GridRow {
                Text("")
                Text("L").foregroundStyle(StudioPalette.left)
                Text("R").foregroundStyle(StudioPalette.right)
            }
            .font(.system(size: 10, weight: .bold))
            row("PEAK", display?.left.peakHold, display?.right.peakHold, help: "Held peak of the last 1.5 s")
            row("MAX", display?.left.maximum, display?.right.maximum, help: "Loudest peak since the reset")
            row("MIN", display?.left.minimum, display?.right.minimum, help: "Quietest level while playing, since the reset")
        }
    }

    private func row(_ title: String, _ left: Double?, _ right: Double?, help: String) -> some View {
        GridRow {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(StudioPalette.label)
                .gridColumnAlignment(.leading)
            value(left)
            value(right)
        }
        .help(help)
    }

    private func value(_ decibels: Double?) -> some View {
        Text(Self.format(decibels))
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle((decibels ?? -.infinity) >= -1 ? MeterPalette.red : .white.opacity(0.88))
            .frame(width: 44, alignment: .trailing)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.35)))
    }

    /// "-12.3", or "-∞" for silence / no reading.
    static func format(_ decibels: Double?) -> String {
        guard let decibels, decibels > SpectrumDisplay.floor + 0.5 else { return "−∞" }
        return String(format: "%.1f", decibels).replacingOccurrences(of: "-", with: "−")
    }

    static func linear(_ decibels: Double) -> Float {
        decibels <= SpectrumDisplay.floor ? 0 : Float(pow(10, decibels / 20))
    }
}

/// dBFS labels beside the output meters.
struct MeterScale: View {
    let floor: Double

    var body: some View {
        Canvas { context, size in
            for decibels in [0.0, -6, -12, -20, -30, -40, -50, -60] {
                let fraction = (decibels - floor) / -floor
                let y = min(max(size.height * (1 - fraction), 5), size.height - 5)
                context.draw(
                    Text(String(format: "%.0f", abs(decibels)))
                        .font(.system(size: 8, weight: .medium).monospacedDigit())
                        .foregroundStyle(StudioPalette.label),
                    at: CGPoint(x: size.width / 2, y: y)
                )
            }
        }
    }
}

/// The pan knob with its value and what it applies to.
private struct PanControl: View {
    @Environment(MixerModel.self) private var model
    @Environment(EditorInteraction.self) private var interaction
    let target: EqualizerTarget

    var body: some View {
        let balance = model.balance(for: target)
        VStack(spacing: 6) {
            Text("PAN")
                .font(.system(size: 10, weight: .bold))
                .tracking(1.4)
                .foregroundStyle(StudioPalette.label)
            HStack(alignment: .center, spacing: 8) {
                Text("L").font(.system(size: 10, weight: .bold)).foregroundStyle(StudioPalette.left)
                RotaryKnob(
                    value: Binding(get: { model.balance(for: target) }, set: { model.setBalance($0, for: target) }),
                    dragStart: Binding(get: { interaction.knobDragStart }, set: { interaction.knobDragStart = $0 }),
                    accessibilityLabel: "Pan",
                    accessibilityValue: PanFormat.label(balance)
                )
                .frame(width: 70, height: 70)
                Text("R").font(.system(size: 10, weight: .bold)).foregroundStyle(StudioPalette.right)
            }
            Text(PanFormat.label(balance))
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.9))
                .frame(width: 56)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.35)))
            Text(caption)
                .font(.system(size: 9))
                .foregroundStyle(StudioPalette.label)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .help("Drag up or right to pan right · double-click to centre")
    }

    private var caption: String {
        switch target {
        case .device(_, let name): "Everything played on \(name)"
        case .app(_, let name): "\(name) only"
        }
    }
}

enum PanFormat {
    /// "C", "L 35", "R 100".
    static func label(_ balance: Double) -> String {
        let percent = Int((abs(balance) * 100).rounded())
        guard percent > 0 else { return "C" }
        return balance < 0 ? "L \(percent)" : "R \(percent)"
    }
}

/// A studio rotary knob: 270° sweep, value arc from the default position, drag up / right to turn it up.
struct RotaryKnob: View {
    @Binding var value: Double
    /// The value when the current drag began (kept by the owner: no `@State` in Command Line Tools builds).
    @Binding var dragStart: Double?
    var range: ClosedRange<Double> = -1...1
    var defaultValue = 0.0
    var tint = StudioPalette.curve
    var accessibilityLabel: String
    var accessibilityValue: String

    /// Points of drag for the whole range.
    static let dragSpan: CGFloat = 220
    static let sweep = 270.0

    /// The pointer's angle in degrees: 0 = straight up, clockwise positive, ±135 at the ends.
    static func angle(for value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        let fraction = span > 0 ? (min(max(value, range.lowerBound), range.upperBound) - range.lowerBound) / span : 0.5
        return -sweep / 2 + sweep * fraction
    }

    /// The value after dragging by `translation` from a drag that started at `start`: right and up turn it up.
    static func value(from start: Double, translation: CGSize, in range: ClosedRange<Double>) -> Double {
        let delta = Double((translation.width - translation.height) / dragSpan) * (range.upperBound - range.lowerBound)
        return min(max(start + delta, range.lowerBound), range.upperBound)
    }

    var body: some View {
        Canvas { context, size in
            let radius = min(size.width, size.height) / 2
            let scale = radius / 35 // drawn for a 70-point knob
            let lineWidth = max(2.5, 4 * scale)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            func point(_ degrees: Double, _ r: CGFloat) -> CGPoint {
                let radians = degrees * .pi / 180
                return CGPoint(x: center.x + r * CGFloat(sin(radians)), y: center.y - r * CGFloat(cos(radians)))
            }
            func arc(from start: Double, to end: Double, radius r: CGFloat) -> Path {
                var path = Path()
                let steps = max(2, Int(abs(end - start) / 3))
                for step in 0...steps {
                    let degrees = start + (end - start) * Double(step) / Double(steps)
                    if step == 0 { path.move(to: point(degrees, r)) } else { path.addLine(to: point(degrees, r)) }
                }
                return path
            }
            let track = radius - 3 * scale
            let current = Self.angle(for: value, in: range)
            let origin = Self.angle(for: defaultValue, in: range)
            context.stroke(arc(from: -Self.sweep / 2, to: Self.sweep / 2, radius: track),
                           with: .color(.white.opacity(0.1)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            if abs(current - origin) > 0.5 {
                context.stroke(arc(from: origin, to: current, radius: track),
                               with: .color(tint), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            }
            for degrees in [-Self.sweep / 2, 0, Self.sweep / 2] {
                let dot = point(degrees, radius - 10 * scale)
                context.fill(Path(ellipseIn: CGRect(x: dot.x - 1, y: dot.y - 1, width: 2, height: 2)),
                             with: .color(.white.opacity(0.35)))
            }
            let body = radius - 13 * scale
            let bodyRect = CGRect(x: center.x - body, y: center.y - body, width: 2 * body, height: 2 * body)
            context.fill(Path(ellipseIn: bodyRect.offsetBy(dx: 0, dy: 2)), with: .color(.black.opacity(0.45)))
            context.fill(
                Path(ellipseIn: bodyRect),
                with: .linearGradient(
                    Gradient(colors: [Color(white: 0.34), Color(white: 0.16)]),
                    startPoint: CGPoint(x: center.x, y: bodyRect.minY), endPoint: CGPoint(x: center.x, y: bodyRect.maxY)
                )
            )
            context.stroke(Path(ellipseIn: bodyRect.insetBy(dx: 0.5, dy: 0.5)), with: .color(.white.opacity(0.14)), lineWidth: 1)
            var pointer = Path()
            pointer.move(to: point(current, body * 0.3))
            pointer.addLine(to: point(current, body * 0.85))
            context.stroke(pointer, with: .color(.white), style: StrokeStyle(lineWidth: max(1.5, 2.5 * scale), lineCap: .round))
        }
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    let start = dragStart ?? value
                    if dragStart == nil { dragStart = start }
                    value = Self.value(from: start, translation: drag.translation, in: range)
                }
                .onEnded { _ in dragStart = nil }
        )
        .onTapGesture(count: 2) { value = defaultValue }
        .accessibilityElement()
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 40
            switch direction {
            case .increment: value = min(value + step, range.upperBound)
            case .decrement: value = max(value - step, range.lowerBound)
            @unknown default: break
            }
        }
    }
}
