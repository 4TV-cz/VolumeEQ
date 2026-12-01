import Foundation
import os

/// Real-time filter bank that measures the level in a set of frequency bands, before and after processing —
/// used for the equalizer editor's live per-band meters.
///
/// One constant-peak band-pass biquad per band (≈ one octave wide) runs on the mono sum of the signal. Like
/// `AudioProcessor`, configuration happens on a control thread and is handed to the audio thread through a
/// pre-allocated mailbox guarded by a try-lock; the audio thread never allocates or blocks.
final class BandAnalyzer: @unchecked Sendable {
    static let maxBands = 32
    /// ≈ one-octave bandwidth, matching the graphic EQ bands.
    static let bandQ = 1.41

    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Control side — guarded by `lock`.
    private var frequencies: [Double] = []
    private var sampleRate: Double
    private let pending: UnsafeMutablePointer<BiquadCoefficients>
    private var pendingCount = 0
    private var hasPending = false
    private let publishedInput: UnsafeMutablePointer<Float>
    private let publishedOutput: UnsafeMutablePointer<Float>
    private var publishedCount = 0

    // Audio-thread side.
    private let coefficients: UnsafeMutablePointer<BiquadCoefficients>
    private var count = 0
    private let statesInput: UnsafeMutablePointer<BiquadState>
    private let statesOutput: UnsafeMutablePointer<BiquadState>
    private let peaksInput: UnsafeMutablePointer<Float>
    private let peaksOutput: UnsafeMutablePointer<Float>

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        func coefficientsBuffer() -> UnsafeMutablePointer<BiquadCoefficients> {
            let buffer = UnsafeMutablePointer<BiquadCoefficients>.allocate(capacity: Self.maxBands)
            buffer.initialize(repeating: .passthrough, count: Self.maxBands)
            return buffer
        }
        func statesBuffer() -> UnsafeMutablePointer<BiquadState> {
            let buffer = UnsafeMutablePointer<BiquadState>.allocate(capacity: Self.maxBands)
            buffer.initialize(repeating: BiquadState(), count: Self.maxBands)
            return buffer
        }
        func levelsBuffer() -> UnsafeMutablePointer<Float> {
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: Self.maxBands)
            buffer.initialize(repeating: 0, count: Self.maxBands)
            return buffer
        }
        pending = coefficientsBuffer()
        coefficients = coefficientsBuffer()
        statesInput = statesBuffer()
        statesOutput = statesBuffer()
        publishedInput = levelsBuffer()
        publishedOutput = levelsBuffer()
        peaksInput = levelsBuffer()
        peaksOutput = levelsBuffer()
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
        for buffer in [pending, coefficients] { buffer.deallocate() }
        for buffer in [statesInput, statesOutput] { buffer.deallocate() }
        for buffer in [publishedInput, publishedOutput, peaksInput, peaksOutput] { buffer.deallocate() }
    }

    // MARK: Control thread

    /// Measures these centre frequencies (empty = analyzer off, no CPU cost).
    func configure(frequencies: [Double]) {
        withLock { stage(Array(frequencies.prefix(Self.maxBands)), sampleRate: sampleRate) }
    }

    func setSampleRate(_ rate: Double) {
        guard rate > 0 else { return }
        withLock { stage(frequencies, sampleRate: rate) }
    }

    var bandFrequencies: [Double] { withLock { frequencies } }

    /// Peak level per band (linear) since the previous call, before and after processing; resets them.
    func consume() -> (input: [Float], output: [Float]) {
        withLock {
            let input = Array(UnsafeBufferPointer(start: publishedInput, count: publishedCount))
            let output = Array(UnsafeBufferPointer(start: publishedOutput, count: publishedCount))
            publishedInput.update(repeating: 0, count: Self.maxBands)
            publishedOutput.update(repeating: 0, count: Self.maxBands)
            return (input, output)
        }
    }

    /// Lock held. Coefficient math is cheap (≤ 32 bands), so it's done under the lock.
    private func stage(_ frequencies: [Double], sampleRate: Double) {
        self.frequencies = frequencies
        self.sampleRate = sampleRate
        for (index, frequency) in frequencies.enumerated() {
            pending[index] = .bandPass(frequency: frequency, q: Self.bandQ, sampleRate: sampleRate)
        }
        pendingCount = frequencies.count
        hasPending = true
    }

    // MARK: Audio thread

    /// Call once per render block before `analyze`. Returns false when the analyzer is off.
    @inline(__always)
    func beginBlock() -> Bool {
        if os_unfair_lock_trylock(lock) {
            if hasPending {
                if pendingCount > 0 { coefficients.update(from: pending, count: pendingCount) }
                count = pendingCount
                statesInput.update(repeating: BiquadState(), count: Self.maxBands)
                statesOutput.update(repeating: BiquadState(), count: Self.maxBands)
                // New band layout (or analyzer off): drop readings of the old layout.
                publishedInput.update(repeating: 0, count: Self.maxBands)
                publishedOutput.update(repeating: 0, count: Self.maxBands)
                publishedCount = count
                hasPending = false
            }
            os_unfair_lock_unlock(lock)
        }
        guard count > 0 else { return false }
        peaksInput.update(repeating: 0, count: count)
        peaksOutput.update(repeating: 0, count: count)
        return true
    }

    /// One mono sample before (`input`) and after (`output`) processing.
    @inline(__always)
    func analyze(input: Double, output: Double) {
        for band in 0..<count {
            let c = coefficients[band]
            let a = abs(statesInput[band].process(input, c))
            let b = abs(statesOutput[band].process(output, c))
            if Float(a) > peaksInput[band] { peaksInput[band] = Float(a) }
            if Float(b) > peaksOutput[band] { peaksOutput[band] = Float(b) }
        }
    }

    @inline(__always)
    func endBlock() {
        guard os_unfair_lock_trylock(lock) else { return }
        if publishedCount != count {
            publishedInput.update(repeating: 0, count: Self.maxBands)
            publishedOutput.update(repeating: 0, count: Self.maxBands)
            publishedCount = count
        }
        for band in 0..<count {
            publishedInput[band] = max(publishedInput[band], peaksInput[band])
            publishedOutput[band] = max(publishedOutput[band], peaksOutput[band])
        }
        os_unfair_lock_unlock(lock)
    }

    private func withLock<R>(_ body: () throws -> R) rethrows -> R {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body()
    }
}
