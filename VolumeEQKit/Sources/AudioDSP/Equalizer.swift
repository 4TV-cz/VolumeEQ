import Foundation

public struct EqualizerBand: Codable, Hashable, Sendable {
    public var type: FilterType
    public var frequency: Double
    /// Gain in dB.
    public var gain: Double
    public var q: Double

    public init(type: FilterType = .peaking, frequency: Double, gain: Double = 0, q: Double = EqualizerSettings.graphicQ) {
        self.type = type
        self.frequency = frequency
        self.gain = gain
        self.q = q
    }

    /// A gain-type band at (almost) 0 dB does nothing and can be skipped.
    public var isNeutral: Bool { type.usesGain && abs(gain) < 0.05 }

    /// What the band's filter slot stands for apart from its gain and Q: changing it swaps the filter, so the audio
    /// chain crossfades instead of carrying the filter memory over.
    public struct Slot: Hashable, Sendable {
        public var type: FilterType
        public var frequency: Double
    }

    public var slot: Slot { Slot(type: type, frequency: frequency) }

    public func coefficients(sampleRate: Double) -> BiquadCoefficients {
        BiquadCoefficients(type: type, frequency: frequency, q: q, gain: gain, sampleRate: sampleRate)
    }
}

/// A complete equalizer configuration: on/off, preamp and a list of bands.
///
/// The default layout is a 10-band graphic EQ at octave-spaced ISO centre frequencies; imported profiles
/// (for example AutoEq) can use any number of parametric bands.
public struct EqualizerSettings: Codable, Hashable, Sendable {
    public static let graphicFrequencies: [Double] = [32, 64, 125, 250, 500, 1_000, 2_000, 4_000, 8_000, 16_000]
    /// ≈ one-octave bandwidth for peaking bands.
    public static let graphicQ = 1.41
    public static let gainRange: ClosedRange<Double> = -12...12
    public static let preampRange: ClosedRange<Double> = -24...12
    /// Frequencies at which the curve is analysed for its largest boost.
    static let analysisFrequencies: [Double] = (0...160).map { 20 * pow(1_000, Double($0) / 160) }

    public var isEnabled: Bool
    /// Manual preamp in dB, used when `isAutoPreampEnabled` is false.
    public var preamp: Double
    /// Automatic headroom (the default): the preamp stays at 0 dB, so only the frequencies the bands change get
    /// louder or quieter and everything else plays exactly as with the equalizer off. A boost that would clip is
    /// caught by the processor's peak limiter, which lowers the level only while it would clip. When off, the
    /// manual `preamp` is applied.
    public var isAutoPreampEnabled: Bool
    public var bands: [EqualizerBand]
    /// Name of the preset the settings came from; nil once the user edits a band.
    public var presetName: String?

    public init(
        isEnabled: Bool = false,
        preamp: Double = 0,
        isAutoPreampEnabled: Bool = true,
        bands: [EqualizerBand] = EqualizerSettings.graphicBands(),
        presetName: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.preamp = preamp
        self.isAutoPreampEnabled = isAutoPreampEnabled
        self.bands = bands
        self.presetName = presetName
    }

    // Tolerates settings saved by older versions (missing keys fall back to defaults).
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        preamp = try container.decodeIfPresent(Double.self, forKey: .preamp) ?? 0
        isAutoPreampEnabled = try container.decodeIfPresent(Bool.self, forKey: .isAutoPreampEnabled) ?? true
        bands = try container.decodeIfPresent([EqualizerBand].self, forKey: .bands) ?? Self.graphicBands()
        presetName = try container.decodeIfPresent(String.self, forKey: .presetName)
    }

    public static let flat = EqualizerSettings()

    public static func graphicBands(gains: [Double] = []) -> [EqualizerBand] {
        graphicFrequencies.enumerated().map { index, frequency in
            EqualizerBand(frequency: frequency, gain: index < gains.count ? gains[index] : 0)
        }
    }

    /// True when the equalizer is enabled *and* changes the sound.
    public var isActive: Bool {
        isEnabled && (bands.contains { !$0.isNeutral } || (!isAutoPreampEnabled && abs(preamp) >= 0.05))
    }

    /// Whether the band layout is the standard 10-band graphic EQ (as opposed to an imported parametric one).
    public var isGraphic: Bool {
        bands.count == Self.graphicFrequencies.count
            && zip(bands, Self.graphicFrequencies).allSatisfy { $0.type == .peaking && $0.frequency == $1 && $0.q == Self.graphicQ }
    }

    /// The largest boost (dB, ≥ 0) the bands apply anywhere between 20 Hz and 20 kHz.
    public func maxBandBoost(sampleRate: Double = 48_000) -> Double {
        let coefficients = activeCoefficients(sampleRate: sampleRate)
        guard !coefficients.isEmpty else { return 0 }
        // The fixed grid can miss a narrow peak, so also look at every band's own centre.
        let centres = bands.filter { !$0.isNeutral }.map { min(max($0.frequency, 20), 20_000) }
        let peak = (Self.analysisFrequencies + centres).map { frequency in
            coefficients.reduce(1.0) { $0 * $1.magnitude(at: frequency, sampleRate: sampleRate) }
        }.max() ?? 1
        return max(0, Decibels.fromLinear(peak))
    }

    /// The preamp actually applied, in dB: 0 with automatic headroom, else the manual one.
    public var effectivePreamp: Double {
        isAutoPreampEnabled ? 0 : preamp
    }

    public var preampLinear: Double { Decibels.toLinear(effectivePreamp) }

    /// Coefficients for all bands that actually change the signal.
    public func activeCoefficients(sampleRate: Double) -> [BiquadCoefficients] {
        bands.filter { !$0.isNeutral }.map { $0.coefficients(sampleRate: sampleRate) }
    }

    /// Coefficients for the audio chain: one per band, neutral ones included, so every band keeps its filter slot
    /// (and its filter memory) while its gain moves through 0 dB.
    public func processingCoefficients(sampleRate: Double) -> [BiquadCoefficients] {
        bands.map { $0.coefficients(sampleRate: sampleRate) }
    }

    /// Combined response (preamp + bands) in dB at each frequency. Computes coefficients once.
    public func responseDB(at frequencies: [Double], sampleRate: Double = 48_000) -> [Double] {
        let coefficients = activeCoefficients(sampleRate: sampleRate)
        let preamp = preampLinear
        return frequencies.map { frequency in
            Decibels.fromLinear(coefficients.reduce(preamp) { $0 * $1.magnitude(at: frequency, sampleRate: sampleRate) })
        }
    }

    public func responseDB(at frequency: Double, sampleRate: Double = 48_000) -> Double {
        responseDB(at: [frequency], sampleRate: sampleRate)[0]
    }

    /// Switches to a built-in preset: only its bands change the sound (automatic headroom back on, no preamp left
    /// over from a manual setting or an AutoEq import).
    public mutating func apply(_ preset: EqualizerPreset) {
        bands = Self.graphicBands(gains: preset.gains)
        preamp = preset.preamp
        isAutoPreampEnabled = true
        presetName = preset.name
    }

    public mutating func setGain(_ gain: Double, forBand index: Int) {
        guard bands.indices.contains(index) else { return }
        bands[index].gain = min(max(gain, Self.gainRange.lowerBound), Self.gainRange.upperBound)
        presetName = nil
    }

    /// Sets a manual preamp (switches automatic headroom off).
    public mutating func setPreamp(_ gain: Double) {
        preamp = min(max(gain, Self.preampRange.lowerBound), Self.preampRange.upperBound)
        isAutoPreampEnabled = false
    }
}
