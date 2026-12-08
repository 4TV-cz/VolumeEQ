import Foundation
import Testing
@testable import AudioDSP

@Suite struct AudioProcessorTests {
    let sampleRate = 48_000.0

    func sine(_ frequency: Double, amplitude: Float = 0.5, count: Int = 48_000) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
    }

    func run(_ processor: AudioProcessor, left: inout [Float], right: inout [Float], blockSize: Int = 512) {
        precondition(left.count == right.count)
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var offset = 0
                while offset < l.count {
                    let count = min(blockSize, l.count - offset)
                    processor.process(left: l.baseAddress! + offset, right: r.baseAddress! + offset, frameCount: count)
                    offset += count
                }
            }
        }
    }

    func rms(_ samples: ArraySlice<Float>) -> Double {
        (samples.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(samples.count)).squareRoot()
    }

    @Test func neutralParametersAreTransparent() {
        let processor = AudioProcessor(sampleRate: sampleRate)
        let input = sine(440)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        #expect(left == input)
        #expect(right == input)
    }

    @Test func volumeChangeIsSmoothedAndConverges() {
        let processor = AudioProcessor(sampleRate: sampleRate)
        var warmUpLeft = [Float](repeating: 0.5, count: 512), warmUpRight = warmUpLeft
        run(processor, left: &warmUpLeft, right: &warmUpRight) // first parameters are applied without a ramp
        processor.update(ProcessorParameters(volume: 0.5))
        var left = [Float](repeating: 0.5, count: 9_600), right = left
        run(processor, left: &left, right: &right)
        #expect(left[0] > 0.45) // starts near the old gain: no jump
        #expect(abs(left.last! - 0.25) < 1e-4)
    }

    @Test func muteSilencesOutput() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(isMuted: true))
        var left = sine(1_000), right = sine(1_000)
        run(processor, left: &left, right: &right)
        #expect(left.allSatisfy { $0 == 0 })
        #expect(right.allSatisfy { $0 == 0 })
    }

    @Test func balanceFullyLeftSilencesRightChannel() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(balance: -1))
        var left = sine(1_000), right = sine(1_000)
        run(processor, left: &left, right: &right)
        #expect(right.allSatisfy { $0 == 0 })
        #expect(rms(left[...]) > 0.3)
    }

    @Test func limiterKeepsBoostedOutputBelowFullScale() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(volume: 4))
        var left = sine(200, amplitude: 0.9), right = left
        run(processor, left: &left, right: &right)
        #expect(left.allSatisfy { abs($0) <= 1 })
    }

    @Test func peakingBandBoostsMatchingTone() {
        var eq = EqualizerSettings(isEnabled: true, isAutoPreampEnabled: false)
        eq.setGain(6, forBand: 5) // +6 dB at 1 kHz
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [eq]))
        let input = sine(1_000, amplitude: 0.2)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        let ratio = rms(left[24_000...]) / rms(input[24_000...])
        #expect(abs(Decibels.fromLinear(ratio) - 6) < 0.2)

        // Automatic headroom doesn't offset it: the band still adds its full 6 dB.
        eq.isAutoPreampEnabled = true
        processor.update(ProcessorParameters(equalizers: [eq]))
        var autoLeft = input, autoRight = input
        run(processor, left: &autoLeft, right: &autoRight)
        let autoRatio = rms(autoLeft[24_000...]) / rms(input[24_000...])
        #expect(abs(Decibels.fromLinear(autoRatio) - 6) < 0.2)
    }

    @Test func inactiveEqualizersAddNoFilters() {
        let processor = AudioProcessor(
            sampleRate: sampleRate,
            parameters: ProcessorParameters(equalizers: [EqualizerSettings(isEnabled: true), .flat])
        )
        let input = sine(440)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        #expect(left == input)
    }

    @Test func metersReportInputAndOutputAndReset() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(volume: 0.5))
        var left = sine(440, amplitude: 0.5), right = sine(440, amplitude: 0.25)
        run(processor, left: &left, right: &right)
        let meters = processor.consumeMeters()
        #expect(abs(meters.input - 0.5) < 0.01)       // before the gain
        #expect(abs(meters.outputLeft - 0.25) < 0.01)  // after the gain
        #expect(abs(meters.outputRight - 0.125) < 0.01)
        #expect(processor.consumeMeters() == .silent)
    }

    @Test func mutedProcessorStillMetersInput() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(isMuted: true))
        var left = sine(440, amplitude: 0.3), right = left
        run(processor, left: &left, right: &right)
        let meters = processor.consumeMeters()
        #expect(meters.input > 0.29) // the silence watchdog relies on this
        #expect(meters.output == 0)
    }

    @Test func silentInputReportsZero() {
        let processor = AudioProcessor(sampleRate: sampleRate)
        var left = [Float](repeating: 0, count: 1_024), right = left
        run(processor, left: &left, right: &right)
        #expect(processor.consumeMeters().input == 0)
    }

    // MARK: Automatic headroom: only the changed frequencies change

    func bassBoost() throws -> EqualizerSettings {
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(try #require(EqualizerPreset.named("Bass Boost")))
        return eq
    }

    /// Output level ÷ input level of a steady tone, in dB (second half, after settling).
    func gainDB(_ eq: EqualizerSettings, frequency: Double, amplitude: Float) -> Double {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [eq]))
        let input = sine(frequency, amplitude: amplitude, count: 96_000)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        return Decibels.fromLinear(rms(left[48_000...]) / rms(input[48_000...]))
    }

    @Test(arguments: [2_000.0, 4_000.0, 12_000.0])
    func bassBoostLeavesMidsAndHighsAlone(frequency: Double) throws {
        // The old automatic preamp turned everything down by the largest boost (−7.1 dB for Bass Boost).
        #expect(abs(gainDB(try bassBoost(), frequency: frequency, amplitude: 0.25)) < 0.15)
    }

    @Test func quietBassGetsTheFullBoost() throws {
        // +6 dB at 32 Hz plus the neighbouring bands: about +7 dB at 40 Hz, nowhere near clipping at this level.
        let eq = try bassBoost()
        let expected = eq.bands.reduce(1.0) { $0 * $1.coefficients(sampleRate: sampleRate).magnitude(at: 40, sampleRate: sampleRate) }
        #expect(abs(gainDB(eq, frequency: 40, amplitude: 0.1) - Decibels.fromLinear(expected)) < 0.15)
        #expect(gainDB(eq, frequency: 40, amplitude: 0.1) > 6)
    }

    @Test func cutsWorkTheSameWay() throws {
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(try #require(EqualizerPreset.named("Treble Reducer")))
        #expect(abs(gainDB(eq, frequency: 100, amplitude: 0.25)) < 0.15) // lows untouched
        #expect(gainDB(eq, frequency: 16_000, amplitude: 0.25) < -5) // highs cut
    }

    @Test func loudBassIsLimitedNotClipped() throws {
        // A full-scale 40 Hz tone boosted ~7 dB would peak far above 0 dBFS: the limiter holds it at −1 dBFS.
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [try bassBoost()]))
        var left = sine(40, amplitude: 0.85, count: 96_000), right = left
        run(processor, left: &left, right: &right)
        let peak = left[48_000...].map { abs($0) }.max() ?? 0
        #expect(peak <= 0.891 + 1e-4)
        #expect(peak > 0.88) // and it is loud, not turned down further than needed
    }

    @Test func softClipIsTransparentBelowThreshold() {
        #expect(AudioProcessor.softClip(0.5) == 0.5)
        #expect(AudioProcessor.softClip(-0.8) == -0.8)
        #expect(AudioProcessor.softClip(0.95) < 0.95) // above threshold: compressed
        #expect(AudioProcessor.softClip(10) <= 1)
        #expect(AudioProcessor.softClip(-10) >= -1)
    }
}

