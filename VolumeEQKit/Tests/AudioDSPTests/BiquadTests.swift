import Testing
@testable import AudioDSP

@Suite struct BiquadTests {
    let sampleRate = 48_000.0

    func db(_ c: BiquadCoefficients, at frequency: Double) -> Double {
        Decibels.fromLinear(c.magnitude(at: frequency, sampleRate: sampleRate))
    }

    @Test func zeroGainPeakingIsTransparent() {
        let c = BiquadCoefficients(type: .peaking, frequency: 1_000, q: 1.41, gain: 0, sampleRate: sampleRate)
        for frequency in [30.0, 1_000, 10_000, 20_000] {
            #expect(abs(db(c, at: frequency)) < 1e-9)
        }
    }

    @Test(arguments: [-12.0, -6, 3, 9, 12])
    func peakingReachesGainAtCentre(gain: Double) {
        let c = BiquadCoefficients(type: .peaking, frequency: 1_000, q: 1.41, gain: gain, sampleRate: sampleRate)
        #expect(abs(db(c, at: 1_000) - gain) < 0.01)
        #expect(abs(db(c, at: 20)) < 0.5) // far away from the band, close to 0 dB
    }

    @Test func lowShelfReachesGainAtLowFrequencies() {
        let c = BiquadCoefficients(type: .lowShelf, frequency: 100, q: 0.707, gain: 6, sampleRate: sampleRate)
        #expect(abs(db(c, at: 5) - 6) < 0.1)
        #expect(abs(db(c, at: 10_000)) < 0.1)
    }

    @Test func highShelfReachesGainAtHighFrequencies() {
        let c = BiquadCoefficients(type: .highShelf, frequency: 4_000, q: 0.707, gain: -6, sampleRate: sampleRate)
        #expect(abs(db(c, at: 20_000) + 6) < 0.2)
        #expect(abs(db(c, at: 50)) < 0.1)
    }

    @Test func butterworthLowPassIsMinus3dBAtCutoff() {
        let c = BiquadCoefficients(type: .lowPass, frequency: 2_000, q: 1 / 2.0.squareRoot(), gain: 0, sampleRate: sampleRate)
        #expect(abs(db(c, at: 2_000) + 3.01) < 0.05)
        #expect(abs(db(c, at: 20)) < 0.01)
    }

    @Test func frequencyAboveNyquistIsClamped() {
        let c = BiquadCoefficients(type: .peaking, frequency: 30_000, q: 1.41, gain: 6, sampleRate: sampleRate)
        for value in [c.b0, c.b1, c.b2, c.a1, c.a2] {
            #expect(value.isFinite)
        }
    }

    @Test func stateProcessesImpulseResponse() {
        var state = BiquadState()
        let c = BiquadCoefficients.passthrough
        #expect(state.process(1, c) == 1)
        #expect(state.process(0, c) == 0)
    }
}
