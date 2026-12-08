import Foundation
import Testing
@testable import AudioDSP

/// Parameter changes while audio runs must not click: no filter-state resets, no gain steps.
@Suite struct GlitchFreeUpdateTests {
    let sampleRate = 48_000.0
    let blockSize = 512

    /// A continuous sine rendered block by block, with `change` applied to the processor before block `at`.
    /// Returns the output and the largest sample-to-sample step in the blocks around the change.
    func render(
        _ processor: AudioProcessor,
        frequency: Double,
        amplitude: Float = 0.25,
        blocks: Int = 40,
        changeAt: Int = 20,
        change: (AudioProcessor) -> Void
    ) -> (output: [Float], maxStepAroundChange: Float, maxStepBefore: Float) {
        var output: [Float] = []
        var left = [Float](repeating: 0, count: blockSize)
        var right = left
        for block in 0..<blocks {
            if block == changeAt { change(processor) }
            for i in 0..<blockSize {
                let n = Double(block * blockSize + i)
                left[i] = amplitude * Float(sin(2 * .pi * frequency * n / sampleRate))
                right[i] = left[i]
            }
            left.withUnsafeMutableBufferPointer { l in
                right.withUnsafeMutableBufferPointer { r in
                    processor.process(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockSize)
                }
            }
            output += left
        }
        func maxStep(_ range: Range<Int>) -> Float {
            range.dropFirst().map { abs(output[$0] - output[$0 - 1]) }.max() ?? 0
        }
        let around = maxStep((changeAt - 1) * blockSize..<(changeAt + 2) * blockSize)
        let before = maxStep((changeAt - 4) * blockSize..<(changeAt - 1) * blockSize)
        return (output, around, before)
    }

    func bassBoost(extraBandGain: Double = 0) -> EqualizerSettings {
        var eq = EqualizerSettings(isEnabled: true, isAutoPreampEnabled: false)
        eq.setGain(9, forBand: 0) // 32 Hz
        eq.setGain(extraBandGain, forBand: 5) // 1 kHz
        return eq
    }

    @Test func bandCrossingZeroDoesNotResetFilters() {
        // Before the fix a band going 0 → 0.1 dB changed the number of filters and cleared all filter memory:
        // a 0.275 jump at the block boundary on a 40 Hz tone through a +9 dB bass band.
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [bassBoost()]))
        let result = render(processor, frequency: 40) {
            $0.update(ProcessorParameters(equalizers: [bassBoost(extraBandGain: 0.1)]))
        }
        #expect(result.maxStepAroundChange < result.maxStepBefore * 1.1)
    }

    @Test func switchingTheEqualizerOnCrossfades() {
        // Switching on an equalizer with a −9 dB manual preamp and a +9 dB bass band: on a 1 kHz tone only the
        // preamp is heard, and the old code applied it in one step.
        var eq = EqualizerSettings(isEnabled: true, preamp: -9, isAutoPreampEnabled: false)
        eq.setGain(9, forBand: 0)
        let processor = AudioProcessor(sampleRate: sampleRate)
        let result = render(processor, frequency: 1_000) {
            $0.update(ProcessorParameters(equalizers: [eq]))
        }
        #expect(result.maxStepAroundChange < result.maxStepBefore * 1.1)
        let settledPeak = result.output.suffix(blockSize).map { abs($0) }.max() ?? 0
        #expect(abs(Decibels.fromLinear(Double(settledPeak / 0.25)) + 9) < 1) // the preamp did arrive
    }

    @Test func switchingTheEqualizerOffCrossfades() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [bassBoost()]))
        let result = render(processor, frequency: 40) { $0.update(.neutral) }
        #expect(result.maxStepAroundChange < 0.02)
    }

    @Test func preampChangeIsSmoothed() {
        // The preamp (manual here; auto preamp moves the same way on every band drag) must ramp like the volume
        // does. Before the fix a 6 dB change halved the signal from one sample to the next.
        func eq(preamp: Double) -> EqualizerSettings {
            var eq = EqualizerSettings(isEnabled: true, preamp: preamp, isAutoPreampEnabled: false)
            eq.setGain(3, forBand: 5)
            return eq
        }
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [eq(preamp: 0)]))
        let result = render(processor, frequency: 200) { $0.update(ProcessorParameters(equalizers: [eq(preamp: -6)])) }
        #expect(result.maxStepAroundChange < result.maxStepBefore * 1.1)
        // ... and it does settle 6 dB lower.
        let before = result.output[(18 * blockSize)..<(20 * blockSize)].map { abs($0) }.max() ?? 0
        let after = result.output.suffix(2 * blockSize).map { abs($0) }.max() ?? 0
        let change = Decibels.fromLinear(Double(after / before))
        #expect(abs(change + 6) < 0.3)
    }

    @Test func nonFiniteInputDoesNotPoisonTheFilters() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(equalizers: [bassBoost()]))
        var left = [Float](repeating: 0.1, count: blockSize)
        left[10] = .nan
        var right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                processor.process(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockSize)
            }
        }
        // The next block is clean again.
        left = [Float](repeating: 0.1, count: blockSize)
        right = left
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                processor.process(left: l.baseAddress!, right: r.baseAddress!, frameCount: blockSize)
            }
        }
        let allFinite = left.allSatisfy { $0.isFinite }
        #expect(allFinite)
    }

    @Test func applyingAPresetTurnsAutomaticHeadroomBackOn() throws {
        var eq = EqualizerSettings(isEnabled: true, preamp: -2, isAutoPreampEnabled: false)
        eq.apply(try #require(EqualizerPreset.named("Bass Boost")))
        #expect(eq.isAutoPreampEnabled)
        #expect(eq.effectivePreamp == 0)
        #expect(eq.preamp == 0) // no manual value left over either
    }

    @Test func headroomFindsNarrowPeaks() {
        // A +6 dB peak at Q 8 falls between the analysis grid points; the band centre must be checked too.
        let eq = EqualizerSettings(isEnabled: true, bands: [EqualizerBand(frequency: 1_234, gain: 6, q: 8)])
        #expect(abs(eq.maxBandBoost() - 6) < 0.05)
    }
}
