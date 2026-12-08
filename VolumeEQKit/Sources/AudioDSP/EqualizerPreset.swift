import Foundation

/// A named 10-band gain curve (dB per band at `EqualizerSettings.graphicFrequencies`).
public struct EqualizerPreset: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var gains: [Double]
    /// Used only when automatic headroom is off. The built-in presets have none: they change only their bands.
    public var preamp: Double

    public init(name: String, gains: [Double], preamp: Double = 0) {
        self.name = name
        self.gains = gains
        self.preamp = preamp
    }

    public static func named(_ name: String) -> EqualizerPreset? {
        builtIn.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    //                                              32   64  125  250  500   1k   2k   4k   8k  16k
    public static let builtIn: [EqualizerPreset] = [
        EqualizerPreset(name: "Flat", gains: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "Bass Boost", gains: [6, 5, 4, 2, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "Bass Reducer", gains: [-6, -5, -4, -2, 0, 0, 0, 0, 0, 0]),
        EqualizerPreset(name: "Treble Boost", gains: [0, 0, 0, 0, 0, 1, 2, 4, 5, 6]),
        EqualizerPreset(name: "Treble Reducer", gains: [0, 0, 0, 0, 0, -1, -2, -4, -5, -6]),
        EqualizerPreset(name: "Vocal Booster", gains: [-2, -3, -3, 1, 4, 4, 3, 1, 0, -2]),
        EqualizerPreset(name: "Spoken Word", gains: [-4, -2, 0, 1, 3, 4, 4, 3, 1, -1]),
        EqualizerPreset(name: "Loudness", gains: [6, 4, 0, 0, -2, 0, -1, -4, 4, 1]),
        EqualizerPreset(name: "Acoustic", gains: [4, 4, 3, 1, 2, 2, 3, 3, 3, 2]),
        EqualizerPreset(name: "Electronic", gains: [4, 4, 1, 0, -2, 2, 1, 1, 4, 5]),
        EqualizerPreset(name: "Small Speakers", gains: [-6, -2, 3, 3, 1, 0, -1, -1, 0, 1]),
        EqualizerPreset(name: "Late Night", gains: [-5, -3, -1, 1, 2, 2, 1, 0, -1, -3]),
    ]
}
