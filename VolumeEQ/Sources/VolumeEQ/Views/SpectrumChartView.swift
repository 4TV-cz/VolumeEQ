import AudioDSP
import SwiftUI

/// Colours of the studio-style equalizer editor (always dark).
enum StudioPalette {
    static let background = Color(red: 0.067, green: 0.071, blue: 0.082)
    static let panel = Color(red: 0.102, green: 0.108, blue: 0.122)
    static let plot = Color(red: 0.039, green: 0.043, blue: 0.051)
    static let border = Color.white.opacity(0.08)
    static let grid = Color.white.opacity(0.06)
    static let label = Color.white.opacity(0.42)
    static let left = Color(red: 0.25, green: 0.72, blue: 1.0)
    static let right = Color(red: 1.0, green: 0.42, blue: 0.64)
    static let curve = Color(red: 1.0, green: 0.82, blue: 0.32)
    static let input = Color.white.opacity(0.30)
    static let power = Color(red: 0.30, green: 0.90, blue: 0.45)

    static let backgroundNSColor = NSColor(red: 0.067, green: 0.071, blue: 0.082, alpha: 1)
}

/// The chart's axes: log frequency 20 Hz – 20 kHz across, EQ gain (±15 dB, left labels) and spectrum level
/// (0 … −90 dBFS, right labels) up and down.
struct ChartScale {
    static let minFrequency = 20.0
    static let maxFrequency = 20_000.0
    static let eqRange = 15.0
    static let spectrumTop = 0.0
    static let spectrumBottom = -90.0
    static let insets = EdgeInsets(top: 10, leading: 30, bottom: 20, trailing: 36)

    let plot: CGRect

    init(size: CGSize) {
        let i = Self.insets
        plot = CGRect(x: i.leading, y: i.top, width: max(1, size.width - i.leading - i.trailing),
                      height: max(1, size.height - i.top - i.bottom))
    }

    func x(_ frequency: Double) -> CGFloat {
        let f = min(max(frequency, Self.minFrequency), Self.maxFrequency)
        return plot.minX + CGFloat(log(f / Self.minFrequency) / log(Self.maxFrequency / Self.minFrequency)) * plot.width
    }

    func frequency(atX x: CGFloat) -> Double {
        let fraction = Double(min(max((x - plot.minX) / plot.width, 0), 1))
        return Self.minFrequency * pow(Self.maxFrequency / Self.minFrequency, fraction)
    }

    func y(eq decibels: Double) -> CGFloat {
        let clamped = min(max(decibels, -Self.eqRange), Self.eqRange)
        return plot.minY + CGFloat(0.5 - clamped / (2 * Self.eqRange)) * plot.height
    }

    func eqDecibels(atY y: CGFloat) -> Double {
        (0.5 - Double((y - plot.minY) / plot.height)) * 2 * Self.eqRange
    }

    func y(spectrum decibels: Double) -> CGFloat {
        let span = Self.spectrumTop - Self.spectrumBottom
        let fraction = min(max((Self.spectrumTop - decibels) / span, 0), 1)
        return plot.minY + CGFloat(fraction) * plot.height
    }

    /// A smooth curve through `points` (Catmull-Rom as cubic Béziers), kept inside the plot vertically.
    func smoothPath(_ points: [CGPoint], into path: inout Path) {
        guard let first = points.first else { return }
        if path.isEmpty { path.move(to: first) } else { path.addLine(to: first) }
        guard points.count > 1 else { return }
        func clampY(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: min(max(p.y, plot.minY), plot.maxY)) }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, points.count - 1)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: clampY(c1), control2: clampY(c2))
        }
    }

    static func frequencyLabel(_ frequency: Double) -> String {
        if frequency >= 1_000 {
            let k = frequency / 1_000
            return k == k.rounded() ? "\(Int(k))k" : String(format: "%.1fk", k)
        }
        return "\(Int(frequency.rounded()))"
    }
}

/// Pointer state of one equalizer editor. Views can't keep `@State` in Command Line Tools builds (see
/// `VolumeEQApp.swift`), so the editor window owns this object.
@MainActor
@Observable
final class EditorInteraction {
    /// The band whose node is being dragged on the chart.
    var draggedBand: Int?
    /// The pointer over the chart.
    var hoverLocation: CGPoint?
    /// The faders' and the pan knob's values when their drags began.
    let drags = ConsoleInteraction()
}

