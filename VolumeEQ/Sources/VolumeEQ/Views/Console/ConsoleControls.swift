import SwiftUI

/// Sizes of the menu bar panel's mixer console.
enum ConsoleMetrics {
    static let padding: CGFloat = 12
    static let stripSpacing: CGFloat = 6
    /// Between the applications, the line and the devices.
    static let sectionGap: CGFloat = 10
    static let appWidth: CGFloat = 88
    static let inputWidth: CGFloat = 88
    static let outputWidth: CGFloat = 132
    static let faderHeight: CGFloat = 200
    /// The applications section without any app (room for its hint).
    static let emptyAppsWidth: CGFloat = 190
    /// Six and a half strips: the half one shows that there are more to scroll to.
    static let maxAppsWidth = appsWidth(count: 6) + stripSpacing + appWidth / 2

    static let devicesWidth = inputWidth + stripSpacing + outputWidth
    /// Everything except the app strips.
    static let fixedWidth = 2 * padding + 2 * sectionGap + 1 + devicesWidth

    static func appsWidth(count: Int) -> CGFloat {
        count > 0 ? CGFloat(count) * appWidth + CGFloat(count - 1) * stripSpacing : emptyAppsWidth
    }

    /// How wide the applications section may get on a screen with `available` points: at least one strip.
    static func appsLimit(available: CGFloat) -> CGFloat {
        min(maxAppsWidth, max(appWidth, available - fixedWidth))
    }
}

/// Where a fader stands for a volume. Positions run from 0 (bottom) to 1 (top).
enum FaderLaw {
    /// App faders, like on a mixing console: 0 dB (100 %) at three quarters, +6 dB (200 %) at the top, and more and
    /// more dB per point towards −∞ at the bottom.
    static let unityPosition = 0.75
    static let maxGain = AppAudioSettings.volumeRange.upperBound
    private static let exponent = log(maxGain) / log(1 / unityPosition)

    static func gain(at position: Double) -> Double {
        let position = min(max(position, 0), 1)
        return min(pow(position / unityPosition, exponent), maxGain)
    }

    static func position(for gain: Double) -> Double {
        guard gain > 0 else { return 0 }
        return min(unityPosition * pow(gain, 1 / exponent), 1)
    }

    /// "0.0", "+6.0", "−12.5", "−∞".
    static func decibels(_ gain: Double) -> String {
        guard gain > 0.0005 else { return "−∞" }
        return label(decibels: 20 * log10(gain))
    }

    static let gainTicks: [FaderTick] = [6, 3, 0, -3, -6, -12, -20, -40].map { decibels in
        FaderTick(position: position(for: pow(10, decibels / 20)), label: String(format: "%.0f", abs(decibels)),
                  isMain: decibels == 0)
    } + [FaderTick(position: 0, label: "∞")]

    // MARK: Equalizer faders: evenly spaced dB

    static let equalizerStep = 0.5

