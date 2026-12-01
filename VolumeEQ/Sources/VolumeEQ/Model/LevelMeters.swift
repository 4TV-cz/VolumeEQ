import Foundation
import Observation

/// Peak level of a stereo signal, linear (1.0 = 0 dBFS).
struct StereoLevel: Equatable, Sendable {
    var left: Float
    var right: Float

    static let silent = StereoLevel(left: 0, right: 0)
}

/// Level per frequency band, before (`input`) and after (`output`) processing.
struct BandLevels: Equatable, Sendable {
    var input: [Float]
    var output: [Float]
}

/// Live output levels for the UI, keyed like the taps (bundle ID, or `TapCoordinator.systemKey`).
///
/// Kept separate from `MixerModel` so meter updates (30 Hz while the menu is open) only re-render the views that
/// draw meters.
@MainActor
@Observable
final class LevelMeters {
    /// How fast the bars fall after a peak, like a hardware peak meter.
    nonisolated static let releaseDecibelsPerSecond: Float = 20
    /// Meter scale: everything at or below this reads as empty.
    nonisolated static let floorDecibels: Double = -40

    private(set) var levels: [String: StereoLevel] = [:]
    /// Per-band levels for open equalizer editors.
    private(set) var spectra: [EqualizerTarget: BandLevels] = [:]

    /// - Parameter peaks: newest peak per key; keys without a reading are dropped.
    /// - Parameter elapsed: seconds since the previous update, for the release.
    func update(_ peaks: [String: StereoLevel], elapsed: TimeInterval) {
        let release = powf(10, -Self.releaseDecibelsPerSecond * Float(elapsed) / 20)
        var next: [String: StereoLevel] = [:]
        for (key, peak) in peaks {
            let previous = levels[key] ?? .silent
            next[key] = StereoLevel(
                left: Self.settle(max(peak.left, previous.left * release)),
                right: Self.settle(max(peak.right, previous.right * release))
            )
        }
        if next != levels { levels = next }
    }

    func clear() {
        if !levels.isEmpty { levels = [:] }
    }

    func updateSpectrum(_ target: EqualizerTarget, input: [Float], output: [Float], elapsed: TimeInterval) {
        let release = powf(10, -Self.releaseDecibelsPerSecond * Float(elapsed) / 20)
        let previous = spectra[target]
        func decay(_ new: [Float], _ old: [Float]?) -> [Float] {
            new.enumerated().map { index, value in
                let held = (old?.count == new.count ? old![index] : 0) * release
                return Self.settle(max(value, held))
            }
        }
        let next = BandLevels(input: decay(input, previous?.input), output: decay(output, previous?.output))
        if next != previous { spectra[target] = next }
    }

    func clearSpectrum(_ target: EqualizerTarget) {
        if spectra[target] != nil { spectra[target] = nil }
    }

    /// Maps a linear peak to 0…1 on a dB scale from `floor` to 0 dBFS (default −40 dBFS).
    nonisolated static func displayFraction(_ level: Float, floor: Double = floorDecibels) -> Double {
        guard level > 0 else { return 0 }
        let decibels = 20 * log10(Double(level))
        return min(max((decibels - floor) / -floor, 0), 1)
    }

    nonisolated private static func settle(_ value: Float) -> Float {
        value < 0.0005 ? 0 : value // below −66 dBFS
    }
}
