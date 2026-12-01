import Foundation
import os

/// Everything the processing chain needs to know about one audio stream.
public struct ProcessorParameters: Equatable, Sendable {
    /// Linear gain. 1 = unchanged; values above 1 boost (the soft limiter keeps peaks below full scale).
    public var volume: Double
    public var isMuted: Bool
    /// -1 = left only … 0 = centre … +1 = right only.
    public var balance: Double
    /// Equalizers applied in order (for example the app's EQ, then the system EQ). Inactive ones are skipped.
    public var equalizers: [EqualizerSettings]
    public var limiterEnabled: Bool

    public static let maxVolume = 4.0
    public static let neutral = ProcessorParameters()

    public init(
        volume: Double = 1,
        isMuted: Bool = false,
        balance: Double = 0,
        equalizers: [EqualizerSettings] = [],
        limiterEnabled: Bool = true
    ) {
        self.volume = volume
        self.isMuted = isMuted
        self.balance = balance
        self.equalizers = equalizers
        self.limiterEnabled = limiterEnabled
    }

    var channelGains: (left: Double, right: Double) {
        guard !isMuted else { return (0, 0) }
        let volume = min(max(volume, 0), Self.maxVolume)
        let balance = min(max(balance, -1), 1)
        return (volume * (balance > 0 ? 1 - balance : 1), volume * (balance < 0 ? 1 + balance : 1))
    }
}

/// Real-time-safe stereo processing chain:
/// preamp → biquad cascade → smoothed gain/balance → soft limiter.
///
/// Threading model:
/// - `update(_:)` and `setSampleRate(_:)` run on a control thread (typically main). They compute coefficients
///   outside the lock and copy them into a pre-allocated mailbox under an `os_unfair_lock`.
/// - `process(left:right:frameCount:)` runs on the Core Audio I/O thread. It never allocates and never blocks:
///   it only *tries* the lock to pick up new parameters, otherwise it keeps using the previous ones.
public final class AudioProcessor: @unchecked Sendable {
    public static let maxFilters = 64
    /// Time constant for volume changes; avoids zipper noise when sliders move.
    public static let gainSmoothingTime = 0.015

    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Control side — guarded by `lock`.
    private var parameters: ProcessorParameters
    private var controlSampleRate: Double
    private let pendingFilters: UnsafeMutablePointer<BiquadCoefficients>
    private var pendingFilterCount = 0
    private var pendingPreamp = 1.0
    private var pendingGains = (left: 1.0, right: 1.0)
    private var pendingLimiter = true
    private var pendingSmoothing = 0.0
    private var pendingResetState = false
    private var hasPending = false
    private var meters = Meters.silent

    // Render side — only touched by the I/O thread.
    private let filters: UnsafeMutablePointer<BiquadCoefficients>
    private var filterCount = 0
    private let statesLeft: UnsafeMutablePointer<BiquadState>
    private let statesRight: UnsafeMutablePointer<BiquadState>
    private var preamp = 1.0
    private var targetGains = (left: 1.0, right: 1.0)
    private var currentGains = (left: 1.0, right: 1.0)
    private var limiterEnabled = true
    private var smoothing = 1.0
    private var isPrimed = false

    /// Per-band level measurement for the EQ editor (off unless `setAnalyzerBands` is called).
    private let analyzer: BandAnalyzer

    public init(sampleRate: Double = 48_000, parameters: ProcessorParameters = .neutral) {
        lock = .allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        pendingFilters = .allocate(capacity: Self.maxFilters)
        pendingFilters.initialize(repeating: .passthrough, count: Self.maxFilters)
        filters = .allocate(capacity: Self.maxFilters)
        filters.initialize(repeating: .passthrough, count: Self.maxFilters)
        statesLeft = .allocate(capacity: Self.maxFilters)
        statesLeft.initialize(repeating: BiquadState(), count: Self.maxFilters)
        statesRight = .allocate(capacity: Self.maxFilters)
        statesRight.initialize(repeating: BiquadState(), count: Self.maxFilters)
        self.parameters = parameters
        controlSampleRate = sampleRate
        analyzer = BandAnalyzer(sampleRate: sampleRate)
        stage(parameters, sampleRate: sampleRate, resetState: true)
    }

