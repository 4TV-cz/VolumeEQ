import AudioDSP
import Foundation
import Observation

/// Peak level of a stereo signal, linear (1.0 = 0 dBFS).
struct StereoLevel: Equatable, Sendable {
    var left: Float
    var right: Float

    static let silent = StereoLevel(left: 0, right: 0)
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
    /// The live analyzer of each open equalizer editor.
    private(set) var spectra: [EqualizerTarget: SpectrumDisplay] = [:]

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

    func updateSpectrum(_ target: EqualizerTarget, reading: AudioProcessor.Spectrum, frequencies: [Double],
                        elapsed: TimeInterval) {
        var display = spectra[target].flatMap { $0.frequencies == frequencies ? $0 : nil }
            ?? SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading, elapsed: elapsed)
        if display != spectra[target] { spectra[target] = display }
    }

    func resetStatistics(_ target: EqualizerTarget) {
        spectra[target]?.resetStatistics()
    }

    /// Drops the displays of every target but these.
    func retainSpectra(_ targets: Set<EqualizerTarget>) {
        if spectra.keys.contains(where: { !targets.contains($0) }) {
            spectra = spectra.filter { targets.contains($0.key) }
        }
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