@Suite struct BandAnalyzerTests {
    let sampleRate = 48_000.0

    func sine(_ frequency: Double, amplitude: Float, count: Int = 48_000) -> [Float] {
        (0..<count).map { amplitude * Float(sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
    }

    func run(_ processor: AudioProcessor, _ samples: [Float]) {
        var left = samples, right = samples
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var offset = 0
                while offset < l.count {
                    let count = min(512, l.count - offset)
                    processor.process(left: l.baseAddress! + offset, right: r.baseAddress! + offset, frameCount: count)
                    offset += count
                }
            }
        }
    }

    @Test func bandPassPeaksAtCentreAtUnity() {
        let c = BiquadCoefficients.bandPass(frequency: 1_000, q: 1.41, sampleRate: sampleRate)
        #expect(abs(c.magnitude(at: 1_000, sampleRate: sampleRate) - 1) < 1e-9)
        #expect(c.magnitude(at: 4_000, sampleRate: sampleRate) < 0.35) // two octaves away: < -9 dB
    }

    @Test func toneLightsUpItsOwnBand() {
        let processor = AudioProcessor(sampleRate: sampleRate)
        processor.setAnalyzerBands([250, 1_000, 4_000])
        run(processor, sine(1_000, amplitude: 0.5))
        let spectrum = processor.consumeSpectrum()
        #expect(spectrum.output.count == 3)
        #expect(abs(spectrum.output[1] - 0.5) < 0.03)
        #expect(spectrum.output[0] < 0.2 && spectrum.output[2] < 0.2)
        #expect(processor.consumeSpectrum().output == [0, 0, 0]) // consumed
    }

