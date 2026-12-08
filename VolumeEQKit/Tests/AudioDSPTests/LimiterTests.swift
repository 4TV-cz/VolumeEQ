import Foundation
import Testing
@testable import AudioDSP

/// The stereo-linked peak limiter (volume above 100 %, EQ boosts).
@Suite struct LimiterTests {
    let sampleRate = 48_000.0
    let ceiling = 0.891 // −1 dBFS: `AudioProcessor.limiterCeiling`

    func sine(_ frequency: Double, amplitude: Double, count: Int) -> [Float] {
        (0..<count).map { Float(amplitude * sin(2 * Double.pi * frequency * Double($0) / sampleRate)) }
    }

    func run(_ processor: AudioProcessor, left: inout [Float], right: inout [Float]) {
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

    /// Output ÷ input for every sample of `range` where the input is not tiny: one value means one clean gain.
    func gains(_ output: [Float], _ input: [Float], _ range: Range<Int>) -> [Double] {
        range.filter { abs(input[$0]) > 0.05 }.map { Double(output[$0]) / Double(input[$0]) }
    }

    @Test(arguments: [40.0, 200.0, 1_000.0])
    func boostedToneGetsOneCleanGain(frequency: Double) {
        // 0.8 at 200 % would peak at 1.6. The old per-sample tanh flattened every peak; now the whole wave is turned
        // down to the ceiling with one gain, so its shape (no distortion) is kept.
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(volume: 2))
        let input = sine(frequency, amplitude: 0.8, count: 48_000)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        let steady = gains(left, input, 24_000..<48_000)
        let spread = (steady.max() ?? 0) - (steady.min() ?? 0)
        #expect(spread < 1e-3)
        let peak = left[24_000...].map { abs(Double($0)) }.max() ?? 0
        #expect(peak <= ceiling + 1e-6)
        #expect(peak > ceiling - 0.01)
    }

    @Test func bothChannelsGetTheSameGain() {
        // A loud left and a quiet right channel: limiting only the left would pull the image to the right.
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(volume: 2))
        let inLeft = sine(1_000, amplitude: 0.8, count: 24_000)
        let inRight = sine(1_000, amplitude: 0.1, count: 24_000)
        var left = inLeft, right = inRight
        run(processor, left: &left, right: &right)
        func meanGain(_ output: [Float], _ input: [Float]) -> Double {
            let values = (12_000..<24_000).filter { abs(input[$0]) > 0.02 }.map { Double(output[$0]) / Double(input[$0]) }
            return values.reduce(0, +) / Double(values.count)
        }
        let leftGain = meanGain(left, inLeft), rightGain = meanGain(right, inRight)
        #expect(abs(leftGain - rightGain) < 1e-3)
        #expect(rightGain < 1.2) // was 2 (untouched) before
    }

    @Test func quietSignalIsUntouched() {
        // 0.4 at 200 % = 0.8, under the ceiling: exactly twice the input.
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(volume: 2))
        let input = sine(440, amplitude: 0.4, count: 12_000)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        let error = zip(left, input).map { abs(Double($0) - 2 * Double($1)) }.max() ?? 1
        #expect(error < 1e-6)
    }

    @Test func gainRecoversAfterALoudPassage() {
        let processor = AudioProcessor(sampleRate: sampleRate, parameters: ProcessorParameters(volume: 2))
        let input = sine(1_000, amplitude: 0.8, count: 12_000) + sine(1_000, amplitude: 0.1, count: 144_000)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        // Hold 25 ms + release 0.5 s: still turned down shortly after (a dip, not pumping)...
        let soon = gains(left, input, 14_400..<16_800)
        #expect(soon.allSatisfy { $0 < 1.8 })
        // ...and fully recovered a few seconds later.
        let late = gains(left, input, 144_000..<156_000)
        #expect(late.allSatisfy { abs($0 - 2) < 0.01 })
    }

    @Test func limiterOffPassesTheBoostThrough() {
        let processor = AudioProcessor(
            sampleRate: sampleRate, parameters: ProcessorParameters(volume: 2, limiterEnabled: false)
        )
        let input = sine(1_000, amplitude: 0.8, count: 4_800)
        var left = input, right = input
        run(processor, left: &left, right: &right)
        #expect((left.map { abs($0) }.max() ?? 0) > 1.5)
    }
}