    deinit {
        lock.deinitialize(count: 1)
        lock.deallocate()
        pendingFilters.deallocate()
        filters.deallocate()
        statesLeft.deallocate()
        statesRight.deallocate()
    }

    public var sampleRate: Double { withLock { controlSampleRate } }
    public var currentParameters: ProcessorParameters { withLock { parameters } }

    /// Publishes new parameters to the render thread. Safe to call at UI rates (slider drags).
    public func update(_ parameters: ProcessorParameters) {
        stage(parameters, sampleRate: sampleRate, resetState: false)
    }

    /// Recomputes coefficients for a new device sample rate and clears filter memory.
    public func setSampleRate(_ sampleRate: Double) {
        guard sampleRate > 0 else { return }
        stage(currentParameters, sampleRate: sampleRate, resetState: true)
        analyzer.setSampleRate(sampleRate)
    }

    // MARK: Band analyzer

    /// Starts measuring the level around these centre frequencies (≈ one octave each), before and after
    /// processing. Pass an empty array to switch the analyzer off.
    public func setAnalyzerBands(_ frequencies: [Double]) {
        analyzer.configure(frequencies: frequencies)
    }

    public var analyzerBands: [Double] { analyzer.bandFrequencies }

    /// Peak level per analyzer band (linear) since the previous call: `input` before processing, `output` after
    /// (EQ, volume, limiter). Resets them. Use a single reader.
    public func consumeSpectrum() -> (input: [Float], output: [Float]) {
        analyzer.consume()
    }

    /// Peak levels (linear, 0…1+) observed since the previous call.
    public struct Meters: Equatable, Sendable {
        /// Largest input sample, before any processing. Exactly 0 means no audio arrived at all.
        public var input: Float
        public var outputLeft: Float
        public var outputRight: Float

        public static let silent = Meters(input: 0, outputLeft: 0, outputRight: 0)

        public init(input: Float, outputLeft: Float, outputRight: Float) {
            self.input = input
            self.outputLeft = outputLeft
            self.outputRight = outputRight
        }

        public var output: Float { max(outputLeft, outputRight) }

        /// Combines two readings (keeps the larger peak of each).
        public func merged(with other: Meters) -> Meters {
            Meters(
                input: max(input, other.input),
                outputLeft: max(outputLeft, other.outputLeft),
                outputRight: max(outputRight, other.outputRight)
            )
        }
    }

    /// Returns the peak levels since the previous call and resets them. Use a single reader.
    public func consumeMeters() -> Meters {
        withLock {
            defer { meters = .silent }
            return meters
        }
    }

    /// Processes non-interleaved stereo audio in place. Real-time safe.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frameCount: Int) {
        pullPendingParameters()

        let count = filterCount
        let preamp = self.preamp
        let limiter = limiterEnabled
        let k = smoothing
        let targetLeft = targetGains.left, targetRight = targetGains.right
        var gainLeft = currentGains.left, gainRight = currentGains.right
        var peakInput: Float = 0, peakLeft: Float = 0, peakRight: Float = 0
        let analyzing = analyzer.beginBlock()