    @Test func outputBandsShowTheEqualizerBoost() {
        var eq = EqualizerSettings(isEnabled: true, isAutoPreampEnabled: false)
        eq.setGain(6, forBand: 5) // +6 dB at 1 kHz
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [eq]))
        processor.setAnalyzerBands(EqualizerSettings.graphicFrequencies)
        run(processor, sine(1_000, amplitude: 0.2))
        let spectrum = processor.consumeSpectrum()
        let gain = Decibels.fromLinear(Double(spectrum.output[5] / spectrum.input[5]))
        #expect(abs(gain - 6) < 0.5)
    }

    @Test func analyzerOffByDefaultAndCanBeSwitchedOff() {
        let processor = AudioProcessor(sampleRate: sampleRate)
        run(processor, sine(1_000, amplitude: 0.5, count: 4_800))
        #expect(processor.consumeSpectrum().output.isEmpty)
        processor.setAnalyzerBands([1_000])
        run(processor, sine(1_000, amplitude: 0.5, count: 4_800))
        #expect(processor.consumeSpectrum().output.count == 1)
        processor.setAnalyzerBands([])
        run(processor, sine(1_000, amplitude: 0.5, count: 4_800))
        #expect(processor.consumeSpectrum().output.isEmpty)
    }

    func runStereo(_ processor: AudioProcessor, left: [Float], right: [Float]) {
        var left = left, right = right
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                var offset = 0
                while offset < l.count {
                    let count = min(512, l.count - offset)
                    processor.process(left: l.baseAddress! + offset, right: r.baseAddress! + offset, frameCount: count)
                    offset += count
                }
            }
        }
    }

    @Test func channelsAreMeasuredSeparately() {
        let processor = AudioProcessor(sampleRate: sampleRate)
        processor.setAnalyzerBands(AudioProcessor.analyzerFrequencies, q: AudioProcessor.analyzerQ)
        // 1 kHz on the left only, 125 Hz on the right only. The tones' onset rings every band once: measure the
        // second second (both tones run whole cycles, so it continues seamlessly).
        runStereo(processor, left: sine(1_000, amplitude: 0.5), right: sine(125, amplitude: 0.25))
        _ = processor.consumeSpectrum()
        runStereo(processor, left: sine(1_000, amplitude: 0.5), right: sine(125, amplitude: 0.25))
        let spectrum = processor.consumeSpectrum()
        let k1 = AudioProcessor.analyzerFrequencies.firstIndex(of: 1_000)!
        let hz125 = AudioProcessor.analyzerFrequencies.firstIndex(of: 125)!
        #expect(spectrum.left.count == 31 && spectrum.right.count == 31)
        #expect(abs(spectrum.left[k1] - 0.5) < 0.03)
        #expect(spectrum.right[k1] < 0.01)
        #expect(abs(spectrum.right[hz125] - 0.25) < 0.02)
        #expect(spectrum.left[hz125] < 0.02) // three octaves away: about −30 dB (a 2nd-order band-pass)
        // A third of an octave away the tone is ≈ −7 dB, an octave away ≈ −16 dB.
        #expect(spectrum.left[k1 + 1] < 0.25 && spectrum.left[k1 + 3] < 0.09)
        #expect(abs(spectrum.peakLeft - 0.5) < 0.01 && abs(spectrum.peakRight - 0.25) < 0.01)
        #expect(abs(spectrum.inputPeakLeft - 0.5) < 0.01)
    }

    @Test func balanceShowsInTheOutputChannels() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(balance: 0.5))
        processor.setAnalyzerBands(AudioProcessor.analyzerFrequencies, q: AudioProcessor.analyzerQ)
        let tone = sine(1_000, amplitude: 0.4)
        runStereo(processor, left: tone, right: tone)
        let spectrum = processor.consumeSpectrum()
        #expect(abs(spectrum.peakLeft - 0.2) < 0.01) // panned right: left at half
        #expect(abs(spectrum.peakRight - 0.4) < 0.01)
        #expect(abs(spectrum.inputPeakLeft - 0.4) < 0.01) // before processing: both full
    }

    @Test func topBandStaysStableAtLowSampleRates() {
        // 20 kHz is above Nyquist at 32 kHz: the band is measured just below it instead of blowing up.
        let processor = AudioProcessor(sampleRate: 32_000)
        processor.setAnalyzerBands(AudioProcessor.analyzerFrequencies, q: AudioProcessor.analyzerQ)
        let tone = (0..<32_000).map { 0.5 * Float(sin(2 * Double.pi * 1_000 * Double($0) / 32_000)) }
        runStereo(processor, left: tone, right: tone)
        let spectrum = processor.consumeSpectrum()
        #expect(spectrum.left.allSatisfy { $0.isFinite && $0 <= 0.6 })
    }

    @Test func spectraMerge() {
        let a = AudioProcessor.Spectrum(input: [0.1, 0.5], left: [0.2, 0.1], right: [0.3, 0], peakLeft: 0.4)
        let b = AudioProcessor.Spectrum(input: [0.2, 0.1], left: [0.1, 0.3], right: [0, 0.2], peakRight: 0.6)
        let merged = a.merged(with: b)
        #expect(merged.input == [0.2, 0.5] && merged.left == [0.2, 0.3] && merged.right == [0.3, 0.2])
        #expect(merged.peakLeft == 0.4 && merged.peakRight == 0.6)
        #expect(AudioProcessor.Spectrum.empty.merged(with: a) == a)
        #expect(a.output == [0.3, 0.1])
    }
}

@Suite struct CombinedBalanceTests {
    func gains(_ balance: Double, _ gain: Double = 1) -> (Double, Double) {
        let parameters = ProcessorParameters(volume: gain, balance: balance)
        return parameters.channelGains
    }

    @Test(arguments: [(-1.0, 0.0), (-0.5, 0.3), (0.4, 0.4), (0.7, -0.2), (-0.3, 0.3), (1.0, -1.0), (0.0, 0.0)])
    func combinedEqualsBothApplied(first: Double, second: Double) {
        let combined = ProcessorParameters.combinedBalance(first, second)
        let a = ProcessorParameters.balanceFactors(first), b = ProcessorParameters.balanceFactors(second)
        let result = gains(combined.balance, combined.gain)
        #expect(abs(result.0 - a.left * b.left) < 1e-12)
        #expect(abs(result.1 - a.right * b.right) < 1e-12)
    }

    @Test func centredIsNeutral() {
        let combined = ProcessorParameters.combinedBalance(0, 0)
        #expect(combined.balance == 0 && combined.gain == 1)
        #expect(ProcessorParameters.combinedBalance(0.25, 0).balance == 0.25)
    }
}
