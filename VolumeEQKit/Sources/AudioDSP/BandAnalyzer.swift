import Foundation
import os

/// Real-time filter bank that measures the level in a set of frequency bands — the equalizer editor's live
/// spectrum: per band before processing (mono) and after it (left and right separately), plus the broadband peak
/// of each channel.
///
/// One constant-peak band-pass biquad per band and signal. Like `AudioProcessor`, configuration happens on a
/// control thread and is handed to the audio thread through a pre-allocated mailbox guarded by a try-lock; the
/// audio thread never allocates or blocks.
final class BandAnalyzer: @unchecked Sendable {
    static let maxBands = 32
    /// ≈ one-octave bandwidth, matching the graphic EQ bands.
    static let octaveQ = 1.41
    /// The three measured signals per band: before processing (mono), left after, right after.
    private static let signals = 3

    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Control side — guarded by `lock`.
    private var frequencies: [Double] = []
    private var q = octaveQ
    private var sampleRate: Double
    private let pending: UnsafeMutablePointer<BiquadCoefficients>
    private var pendingCount = 0
    private var hasPending = false
    /// Per band, `signals` blocks of `maxBands`: input, left, right.
    private let published: UnsafeMutablePointer<Float>
    /// Broadband peaks: input left, input right, output left, output right.
    private let publishedPeaks: UnsafeMutablePointer<Float>
    private var publishedCount = 0

    // Audio-thread side.
    private let coefficients: UnsafeMutablePointer<BiquadCoefficients>
    private var count = 0
    private let states: UnsafeMutablePointer<BiquadState>
    private let peaks: UnsafeMutablePointer<Float>
    private let blockPeaks: UnsafeMutablePointer<Float>

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        let slots = Self.signals * Self.maxBands
        pending = .allocate(capacity: Self.maxBands)
        pending.initialize(repeating: .passthrough, count: Self.maxBands)
        coefficients = .allocate(capacity: Self.maxBands)
        coefficients.initialize(repeating: .passthrough, count: Self.maxBands)
        states = .allocate(capacity: slots)
        states.initialize(repeating: BiquadState(), count: slots)
        published = .allocate(capacity: slots)
        published.initialize(repeating: 0, count: slots)
        peaks = .allocate(capacity: slots)
        peaks.initialize(repeating: 0, count: slots)
        publishedPeaks = .allocate(capacity: 4)
        publishedPeaks.initialize(repeating: 0, count: 4)
        blockPeaks = .allocate(capacity: 4)
        blockPeaks.initialize(repeating: 0, count: 4)
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
        pending.deallocate()
        coefficients.deallocate()
        states.deallocate()
        for buffer in [published, peaks, publishedPeaks, blockPeaks] { buffer.deallocate() }
    }

    // MARK: Control thread

    /// Measures these centre frequencies with band-pass filters of quality `q` (empty = analyzer off, no CPU cost).
    func configure(frequencies: [Double], q: Double) {
        withLock { stage(Array(frequencies.prefix(Self.maxBands)), q: q, sampleRate: sampleRate) }
    }

    func setSampleRate(_ rate: Double) {
        guard rate > 0 else { return }
        withLock { stage(frequencies, q: q, sampleRate: rate) }
    }

    var bandFrequencies: [Double] { withLock { frequencies } }

    /// Peak levels (linear) since the previous call; resets them.
    func consume() -> AudioProcessor.Spectrum {
        withLock {
            func band(_ signal: Int) -> [Float] {
                Array(UnsafeBufferPointer(start: published + signal * Self.maxBands, count: publishedCount))
            }
            let spectrum = AudioProcessor.Spectrum(
                input: band(0), left: band(1), right: band(2),
                inputPeakLeft: publishedPeaks[0], inputPeakRight: publishedPeaks[1],
                peakLeft: publishedPeaks[2], peakRight: publishedPeaks[3]
            )
            published.update(repeating: 0, count: Self.signals * Self.maxBands)
            publishedPeaks.update(repeating: 0, count: 4)
            return spectrum
        }
    }

    /// Lock held. Coefficient math is cheap (≤ 32 bands), so it's done under the lock.
    private func stage(_ frequencies: [Double], q: Double, sampleRate: Double) {
        self.frequencies = frequencies
        self.q = q
        self.sampleRate = sampleRate
        for (index, frequency) in frequencies.enumerated() {
            // A band at or above Nyquist (20 kHz at a 32 kHz rate) would be unstable: measure just below it.
            let safe = min(frequency, 0.45 * sampleRate)
            pending[index] = .bandPass(frequency: safe, q: q, sampleRate: sampleRate)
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
                states.update(repeating: BiquadState(), count: Self.signals * Self.maxBands)
                // New band layout (or analyzer off): drop readings of the old layout.
                published.update(repeating: 0, count: Self.signals * Self.maxBands)
                publishedPeaks.update(repeating: 0, count: 4)
                publishedCount = count
                hasPending = false
            }
            os_unfair_lock_unlock(lock)
        }
        guard count > 0 else { return false }
        for signal in 0..<Self.signals {
            (peaks + signal * Self.maxBands).update(repeating: 0, count: count)
        }
        blockPeaks.update(repeating: 0, count: 4)
        return true
    }

    /// One stereo frame before (`inputLeft`, `inputRight`) and after (`left`, `right`) processing.
    @inline(__always)
    func analyze(inputLeft: Double, inputRight: Double, left: Double, right: Double) {
        let input = 0.5 * (inputLeft + inputRight)
        let n = Self.maxBands
        for band in 0..<count {
            let c = coefficients[band]
            let a = Float(abs(states[band].process(input, c)))
            let l = Float(abs(states[n + band].process(left, c)))
            let r = Float(abs(states[2 * n + band].process(right, c)))
            if a > peaks[band] { peaks[band] = a }
            if l > peaks[n + band] { peaks[n + band] = l }
            if r > peaks[2 * n + band] { peaks[2 * n + band] = r }
        }
        blockPeaks[0] = max(blockPeaks[0], Float(abs(inputLeft)))
        blockPeaks[1] = max(blockPeaks[1], Float(abs(inputRight)))
        blockPeaks[2] = max(blockPeaks[2], Float(abs(left)))
        blockPeaks[3] = max(blockPeaks[3], Float(abs(right)))
    }

    @inline(__always)
    func endBlock() {
        for index in 0..<(Self.signals * Self.maxBands) where index % Self.maxBands < count {
            states[index].sanitize()
        }
        guard os_unfair_lock_trylock(lock) else { return }
        if publishedCount != count {
            published.update(repeating: 0, count: Self.signals * Self.maxBands)
            publishedPeaks.update(repeating: 0, count: 4)
            publishedCount = count
        }
        for signal in 0..<Self.signals {
            let base = signal * Self.maxBands
            for band in 0..<count {
                published[base + band] = max(published[base + band], peaks[base + band])
            }
        }
        for index in 0..<4 {
            publishedPeaks[index] = max(publishedPeaks[index], blockPeaks[index])
        }
        os_unfair_lock_unlock(lock)
    }

    private func withLock<R>(_ body: () throws -> R) rethrows -> R {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body()
    }
}