/// The editor's main display: live L / R spectrum with max and min traces, the input before processing, and the
/// equalizer curve with one draggable node per band.
struct SpectrumChartView: View {
    let target: EqualizerTarget
    let equalizer: EqualizerSettings
    /// A band's gain was dragged (band index, new gain in dB).
    var onGainChange: (Int, Double) -> Void

    @Environment(EditorInteraction.self) private var interaction

    private var draggedBand: Int? {
        get { interaction.draggedBand }
        nonmutating set { interaction.draggedBand = newValue }
    }

    private var hoverLocation: CGPoint? {
        get { interaction.hoverLocation }
        nonmutating set { interaction.hoverLocation = newValue }
    }

    var body: some View {
        GeometryReader { geometry in
            let scale = ChartScale(size: geometry.size)
            let highlighted = draggedBand ?? hoverLocation.flatMap { nearestBand(to: $0, scale: scale) }
            ZStack {
                ChartGrid(scale: scale)
                SpectrumLayer(target: target, scale: scale)
                EqualizerCurveLayer(equalizer: equalizer, scale: scale, highlighted: highlighted)
                if let hoverLocation, draggedBand == nil, scale.plot.contains(hoverLocation) {
                    CursorReadout(location: hoverLocation, scale: scale, equalizer: equalizer)
                }
            }
            .contentShape(Rectangle())
            .gesture(dragGesture(scale: scale))
            .onTapGesture(count: 2, coordinateSpace: .local) { location in
                guard let band = nearestBand(to: location, scale: scale) else { return }
                onGainChange(band, 0)
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location): hoverLocation = location
                case .ended: hoverLocation = nil
                }
            }
        }
        .background(StudioPalette.plot)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(StudioPalette.border))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Spectrum and equalizer curve")
    }

    /// Drag a node up or down to set its band's gain.
    private func dragGesture(scale: ChartScale) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .local)
            .onChanged { drag in
                if draggedBand == nil {
                    guard let band = nearestBand(to: drag.startLocation, scale: scale) else { return }
                    draggedBand = band
                }
                guard let band = draggedBand, equalizer.bands.indices.contains(band) else { return }
                let range = EqualizerSettings.gainRange
                let raw = scale.eqDecibels(atY: drag.location.y)
                let gain = min(max((raw * 2).rounded() / 2, range.lowerBound), range.upperBound)
                if gain != equalizer.bands[band].gain { onGainChange(band, gain) }
            }
            .onEnded { _ in draggedBand = nil }
    }

    /// The gain-bearing band whose node is nearest to `point`, if it's close enough to grab.
    private func nearestBand(to point: CGPoint, scale: ChartScale) -> Int? {
        let candidates = equalizer.bands.indices.filter { equalizer.bands[$0].type.usesGain }
        let nearest = candidates.min { a, b in
            distance(point, node(a, scale)) < distance(point, node(b, scale))
        }
        guard let nearest, distance(point, node(nearest, scale)) < 16 else { return nil }
        return nearest
    }

    private func node(_ index: Int, _ scale: ChartScale) -> CGPoint {
        let band = equalizer.bands[index]
        return CGPoint(x: scale.x(band.frequency), y: scale.y(eq: band.gain))
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}

/// Grid lines and axis labels (static).
private struct ChartGrid: View {
    let scale: ChartScale