    static func position(decibels: Double, in range: ClosedRange<Double>) -> Double {
        min(max((decibels - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
    }

    /// The gain at a position, in steps of 0.5 dB.
    static func decibels(at position: Double, in range: ClosedRange<Double>) -> Double {
        let decibels = range.lowerBound + min(max(position, 0), 1) * (range.upperBound - range.lowerBound)
        let stepped = (decibels / equalizerStep).rounded() * equalizerStep
        return min(max(stepped, range.lowerBound), range.upperBound)
    }

    /// "0.0", "+3.5", "−12.0".
    static func label(decibels: Double) -> String {
        guard abs(decibels) >= 0.05 else { return "0.0" }
        return String(format: "%+.1f", decibels).replacingOccurrences(of: "-", with: "−")
    }

    /// A line every 3 dB, a number every 6.
    static func equalizerTicks(in range: ClosedRange<Double>) -> [FaderTick] {
        stride(from: range.upperBound, through: range.lowerBound, by: -3).map { decibels in
            FaderTick(position: position(decibels: decibels, in: range),
                      label: decibels.remainder(dividingBy: 6) == 0 ? String(format: "%.0f", abs(decibels)) : "",
                      isMain: decibels == 0)
        }
    }

    /// Device volumes keep macOS's own percent scale.
    static let percentTicks: [FaderTick] = [100, 75, 50, 25, 0].map {
        FaderTick(position: Double($0) / 100, label: "\($0)")
    }
}

struct FaderTick: Equatable {
    let position: Double
    let label: String
    /// The line to come back to (0 dB).
    var isMain = false
}

/// What the faders and knobs remember during a drag, by control: no `@State` in Command Line Tools builds, so the
/// panel or the editor window owns it.
@MainActor @Observable
final class ConsoleInteraction {
    @ObservationIgnored private var dragStarts: [String: Double] = [:]

    func dragStart(_ id: String) -> Binding<Double?> {
        Binding(get: { self.dragStarts[id] }, set: { self.dragStarts[id] = $0 })
    }
}

/// A mixing console fader with its scale: the one vertical slider in VolumeEQ, in the menu bar panel and in the EQ
/// editor. It moves by the distance dragged, so touching it never makes the volume jump.
struct ConsoleFader: View {
    /// 0 (bottom) … 1 (top).
    let position: Double
    let ticks: [FaderTick]
    var capTint = Color.white
    @Binding var dragStart: Double?
    let label: String
    let valueText: String
    /// How far VoiceOver's up and down move it.
    var accessibilityStep = 0.025
    /// Double-click; nil = nothing to go back to.
    var onReset: (() -> Void)?
    let onMove: (Double) -> Void

    @Environment(\.isEnabled) private var isEnabled

    nonisolated static let capHeight: CGFloat = 32
    nonisolated static let scaleWidth: CGFloat = 20
    nonisolated static let capWidth: CGFloat = 24

    /// The cap's centre, from the top of a fader `height` points tall.
    static func y(for position: Double, height: CGFloat) -> CGFloat {
        capHeight / 2 + CGFloat(1 - min(max(position, 0), 1)) * max(1, height - capHeight)
    }

    /// The position after dragging by `translation` points (up is negative) from one that started at `start`.
    static func position(from start: Double, translation: CGFloat, height: CGFloat) -> Double {
        min(max(start - Double(translation / max(1, height - capHeight)), 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                drawScale(context, size)
                drawCap(context, size)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { drag in
                        let start = dragStart ?? position
                        if dragStart == nil { dragStart = start }
                        let moved = Self.position(from: start, translation: drag.translation.height, height: geometry.size.height)
                        if moved != position { onMove(moved) }
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .onTapGesture(count: 2) { onReset?() }
        }
        .frame(width: Self.scaleWidth + Self.capWidth)
        .opacity(isEnabled ? 1 : 0.4)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onMove(min(position + accessibilityStep, 1))
            case .decrement: onMove(max(position - accessibilityStep, 0))
            @unknown default: break
            }
        }
    }

    private func drawScale(_ context: GraphicsContext, _ size: CGSize) {
        let center = Self.scaleWidth + Self.capWidth / 2
        for tick in ticks {
            let y = Self.y(for: tick.position, height: size.height)
            context.draw(
                Text(tick.label)
                    .font(.system(size: 8, weight: tick.isMain ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(tick.isMain ? Color.white.opacity(0.85) : StudioPalette.label),
                at: CGPoint(x: Self.scaleWidth - 4, y: y), anchor: .trailing
            )
            let line = CGRect(x: Self.scaleWidth, y: y - 0.5, width: Self.capWidth, height: 1)
            context.fill(Path(line), with: .color(.white.opacity(tick.isMain ? 0.4 : 0.13)))
        }
        let slot = CGRect(x: center - 2, y: Self.capHeight / 2 - 4, width: 4, height: size.height - Self.capHeight + 8)
        context.fill(Path(roundedRect: slot, cornerRadius: 2), with: .color(.black))
        context.stroke(Path(roundedRect: slot, cornerRadius: 2), with: .color(.white.opacity(0.12)), lineWidth: 0.5)
    }

    private func drawCap(_ context: GraphicsContext, _ size: CGSize) {
        let y = Self.y(for: position, height: size.height)
        let cap = CGRect(x: Self.scaleWidth + 1, y: y - Self.capHeight / 2, width: Self.capWidth - 2, height: Self.capHeight)
        context.fill(Path(roundedRect: cap.offsetBy(dx: 0, dy: 2), cornerRadius: 3), with: .color(.black.opacity(0.5)))
        context.fill(
            Path(roundedRect: cap, cornerRadius: 3),
            with: .linearGradient(
                Gradient(stops: [
                    .init(color: Color(white: 0.52), location: 0), .init(color: Color(white: 0.30), location: 0.22),
                    .init(color: Color(white: 0.20), location: 0.5), .init(color: Color(white: 0.34), location: 0.78),
                    .init(color: Color(white: 0.24), location: 1),
                ]),
                startPoint: CGPoint(x: cap.midX, y: cap.minY), endPoint: CGPoint(x: cap.midX, y: cap.maxY)
            )
        )
        for offset in [-9.0, -5, 5, 9] { // grip
            let line = CGRect(x: cap.minX + 4, y: y + offset - 0.5, width: cap.width - 8, height: 1)
            context.fill(Path(line), with: .color(.black.opacity(0.4)))
        }
        context.fill(Path(CGRect(x: cap.minX, y: y - 1, width: cap.width, height: 2)), with: .color(capTint))
        context.stroke(Path(roundedRect: cap.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3), with: .color(.white.opacity(0.18)), lineWidth: 1)
    }
}

/// A channel strip's push button: dark when off, lit in `tint` when on.
struct ConsoleButton: View {
    enum Face {
        case text(String)
        case symbol(String)
    }

    let face: Face
    var isOn = false
    var tint = StudioPalette.power
    let label: String
    /// Set for a switch (On / Off); nil for a plain button.
    var valueText: String?
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Group {
                switch face {
                case .text(let text): Text(text).font(.system(size: 10, weight: .bold))
                case .symbol(let name): Image(systemName: name).font(.system(size: 10, weight: .semibold))
                }
            }
            .foregroundStyle(isOn ? Color.black : .white.opacity(isEnabled ? 0.75 : 0.25))
            .frame(maxWidth: .infinity)
            .frame(height: 20)
            .background(RoundedRectangle(cornerRadius: 4).fill(isOn ? tint : Color.white.opacity(0.09)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(StudioPalette.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityValue(valueText ?? "")
    }
}

/// The level display under a fader.
struct ConsoleReadout: View {
    let text: String
    var tint = Color.white.opacity(0.9)

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.4)))
    }
}

/// A strip's stereo peak meter. Only this view reads the levels, so the 30 Hz updates redraw the meters and not the
/// whole panel. Its space is always there: unlit = nothing measured.
struct ChannelMeter: View {
    @Environment(MixerModel.self) private var model
    /// The level's key: a bundle ID, or `TapCoordinator.systemKey` for the output.
    let key: String
    var barWidth: CGFloat = 8
    /// dBFS labels between the bars.
    var showsScale = false

    static let floor = -60.0

    var body: some View {
        let level = model.meters.levels[key]
        HStack(spacing: 2) {
            bar(level?.left)
            if showsScale { MeterScale(floor: Self.floor).frame(width: 18) }
            bar(level?.right)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Level meter")
        .accessibilityValue(level?.spokenDescription ?? "No signal")
    }

    private func bar(_ level: Float?) -> some View {
        VerticalLevelMeter(level: level, floorDecibels: Self.floor, segmentPitch: 3.5).frame(width: barWidth)
    }
}

extension StereoLevel {
    var spokenDescription: String {
        func describe(_ value: Float) -> String {
            value > 0 ? String(format: "%.0f dB", 20 * log10(value)) : "silent"
        }
        return "Left \(describe(left)), right \(describe(right))"
    }
}
