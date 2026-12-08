import Foundation

public enum FilterType: String, Codable, CaseIterable, Sendable {
    case peaking
    case lowShelf
    case highShelf
    case lowPass
    case highPass

    /// Whether the filter's gain parameter has any effect.
    public var usesGain: Bool {
        switch self {
        case .peaking, .lowShelf, .highShelf: true
        case .lowPass, .highPass: false
        }
    }
}

/// Normalised (a0 == 1) biquad coefficients, computed with the formulas from Robert Bristow-Johnson's
/// "Audio EQ Cookbook".
public struct BiquadCoefficients: Equatable, Sendable {
    public var b0: Double
    public var b1: Double
    public var b2: Double
    public var a1: Double
    public var a2: Double

    public static let passthrough = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    public init(b0: Double, b1: Double, b2: Double, a1: Double, a2: Double) {
        self.b0 = b0
        self.b1 = b1
        self.b2 = b2
        self.a1 = a1
        self.a2 = a2
    }

    /// - Parameters:
    ///   - frequency: Centre / corner frequency in Hz. Clamped below Nyquist.
    ///   - q: Quality factor (bandwidth). ~1.41 ≈ one octave; 0.707 = Butterworth for pass filters.
    ///   - gain: Gain in dB (peaking and shelf filters only).
    public init(type: FilterType, frequency: Double, q: Double, gain: Double, sampleRate: Double) {
        let f0 = min(max(frequency, 1), sampleRate * 0.49)
        let q = max(q, 0.01)
        let a = pow(10, gain / 40)
        let w0 = 2 * Double.pi * f0 / sampleRate
        let cosW = cos(w0)
        let alpha = sin(w0) / (2 * q)

        let b0, b1, b2, a0, a1, a2: Double
        switch type {
        case .peaking:
            b0 = 1 + alpha * a
            b1 = -2 * cosW
            b2 = 1 - alpha * a
            a0 = 1 + alpha / a
            a1 = -2 * cosW
            a2 = 1 - alpha / a
        case .lowShelf:
            let k = 2 * a.squareRoot() * alpha
            b0 = a * ((a + 1) - (a - 1) * cosW + k)
            b1 = 2 * a * ((a - 1) - (a + 1) * cosW)
            b2 = a * ((a + 1) - (a - 1) * cosW - k)
            a0 = (a + 1) + (a - 1) * cosW + k
            a1 = -2 * ((a - 1) + (a + 1) * cosW)
            a2 = (a + 1) + (a - 1) * cosW - k
        case .highShelf:
            let k = 2 * a.squareRoot() * alpha
            b0 = a * ((a + 1) + (a - 1) * cosW + k)
            b1 = -2 * a * ((a - 1) + (a + 1) * cosW)
            b2 = a * ((a + 1) + (a - 1) * cosW - k)
            a0 = (a + 1) - (a - 1) * cosW + k
            a1 = 2 * ((a - 1) - (a + 1) * cosW)
            a2 = (a + 1) - (a - 1) * cosW - k
        case .lowPass:
            b0 = (1 - cosW) / 2
            b1 = 1 - cosW
            b2 = (1 - cosW) / 2
            a0 = 1 + alpha
            a1 = -2 * cosW
            a2 = 1 - alpha
        case .highPass:
            b0 = (1 + cosW) / 2
            b1 = -(1 + cosW)
            b2 = (1 + cosW) / 2
            a0 = 1 + alpha
            a1 = -2 * cosW
            a2 = 1 - alpha
        }
        self.init(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// Constant 0 dB peak gain band-pass (RBJ cookbook), used to measure the level of one frequency band.
    public static func bandPass(frequency: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        let f0 = min(max(frequency, 1), sampleRate * 0.49)
        let w0 = 2 * Double.pi * f0 / sampleRate
        let alpha = sin(w0) / (2 * max(q, 0.01))
        let a0 = 1 + alpha
        return BiquadCoefficients(b0: alpha / a0, b1: 0, b2: -alpha / a0, a1: -2 * cos(w0) / a0, a2: (1 - alpha) / a0)
    }

    /// Linear magnitude of the transfer function at `frequency`.
    public func magnitude(at frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let cos1 = cos(w), sin1 = sin(w)
        let cos2 = cos(2 * w), sin2 = sin(2 * w)
        // H(e^jw) = (b0 + b1·e^-jw + b2·e^-2jw) / (1 + a1·e^-jw + a2·e^-2jw)
        let numRe = b0 + b1 * cos1 + b2 * cos2
        let numIm = -(b1 * sin1 + b2 * sin2)
        let denRe = 1 + a1 * cos1 + a2 * cos2
        let denIm = -(a1 * sin1 + a2 * sin2)
        return ((numRe * numRe + numIm * numIm) / (denRe * denRe + denIm * denIm)).squareRoot()
    }
}

/// Filter memory for one channel of a Direct Form II Transposed biquad.
public struct BiquadState: Sendable {
    public var z1 = 0.0
    public var z2 = 0.0

    public init() {}

    @inline(__always)
    public mutating func process(_ x: Double, _ c: BiquadCoefficients) -> Double {
        let y = c.b0 * x + z1
        z1 = c.b1 * x - c.a1 * y + z2
        z2 = c.b2 * x - c.a2 * y
        return y
    }

    /// Clears memory that went non-finite and flushes values in or near the denormal range to zero.
    @inline(__always)
    public mutating func sanitize() {
        if !z1.isFinite || !z2.isFinite {
            z1 = 0
            z2 = 0
            return
        }
        if abs(z1) < 1e-20 { z1 = 0 }
        if abs(z2) < 1e-20 { z2 = 0 }
    }
}