    var body: some View {
        Canvas { context, size in
            let plot = scale.plot
            var minor = Path()
            for decade in [10.0, 100, 1_000, 10_000] {
                for step in 1...9 {
                    let frequency = decade * Double(step)
                    guard frequency > ChartScale.minFrequency, frequency < ChartScale.maxFrequency else { continue }
                    minor.move(to: CGPoint(x: scale.x(frequency), y: plot.minY))
                    minor.addLine(to: CGPoint(x: scale.x(frequency), y: plot.maxY))
                }
            }
            context.stroke(minor, with: .color(StudioPalette.grid.opacity(0.6)), lineWidth: 0.5)

            var major = Path()
            for frequency in [100.0, 1_000, 10_000] {
                major.move(to: CGPoint(x: scale.x(frequency), y: plot.minY))
                major.addLine(to: CGPoint(x: scale.x(frequency), y: plot.maxY))
            }
            for decibels in [-12.0, -6, 6, 12] {
                major.move(to: CGPoint(x: plot.minX, y: scale.y(eq: decibels)))
                major.addLine(to: CGPoint(x: plot.maxX, y: scale.y(eq: decibels)))
            }
            context.stroke(major, with: .color(StudioPalette.grid), lineWidth: 0.75)

            var zero = Path()
            zero.move(to: CGPoint(x: plot.minX, y: scale.y(eq: 0)))
            zero.addLine(to: CGPoint(x: plot.maxX, y: scale.y(eq: 0)))
            context.stroke(zero, with: .color(.white.opacity(0.16)), lineWidth: 1)

            let font = Font.system(size: 9, weight: .medium).monospacedDigit()
            for decibels in [12.0, 6, 0, -6, -12] {
                context.draw(
                    Text(decibels == 0 ? "0" : String(format: "%+.0f", decibels)).font(font).foregroundStyle(StudioPalette.label),
                    at: CGPoint(x: plot.minX - 5, y: scale.y(eq: decibels)), anchor: .trailing
                )
            }
            for decibels in stride(from: 0.0, through: -80, by: -20) {
                context.draw(
                    Text(String(format: "%.0f", decibels)).font(font).foregroundStyle(StudioPalette.label.opacity(0.8)),
                    at: CGPoint(x: plot.maxX + 5, y: scale.y(spectrum: decibels)), anchor: .leading
                )
            }
            context.draw(
                Text("dB").font(font).foregroundStyle(StudioPalette.label.opacity(0.7)),
                at: CGPoint(x: plot.minX - 5, y: size.height - 3), anchor: .bottomTrailing
            )
            context.draw(
                Text("dBFS").font(font).foregroundStyle(StudioPalette.label.opacity(0.7)),
                at: CGPoint(x: plot.maxX + 3, y: size.height - 3), anchor: .bottomLeading
            )
            for frequency in [20.0, 50, 100, 200, 500, 1_000, 2_000, 5_000, 10_000, 20_000] {
                let anchor: UnitPoint = frequency == 20 ? .bottomLeading : frequency == 20_000 ? .bottomTrailing : .bottom
                context.draw(
                    Text(ChartScale.frequencyLabel(frequency)).font(font).foregroundStyle(StudioPalette.label),
                    at: CGPoint(x: scale.x(frequency), y: size.height - 3), anchor: anchor
                )
            }
        }
    }
}

/// The live analyzer (redraws with every meter update, ~30 times a second).
private struct SpectrumLayer: View {
    @Environment(MixerModel.self) private var model
    let target: EqualizerTarget
    let scale: ChartScale

    var body: some View {
        let display = model.meters.spectra[target]
        Canvas { context, _ in
            guard let display else { return }
            let plot = scale.plot
            let xs = display.frequencies.map(scale.x)
            func points(_ levels: [Double]) -> [CGPoint] {
                zip(xs, levels).map { CGPoint(x: $0, y: scale.y(spectrum: $1)) }
            }
            func line(_ levels: [Double]) -> Path {
                var path = Path()
                scale.smoothPath(points(levels), into: &path)
                return path
            }
            func area(_ levels: [Double]) -> Path {
                var path = Path()
                path.move(to: CGPoint(x: plot.minX, y: plot.maxY))
                scale.smoothPath(points(levels), into: &path)
                path.addLine(to: CGPoint(x: plot.maxX, y: plot.maxY))
                path.closeSubpath()
                return path
            }
            func gradient(_ color: Color) -> GraphicsContext.Shading {
                .linearGradient(
                    Gradient(colors: [color.opacity(0.20), color.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: plot.minY), endPoint: CGPoint(x: 0, y: plot.maxY)
                )
            }

            context.stroke(line(display.input), with: .color(StudioPalette.input), lineWidth: 1)
            let channels = [(display.left, StudioPalette.left), (display.right, StudioPalette.right)]
            for (channel, color) in channels {
                context.fill(area(channel.bands), with: gradient(color))
            }
            for (channel, color) in channels {
                context.stroke(line(channel.bands), with: .color(color), lineWidth: 1.4)
                context.stroke(line(channel.maxTrace), with: .color(color.opacity(0.85)), lineWidth: 0.9)
                context.stroke(
                    line(channel.minTrace), with: .color(color.opacity(0.7)),
                    style: StrokeStyle(lineWidth: 0.9, dash: [3, 3])
                )
            }
        }
        .allowsHitTesting(false)
    }
}

/// The equalizer's response with its band nodes (redraws only when the settings change).
private struct EqualizerCurveLayer: View {
    let equalizer: EqualizerSettings
    let scale: ChartScale
    let highlighted: Int?

