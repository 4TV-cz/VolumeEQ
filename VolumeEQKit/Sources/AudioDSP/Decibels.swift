import Foundation

public enum Decibels {
    /// Converts decibels to a linear amplitude factor (0 dB → 1.0, +6 dB ≈ 2.0).
    public static func toLinear(_ decibels: Double) -> Double {
        pow(10, decibels / 20)
    }

    /// Converts a linear amplitude factor to decibels (1.0 → 0 dB). Returns -inf for 0.
    public static func fromLinear(_ linear: Double) -> Double {
        linear > 0 ? 20 * log10(linear) : -.infinity
    }
}
