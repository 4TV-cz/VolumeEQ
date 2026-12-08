import AudioDSP
import Foundation

/// What the equalizer editor's analyzer shows for one target, in dBFS, with the ballistics of a studio analyzer:
///
/// - the live spectrum of each channel (and the mono input before processing) jumps up at once and falls at
///   `release` dB per second, so it moves smoothly instead of flickering;
/// - a max trace per channel holds every peak for `holdTime`, then falls at `traceSpeed`;
/// - a min trace per channel holds every dip for `holdTime`, then rises at `traceSpeed` — together they show each
///   band's dynamic range. It starts with the first audible reading, and silence (a pause) doesn't pull it down;
/// - per channel, the broadband level, a held peak and the loudest and quietest level since `resetStatistics()`
///   (silence doesn't count as the quietest level).
struct SpectrumDisplay: Equatable {
    static let floor = -96.0
    static let release = 30.0
    static let holdTime = 2.0
    static let traceSpeed = 10.0
    static let meterRelease = Double(LevelMeters.releaseDecibelsPerSecond)
    static let peakHoldTime = 1.5
    /// Readings below this are silence: they don't set the quietest level.
    static let silenceThreshold = -80.0

    struct Channel: Equatable {
        /// Live level per band.
        var bands: [Double]
        var maxTrace: [Double]
        var minTrace: [Double]
        fileprivate var maxHold: [Double]
        fileprivate var minHold: [Double]
        /// Broadband level (decaying peak), its held peak, and the extremes since the last reset.
        var level = SpectrumDisplay.floor
        var peakHold = SpectrumDisplay.floor
        fileprivate var peakHoldRemaining = 0.0
        var maximum: Double?
        var minimum: Double?

        init(count: Int) {
            bands = Array(repeating: SpectrumDisplay.floor, count: count)
            maxTrace = bands
            minTrace = bands
            maxHold = Array(repeating: 0, count: count)
            minHold = maxHold
        }
    }

    let frequencies: [Double]
    /// Before processing (mono).
    var input: [Double]
    var left: Channel
    var right: Channel

    init(frequencies: [Double]) {
        self.frequencies = frequencies
        input = Array(repeating: Self.floor, count: frequencies.count)
        left = Channel(count: frequencies.count)
        right = Channel(count: frequencies.count)
    }

    static func decibels(_ linear: Float) -> Double {
        linear > 0 ? max(Self.floor, 20 * log10(Double(linear))) : Self.floor
    }

    /// Adds a reading (`AudioProcessor.Spectrum`, linear peaks since the previous one) taken `elapsed` seconds
    /// after the previous one. A reading of another band count is ignored.
    mutating func update(with reading: AudioProcessor.Spectrum, elapsed: TimeInterval) {
        guard reading.left.count == frequencies.count, reading.right.count == frequencies.count,
              reading.input.count == frequencies.count else { return }
        let dt = min(max(elapsed, 0), 0.5) // a stalled timer shouldn't wipe everything in one step
        let fall = Self.release * dt
        for index in input.indices {
            input[index] = max(Self.decibels(reading.input[index]), input[index] - fall)
        }
        Self.update(&left, bands: reading.left, peak: reading.peakLeft, dt: dt)
        Self.update(&right, bands: reading.right, peak: reading.peakRight, dt: dt)
    }

    private static func update(_ channel: inout Channel, bands: [Float], peak: Float, dt: Double) {
        let fall = release * dt, trace = traceSpeed * dt
        for index in channel.bands.indices {
            let reading = decibels(bands[index])
            let audible = reading > silenceThreshold
            let level = max(reading, channel.bands[index] - fall)
            channel.bands[index] = level
            if level >= channel.maxTrace[index] {
                channel.maxTrace[index] = level
                channel.maxHold[index] = holdTime
            } else if channel.maxHold[index] > 0 {
                channel.maxHold[index] -= dt
            } else {
                channel.maxTrace[index] = max(level, channel.maxTrace[index] - trace)
            }
            if channel.minTrace[index] <= floor { // nothing audible measured yet
                if audible {
                    channel.minTrace[index] = level
                    channel.minHold[index] = holdTime
                }
            } else if audible && level <= channel.minTrace[index] {
                channel.minTrace[index] = level
                channel.minHold[index] = holdTime
            } else if channel.minHold[index] > 0 {
                channel.minHold[index] -= dt
            } else if audible {
                channel.minTrace[index] = min(level, channel.minTrace[index] + trace)
            }
        }
        let reading = decibels(peak)
        channel.level = max(reading, channel.level - meterRelease * dt)
        if channel.level >= channel.peakHold {
            channel.peakHold = channel.level
            channel.peakHoldRemaining = peakHoldTime
        } else if channel.peakHoldRemaining > 0 {
            channel.peakHoldRemaining -= dt
        } else {
            channel.peakHold = max(channel.level, channel.peakHold - meterRelease * dt)
        }
        channel.maximum = max(channel.maximum ?? reading, reading)
        if reading > silenceThreshold {
            channel.minimum = min(channel.minimum ?? reading, reading)
        }
    }

    /// Starts the loudest / quietest readouts and the max / min traces afresh.
    mutating func resetStatistics() {
        for keyPath in [\SpectrumDisplay.left, \SpectrumDisplay.right] {
            self[keyPath: keyPath].maximum = nil
            self[keyPath: keyPath].minimum = nil
            self[keyPath: keyPath].maxTrace = self[keyPath: keyPath].bands
            self[keyPath: keyPath].minTrace = self[keyPath: keyPath].bands
            self[keyPath: keyPath].peakHold = self[keyPath: keyPath].level
        }
    }

    /// The live level after processing (louder channel) and before it, at the analyzer band nearest to
    /// `frequency` (log scale) — for a fader's meter.
    func levels(near frequency: Double) -> (output: Double, input: Double)? {
        guard frequency > 0, let index = frequencies.indices.min(by: {
            abs(log2(frequencies[$0] / frequency)) < abs(log2(frequencies[$1] / frequency))
        }) else { return nil }
        return (max(left.bands[index], right.bands[index]), input[index])
    }
}