    var body: some View {
        Canvas { context, _ in
            let plot = scale.plot
            let steps = 300
            let frequencies = (0...steps).map {
                ChartScale.minFrequency * pow(ChartScale.maxFrequency / ChartScale.minFrequency, Double($0) / Double(steps))
            }
            let response = equalizer.isEnabled
                ? equalizer.responseDB(at: frequencies)
                : [Double](repeating: 0, count: frequencies.count)
            var curve = Path()
            for (index, frequency) in frequencies.enumerated() {
                let point = CGPoint(x: scale.x(frequency), y: scale.y(eq: response[index]))
                if index == 0 { curve.move(to: point) } else { curve.addLine(to: point) }
            }
            let color = equalizer.isEnabled ? StudioPalette.curve : Color.white.opacity(0.35)

            var fill = curve
            fill.addLine(to: CGPoint(x: plot.maxX, y: scale.y(eq: 0)))
            fill.addLine(to: CGPoint(x: plot.minX, y: scale.y(eq: 0)))
            fill.closeSubpath()
            context.fill(fill, with: .color(color.opacity(equalizer.isEnabled ? 0.12 : 0.04)))
            context.stroke(curve, with: .color(color.opacity(0.22)), style: StrokeStyle(lineWidth: 6, lineJoin: .round))
            context.stroke(curve, with: .color(color), style: StrokeStyle(lineWidth: 2, lineJoin: .round))

            for (index, band) in equalizer.bands.enumerated() {
                let gain = band.type.usesGain ? band.gain : equalizer.responseDB(at: band.frequency)
                let center = CGPoint(x: scale.x(band.frequency), y: scale.y(eq: gain))
                let isHighlighted = index == highlighted
                let radius: CGFloat = isHighlighted ? 7 : 5
                let rect = CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
                let active = !band.isNeutral && equalizer.isEnabled
                context.fill(Path(ellipseIn: rect), with: .color(active ? color : StudioPalette.plot))
                context.stroke(Path(ellipseIn: rect), with: .color(color.opacity(active ? 1 : 0.7)), lineWidth: 1.5)
                if isHighlighted {
                    let label = "\(ChartScale.frequencyLabel(band.frequency)) Hz  \(String(format: "%+.1f dB", band.gain))"
                    let text = context.resolve(
                        Text(label).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.black)
                    )
                    let textSize = text.measure(in: CGSize(width: 200, height: 20))
                    var box = CGRect(x: center.x - textSize.width / 2 - 6, y: center.y - radius - textSize.height - 10,
                                     width: textSize.width + 12, height: textSize.height + 4)
                    if box.minY < plot.minY { box.origin.y = center.y + radius + 6 }
                    box.origin.x = min(max(box.minX, plot.minX + 2), plot.maxX - box.width - 2)
                    context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(color))
                    context.draw(text, at: CGPoint(x: box.midX, y: box.midY))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Crosshair under the pointer with the frequency and the curve's gain there.
private struct CursorReadout: View {
    let location: CGPoint
    let scale: ChartScale
    let equalizer: EqualizerSettings

    var body: some View {
        Canvas { context, _ in
            let plot = scale.plot
            var line = Path()
            line.move(to: CGPoint(x: location.x, y: plot.minY))
            line.addLine(to: CGPoint(x: location.x, y: plot.maxY))
            context.stroke(line, with: .color(.white.opacity(0.18)), style: StrokeStyle(lineWidth: 0.75, dash: [2, 3]))
            let frequency = scale.frequency(atX: location.x)
            let gain = equalizer.isEnabled ? equalizer.responseDB(at: frequency) : 0
            let label = String(format: "%@ Hz  EQ %+.1f dB", frequency >= 1_000 ? String(format: "%.2fk", frequency / 1_000)
                : String(format: "%.0f", frequency), gain)
            let text = context.resolve(
                Text(label).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.8))
            )
            let size = text.measure(in: CGSize(width: 220, height: 20))
            let x = location.x + 8 + size.width > plot.maxX ? location.x - 8 - size.width : location.x + 8
            context.draw(text, at: CGPoint(x: x, y: plot.minY + 4), anchor: .topLeading)
        }
        .allowsHitTesting(false)
    }
}
