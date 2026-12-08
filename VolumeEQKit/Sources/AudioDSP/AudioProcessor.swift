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
        let factors = Self.balanceFactors(balance)
        return (volume * factors.left, volume * factors.right)
    }

    /// The gain a balance gives each channel: the far side is turned down, the near side stays at 1.
    static func balanceFactors(_ balance: Double) -> (left: Double, right: Double) {
        let balance = balance.isFinite ? min(max(balance, -1), 1) : 0
        return (balance > 0 ? 1 - balance : 1, balance < 0 ? 1 + balance : 1)
    }

    /// One balance (plus a gain, ≤ 1) with the same effect as applying `first` and then `second` — for a stream that
    /// gets both an app's and its output device's balance in one processor. Opposite balances turn both channels
    /// down, which a balance alone can't express: that part is the gain.
    public static func combinedBalance(_ first: Double, _ second: Double) -> (balance: Double, gain: Double) {
        let a = balanceFactors(first), b = balanceFactors(second)
        let left = a.left * b.left, right = a.right * b.right
        let loudest = max(left, right)
        guard loudest > 0 else { return (0, 0) }
        let balance = left >= right ? -(1 - right / loudest) : 1 - left / loudest
        return (balance, loudest)
    }
}

/// Real-time-safe stereo processing chain:
/// biquad cascade → smoothed gain (volume × balance × preamp) → stereo-linked peak limiter → soft clip.
///
/// The limiter keeps peaks at −1 dBFS with one gain for both channels (so the stereo image doesn't shift) and no
/// latency: instant attack, a short hold (a steady tone keeps a constant gain instead of being distorted), then a
/// slow release. It is also the equalizer's headroom: boosts are not offset by a fixed preamp, so the level is
/// only lowered while a boost would really clip, and the slow release turns that into a gentle dip rather than
/// pumping on every beat. The tanh soft clip after it is only a safety net.
///
/// Parameter changes are glitch-free: gains (including the preamp) are smoothed, every band keeps a fixed filter
/// slot (a band at 0 dB stays in the chain, so moving it doesn't change the layout), and a change of layout
/// (an equalizer switched on or off, a different band list) crossfades from the old chain to the new one.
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
    /// Crossfade from the old to the new filter chain when the layout changes.
    public static let crossfadeTime = 0.010
    /// Peak limiter: ceiling (−1 dBFS, the soft clip's threshold), hold after the last peak, release time constant.
    public static let limiterCeiling = 0.891
    /// Longer than the gap between a 20 Hz tone's peaks (25 ms), so bass keeps one gain from peak to peak.
    public static let limiterHoldTime = 0.025
    public static let limiterReleaseTime = 0.5
    /// The editor's spectrum: the 31 ISO third-octave bands from 20 Hz to 20 kHz.
    public static let analyzerFrequencies: [Double] = [
        20, 25, 31.5, 40, 50, 63, 80, 100, 125, 160, 200, 250, 315, 400, 500, 630, 800,
        1_000, 1_250, 1_600, 2_000, 2_500, 3_150, 4_000, 5_000, 6_300, 8_000, 10_000, 12_500, 16_000, 20_000,
    ]
    /// Band-pass quality for a third of an octave.
    public static let analyzerQ = 4.32

    private let lock: UnsafeMutablePointer<os_unfair_lock>

    // Control side — guarded by `lock`.
    private var parameters: ProcessorParameters
    private var controlSampleRate: Double
    private let pendingFilters: UnsafeMutablePointer<BiquadCoefficients>
    private var pendingFilterCount = 0
    private var pendingGains = (left: 1.0, right: 1.0)
    private var pendingCrossfadeFrames = 480
    private var pendingLayoutChanged = false
    private var stagedLayout: [[EqualizerBand.Slot]] = []
    private var pendingLimiter = true
    private var pendingLimiterHold = 480
    private var pendingLimiterRelease = 0.0
    private var pendingSmoothing = 0.0
    private var pendingResetState = false
    private var hasPending = false
    private var meters = Meters.silent

    // Render side — only touched by the I/O thread.
    private let filters: UnsafeMutablePointer<BiquadCoefficients>
    private var filterCount = 0
    private let statesLeft: UnsafeMutablePointer<BiquadState>
    private let statesRight: UnsafeMutablePointer<BiquadState>
    // The previous chain while crossfading into a new layout.
    private let fadeFilters: UnsafeMutablePointer<BiquadCoefficients>
    private let fadeStatesLeft: UnsafeMutablePointer<BiquadState>
    private let fadeStatesRight: UnsafeMutablePointer<BiquadState>
    private var fadeCount = 0
    private var fadeRemaining = 0
    private var crossfadeFrames = 480
    private var targetGains = (left: 1.0, right: 1.0)
    private var currentGains = (left: 1.0, right: 1.0)
    private var limiterEnabled = true
    private var limiterHoldFrames = 480
    private var limiterRelease = 1.0
    private var limiterGain = 1.0
    private var limiterHold = 0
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
        fadeFilters = .allocate(capacity: Self.maxFilters)
        fadeFilters.initialize(repeating: .passthrough, count: Self.maxFilters)
        fadeStatesLeft = .allocate(capacity: Self.maxFilters)
        fadeStatesLeft.initialize(repeating: BiquadState(), count: Self.maxFilters)
        fadeStatesRight = .allocate(capacity: Self.maxFilters)
        fadeStatesRight.initialize(repeating: BiquadState(), count: Self.maxFilters)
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
        fadeFilters.deallocate()
        fadeStatesLeft.deallocate()
        fadeStatesRight.deallocate()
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

    /// Starts measuring the level around these centre frequencies (band-pass filters of quality `q`; the default
    /// is about one octave wide), before and after processing. Pass an empty array to switch the analyzer off.
    public func setAnalyzerBands(_ frequencies: [Double], q: Double = 1.41) {
        analyzer.configure(frequencies: frequencies, q: q)
    }

    public var analyzerBands: [Double] { analyzer.bandFrequencies }

    /// What the analyzer measured since the previous `consumeSpectrum()`: peak levels, linear (1 = 0 dBFS).
    public struct Spectrum: Equatable, Sendable {
        /// Per band, before processing (mono sum).
        public var input: [Float]
        /// Per band, after processing (EQ, volume, balance, limiter).
        public var left: [Float]
        public var right: [Float]
        /// Broadband peak of each channel before and after processing.
        public var inputPeakLeft: Float
        public var inputPeakRight: Float
        public var peakLeft: Float
        public var peakRight: Float

        public static let empty = Spectrum(input: [], left: [], right: [])

        public init(input: [Float], left: [Float], right: [Float], inputPeakLeft: Float = 0, inputPeakRight: Float = 0,
                    peakLeft: Float = 0, peakRight: Float = 0) {
            self.input = input
            self.left = left
            self.right = right
            self.inputPeakLeft = inputPeakLeft
            self.inputPeakRight = inputPeakRight
            self.peakLeft = peakLeft
            self.peakRight = peakRight
        }

        /// Per band, after processing: the louder channel.
        public var output: [Float] { zip(left, right).map { max($0, $1) } }

        /// Combines two readings of the same band layout (keeps the larger peak of each); a reading of another
        /// layout replaces an empty one.
        public func merged(with other: Spectrum) -> Spectrum {
            guard other.left.count == left.count else { return left.isEmpty ? other : self }
            func larger(_ a: [Float], _ b: [Float]) -> [Float] { zip(a, b).map { max($0, $1) } }
            return Spectrum(
                input: larger(input, other.input), left: larger(left, other.left), right: larger(right, other.right),
                inputPeakLeft: max(inputPeakLeft, other.inputPeakLeft), inputPeakRight: max(inputPeakRight, other.inputPeakRight),
                peakLeft: max(peakLeft, other.peakLeft), peakRight: max(peakRight, other.peakRight)
            )
        }
    }

    /// Peak levels per analyzer band and per channel since the previous call. Resets them. Use a single reader.
    public func consumeSpectrum() -> Spectrum {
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
        let oldCount = fadeCount
        let fadeLength = Double(max(crossfadeFrames, 1))
        var fadeRemaining = self.fadeRemaining
        let limiter = limiterEnabled
        let ceiling = Self.limiterCeiling
        let holdFrames = limiterHoldFrames
        let release = limiterRelease
        var limitGain = limiter ? limiterGain : 1
        var hold = limiterHold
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
            var l = Double(inLeft)
            var r = Double(inRight)
            for index in 0..<count {
                let c = filters[index]
                l = statesLeft[index].process(l, c)
                r = statesRight[index].process(r, c)
            }
            if fadeRemaining > 0 {
                // Still fading out the previous chain: mix it in with a linearly falling weight.
                var oldL = Double(inLeft)
                var oldR = Double(inRight)
                for index in 0..<oldCount {
                    let c = fadeFilters[index]
                    oldL = fadeStatesLeft[index].process(oldL, c)
                    oldR = fadeStatesRight[index].process(oldR, c)
                }
                let weight = Double(fadeRemaining) / fadeLength
                l += (oldL - l) * weight
                r += (oldR - r) * weight
                fadeRemaining -= 1
            }
            l *= gainLeft
            r *= gainRight
            if limiter {
                let peak = max(abs(l), abs(r))
                let level = peak * limitGain
                if level > ceiling {
                    limitGain = ceiling / peak
                    hold = holdFrames
                } else if level > ceiling * 0.995 {
                    hold = holdFrames // still at the ceiling: keep this gain
                } else if hold > 0 {
                    hold -= 1
                } else if limitGain < 1 {
                    limitGain = min(1, limitGain + (1 - limitGain) * release)
                }
                l = Self.softClip(l * limitGain)
                r = Self.softClip(r * limitGain)
            }
            if analyzing {
                analyzer.analyze(inputLeft: Double(inLeft), inputRight: Double(inRight), left: l, right: r)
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
        limiterGain = limitGain > 0.99999 ? 1 : limitGain
        limiterHold = hold
        self.fadeRemaining = fadeRemaining
        Self.sanitize(statesLeft, count: count)
        Self.sanitize(statesRight, count: count)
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

    /// Keeps filter memory usable after a block: a NaN/Inf (from a bad input sample) would otherwise stick until the
    /// next reset, and tiny values decaying through the denormal range are slow on some CPUs.
    @inline(__always)
    private static func sanitize(_ states: UnsafeMutablePointer<BiquadState>, count: Int) {
        for index in 0..<count {
            states[index].sanitize()
        }
    }

    // MARK: - Private

    private func stage(_ parameters: ProcessorParameters, sampleRate: Double, resetState: Bool) {
        // Heavy work (allocation, trig) happens before taking the lock.
        var coefficients: [BiquadCoefficients] = []
        var preamp = 1.0
        for equalizer in parameters.equalizers where equalizer.isActive {
            preamp *= equalizer.preampLinear
            coefficients += equalizer.processingCoefficients(sampleRate: sampleRate)
        }
        let count = min(coefficients.count, Self.maxFilters)
        let smoothing = 1 - exp(-1 / (Self.gainSmoothingTime * sampleRate))
        let channelGains = parameters.channelGains
        // The band layout: which bands sit in which filter slot. Gains alone never change it.
        let layout = Self.layout(of: parameters)

        withLock {
            self.parameters = parameters
            controlSampleRate = sampleRate
            coefficients.withUnsafeBufferPointer { source in
                if let base = source.baseAddress, count > 0 {
                    pendingFilters.update(from: base, count: count)
                }
            }
            pendingFilterCount = count
            // The filters are linear, so the preamp can join the smoothed output gain (no step when it changes).
            pendingGains = (channelGains.left * preamp, channelGains.right * preamp)
            pendingLimiter = parameters.limiterEnabled
            pendingLimiterHold = Int(Self.limiterHoldTime * sampleRate)
            pendingLimiterRelease = 1 - exp(-1 / (Self.limiterReleaseTime * sampleRate))
            pendingSmoothing = smoothing
            pendingCrossfadeFrames = Int(Self.crossfadeTime * sampleRate)
            pendingLayoutChanged = pendingLayoutChanged || layout != stagedLayout
            stagedLayout = layout
            pendingResetState = pendingResetState || resetState
            hasPending = true
        }
    }

    private func pullPendingParameters() {
        guard os_unfair_lock_trylock(lock) else { return }
        defer { os_unfair_lock_unlock(lock) }
        guard hasPending else { return }

        let layoutChanged = pendingLayoutChanged || pendingFilterCount != filterCount
        if pendingResetState || !isPrimed {
            // New sample rate (or first use): all coefficients change meaning, start clean.
            statesLeft.update(repeating: BiquadState(), count: Self.maxFilters)
            statesRight.update(repeating: BiquadState(), count: Self.maxFilters)
            fadeRemaining = 0
        } else if layoutChanged {
            // Keep the current chain running for a moment and crossfade into the new one.
            fadeFilters.update(from: filters, count: filterCount)
            fadeStatesLeft.update(from: statesLeft, count: filterCount)
            fadeStatesRight.update(from: statesRight, count: filterCount)
            fadeCount = filterCount
            fadeRemaining = pendingCrossfadeFrames
            statesLeft.update(repeating: BiquadState(), count: Self.maxFilters)
            statesRight.update(repeating: BiquadState(), count: Self.maxFilters)
        }
        if pendingFilterCount > 0 {
            filters.update(from: pendingFilters, count: pendingFilterCount)
        }
        filterCount = pendingFilterCount
        crossfadeFrames = pendingCrossfadeFrames
        targetGains = pendingGains
        limiterEnabled = pendingLimiter
        limiterHoldFrames = pendingLimiterHold
        limiterRelease = pendingLimiterRelease
        smoothing = pendingSmoothing
        if !isPrimed {
            currentGains = targetGains
            isPrimed = true
        }
        pendingResetState = false
        pendingLayoutChanged = false
        hasPending = false
    }

    /// What decides the filter layout: the active equalizers' band types and frequencies (not their gains).
    private static func layout(of parameters: ProcessorParameters) -> [[EqualizerBand.Slot]] {
        parameters.equalizers.filter(\.isActive).map { $0.bands.map(\.slot) }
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