        for frame in 0..<frameCount {
            gainLeft += (targetLeft - gainLeft) * k
            gainRight += (targetRight - gainRight) * k

            let inLeft = left[frame], inRight = right[frame]
            peakInput = max(peakInput, abs(inLeft), abs(inRight))
            var l = Double(inLeft) * preamp
            var r = Double(inRight) * preamp
            for index in 0..<count {
                let c = filters[index]
                l = statesLeft[index].process(l, c)
                r = statesRight[index].process(r, c)
            }
            l *= gainLeft
            r *= gainRight
            if limiter {
                l = Self.softClip(l)
                r = Self.softClip(r)
            }
            if analyzing {
                analyzer.analyze(input: 0.5 * (Double(inLeft) + Double(inRight)), output: 0.5 * (l + r))
            }
            let outLeft = Float(l), outRight = Float(r)
            left[frame] = outLeft
            right[frame] = outRight
            peakLeft = max(peakLeft, abs(outLeft))
            peakRight = max(peakRight, abs(outRight))
        }

        // Snap once close enough so exact targets (e.g. 0 when muted) are reached.
        if abs(targetLeft - gainLeft) < 1e-6 { gainLeft = targetLeft }
        if abs(targetRight - gainRight) < 1e-6 { gainRight = targetRight }
        currentGains = (gainLeft, gainRight)
        if analyzing { analyzer.endBlock() }
        publishMeters(Meters(input: peakInput, outputLeft: peakLeft, outputRight: peakRight))
    }

    /// Transparent below ≈ -1 dBFS, then smoothly saturates towards (but never beyond) full scale.
    @inline(__always)
    static func softClip(_ x: Double) -> Double {
        let threshold = 0.891
        let magnitude = abs(x)
        guard magnitude > threshold else { return x }
        let headroom = 1 - threshold
        let shaped = threshold + headroom * tanh((magnitude - threshold) / headroom)
        return x < 0 ? -shaped : shaped
    }

    // MARK: - Private

    private func stage(_ parameters: ProcessorParameters, sampleRate: Double, resetState: Bool) {
        // Heavy work (allocation, trig) happens before taking the lock.
        var coefficients: [BiquadCoefficients] = []
        var preamp = 1.0
        for equalizer in parameters.equalizers where equalizer.isActive {
            preamp *= equalizer.preampLinear
            coefficients += equalizer.activeCoefficients(sampleRate: sampleRate)
        }
        let count = min(coefficients.count, Self.maxFilters)
        let smoothing = 1 - exp(-1 / (Self.gainSmoothingTime * sampleRate))

        withLock {
            self.parameters = parameters
            controlSampleRate = sampleRate
            coefficients.withUnsafeBufferPointer { source in
                if let base = source.baseAddress, count > 0 {
                    pendingFilters.update(from: base, count: count)
                }
            }
            pendingFilterCount = count
            pendingPreamp = preamp
            pendingGains = parameters.channelGains
            pendingLimiter = parameters.limiterEnabled
            pendingSmoothing = smoothing
            pendingResetState = pendingResetState || resetState
            hasPending = true
        }
    }

    private func pullPendingParameters() {
        guard os_unfair_lock_trylock(lock) else { return }
        defer { os_unfair_lock_unlock(lock) }
        guard hasPending else { return }

        if pendingFilterCount > 0 {
            filters.update(from: pendingFilters, count: pendingFilterCount)
        }
        if pendingResetState || pendingFilterCount != filterCount {
            statesLeft.update(repeating: BiquadState(), count: Self.maxFilters)
            statesRight.update(repeating: BiquadState(), count: Self.maxFilters)
        }
        filterCount = pendingFilterCount
        preamp = pendingPreamp
        targetGains = pendingGains
        limiterEnabled = pendingLimiter
        smoothing = pendingSmoothing
        if !isPrimed {
            currentGains = targetGains
            isPrimed = true
        }
        pendingResetState = false
        hasPending = false
    }

    private func publishMeters(_ reading: Meters) {
        guard os_unfair_lock_trylock(lock) else { return }
        meters = meters.merged(with: reading)
        os_unfair_lock_unlock(lock)
    }

    private func withLock<R>(_ body: () throws -> R) rethrows -> R {
        os_unfair_lock_lock(lock)
        defer { os_unfair_lock_unlock(lock) }
        return try body()
    }
}
