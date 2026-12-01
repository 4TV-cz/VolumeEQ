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

        // With automatic headroom the same band is offset by the preamp: unity at the peak.
        eq.isAutoPreampEnabled = true
        processor.update(ProcessorParameters(equalizers: [eq]))
        var autoLeft = input, autoRight = input
        run(processor, left: &autoLeft, right: &autoRight)
        let autoRatio = rms(autoLeft[24_000...]) / rms(input[24_000...])
        #expect(abs(Decibels.fromLinear(autoRatio)) < 0.2)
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

    @Test func autoPreampKeepsBassBoostOutOfTheLimiter() throws {
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(try #require(EqualizerPreset.named("Bass Boost")))
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [eq]))
        var left = sine(40, amplitude: 0.85, count: 96_000), right = left
        run(processor, left: &left, right: &right)
        let peak = left[48_000...].map(abs).max() ?? 0
        #expect(peak < 0.891) // below the soft-clip threshold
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
}
