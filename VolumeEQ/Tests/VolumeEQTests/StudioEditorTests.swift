import AudioDSP
import Foundation
import Testing
@testable import VolumeEQ

@Suite struct SpectrumDisplayTests {
    let frequencies = [100.0, 1_000, 10_000]

    func reading(_ level: Float, peak: Float? = nil) -> AudioProcessor.Spectrum {
        let bands = [Float](repeating: level, count: 3)
        return AudioProcessor.Spectrum(input: bands, left: bands, right: bands,
                                       peakLeft: peak ?? level, peakRight: peak ?? level)
    }

    @Test func jumpsUpThenFallsAtTheReleaseRate() {
        var display = SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading(0.5), elapsed: 0.033)
        #expect(abs(display.left.bands[1] - -6.02) < 0.01)
        display.update(with: reading(0), elapsed: 0.1)
        #expect(abs(display.left.bands[1] - (-6.02 - SpectrumDisplay.release * 0.1)) < 0.01)
        #expect(abs(display.input[1] - (-6.02 - SpectrumDisplay.release * 0.1)) < 0.01)
    }

    @Test func maxTraceHoldsThenFalls() {
        var display = SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading(0.5), elapsed: 0.1)
        for _ in 0..<15 { display.update(with: reading(0), elapsed: 0.1) }
        #expect(abs(display.left.maxTrace[0] - -6.02) < 0.01) // held for 2 s
        for _ in 0..<25 { display.update(with: reading(0), elapsed: 0.1) }
        let fallen = display.left.maxTrace[0]
        #expect(fallen < -6.02 - 15) // falling at 10 dB/s for ≥ 1.5 s
        #expect(fallen >= display.left.bands[0])
    }

    @Test func minTraceFollowsDipsAndHoldsThem() {
        var display = SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading(0.5), elapsed: 0.1)
        display.update(with: reading(0.5), elapsed: 0.1)
        #expect(abs(display.right.minTrace[2] - -6.02) < 0.01)
        // A quiet moment (−26 dB): the level falls 3 dB per 0.1 s and the min trace follows it down...
        for _ in 0..<4 { display.update(with: reading(0.05), elapsed: 0.1) }
        let dip = display.right.bands[2]
        #expect(abs(dip - (-6.02 - 12)) < 0.01)
        #expect(abs(display.right.minTrace[2] - dip) < 0.01)
        // ...and holds the dip when the music comes back.
        for _ in 0..<10 { display.update(with: reading(0.5), elapsed: 0.1) }
        #expect(abs(display.right.minTrace[2] - dip) < 0.01)
        for _ in 0..<30 { display.update(with: reading(0.5), elapsed: 0.1) }
        #expect(display.right.minTrace[2] > dip + 5) // then rises back towards the level
        #expect(display.right.minTrace[2] <= display.right.bands[2])
    }

    @Test func silenceDoesNotPullTheMinTraceDown() {
        var display = SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading(0), elapsed: 0.1)
        #expect(display.left.minTrace[0] == SpectrumDisplay.floor) // nothing audible yet
        display.update(with: reading(0.5), elapsed: 0.1)
        #expect(abs(display.left.minTrace[0] - -6.02) < 0.01) // starts at the first audible reading
        for _ in 0..<50 { display.update(with: reading(0), elapsed: 0.1) } // a pause
        #expect(abs(display.left.minTrace[0] - -6.02) < 0.01)
    }

    @Test func channelStatisticsIgnoreSilenceForTheMinimum() {
        var display = SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading(0, peak: 0), elapsed: 0.033)
        #expect(display.left.minimum == nil) // silence isn't a quietest level
        display.update(with: reading(0.1, peak: 0.1), elapsed: 0.033)
        display.update(with: reading(0.5, peak: 0.5), elapsed: 0.033)
        display.update(with: reading(0, peak: 0), elapsed: 0.033)
        #expect(abs(display.left.minimum! - -20) < 0.01)
        #expect(abs(display.left.maximum! - -6.02) < 0.01)
        #expect(abs(display.left.peakHold - -6.02) < 0.01)

        display.resetStatistics()
        #expect(display.left.maximum == nil && display.left.minimum == nil)
        #expect(display.left.maxTrace == display.left.bands)
    }

    @Test func otherBandCountsAreIgnoredAndLongGapsLimited() {
        var display = SpectrumDisplay(frequencies: frequencies)
        display.update(with: reading(0.5), elapsed: 0.1)
        let before = display
        display.update(with: AudioProcessor.Spectrum(input: [1], left: [1], right: [1]), elapsed: 0.1)
        #expect(display == before)
        display.update(with: reading(0), elapsed: 60) // a stalled timer: at most 0.5 s of fall
        #expect(abs(display.left.bands[0] - (-6.02 - SpectrumDisplay.release * 0.5)) < 0.01)
    }

    @Test func faderMetersReadTheNearestBand() {
        var display = SpectrumDisplay(frequencies: AudioProcessor.analyzerFrequencies)
        var left = [Float](repeating: 0, count: 31)
        left[AudioProcessor.analyzerFrequencies.firstIndex(of: 63)!] = 0.25
        display.update(with: AudioProcessor.Spectrum(input: left, left: left, right: [Float](repeating: 0, count: 31)),
                       elapsed: 0.033)
        let near64 = display.levels(near: 64)!
        #expect(abs(near64.output - -12.04) < 0.01) // the louder channel
        #expect(abs(near64.input - -12.04) < 0.01)
        #expect(display.levels(near: 16_000)!.output == SpectrumDisplay.floor)
    }
}

@Suite struct RotaryKnobTests {
    @Test func angleSpansTwoHundredSeventyDegrees() {
        #expect(RotaryKnob.angle(for: -1, in: -1...1) == -135)
        #expect(RotaryKnob.angle(for: 0, in: -1...1) == 0)
        #expect(RotaryKnob.angle(for: 1, in: -1...1) == 135)
        #expect(RotaryKnob.angle(for: 5, in: -1...1) == 135) // clamped
    }

    @Test func dragUpOrRightTurnsItUp() {
        let half = RotaryKnob.dragSpan / 2
        #expect(RotaryKnob.value(from: 0, translation: CGSize(width: 0, height: -half), in: -1...1) == 1)
        #expect(RotaryKnob.value(from: 0, translation: CGSize(width: half / 2, height: 0), in: -1...1) == 0.5)
        #expect(RotaryKnob.value(from: 0.5, translation: CGSize(width: 0, height: half * 4), in: -1...1) == -1)
    }

    @Test func panLabels() {
        #expect(PanFormat.label(0) == "C")
        #expect(PanFormat.label(0.004) == "C")
        #expect(PanFormat.label(-0.35) == "L 35")
        #expect(PanFormat.label(1) == "R 100")
    }

    @Test func readoutFormat() {
        #expect(OutputStripView.format(nil) == "−∞")
        #expect(OutputStripView.format(SpectrumDisplay.floor) == "−∞")
        #expect(OutputStripView.format(-12.34) == "−12.3")
        #expect(OutputStripView.format(0.4) == "0.4")
    }
}

@Suite struct DeviceBalanceTests {
    @Test func storedBalanceIsReadAndClamped() throws {
        let decoded = try JSONDecoder().decode(OutputDeviceSettings.self, from: Data(#"{"balance": 3}"#.utf8))
        #expect(decoded.balance == 1)
        let old = try JSONDecoder().decode(OutputDeviceSettings.self, from: Data(#"{"softwareVolume": 0.5}"#.utf8))
        #expect(old.balance == 0) // settings saved before the pan knob
        var settings = OutputDeviceSettings()
        settings.balance = -0.4
        #expect(!settings.isDefault)
        let roundTrip = try JSONDecoder().decode(OutputDeviceSettings.self, from: JSONEncoder().encode(settings))
        #expect(roundTrip.balance == -0.4)
    }
}

@Suite struct EditorSubjectTests {
    @Test func outputEditorFollowsTheCurrentOutput() {
        let subject = EditorSubject(.device(uid: "rc505", name: "RC-505mk2"))
        #expect(subject == .currentOutput)
        #expect(subject.target(defaultOutput: ("rc505", "RC-505mk2")) == .device(uid: "rc505", name: "RC-505mk2"))
        // The output changes: the same editor now edits the new device.
        #expect(subject.target(defaultOutput: ("builtin", "MacBook Pro Speakers"))
            == .device(uid: "builtin", name: "MacBook Pro Speakers"))
        #expect(subject.target(defaultOutput: nil) == nil)
    }

    @Test func appEditorStaysWithItsApp() {
        let subject = EditorSubject(.app(bundleID: "com.spotify.client", name: "Spotify"))
        #expect(subject.target(defaultOutput: ("builtin", "Speakers")) == .app(bundleID: "com.spotify.client", name: "Spotify"))
        #expect(subject.target(defaultOutput: nil) == .app(bundleID: "com.spotify.client", name: "Spotify"))
    }

    @MainActor @Test func oneOutputWindowWhateverTheDevice() {
        #expect(EditorSubject(.device(uid: "a", name: "A")).windowID == EditorSubject(.device(uid: "b", name: "B")).windowID)
        #expect(EditorSubject.currentOutput.windowID != EditorSubject.app(bundleID: "x", name: "X").windowID)
        #expect(EditorSubject.currentOutput.windowID.hasPrefix(WindowPresenter.editorPrefix))
        #expect(EditorSubject.app(bundleID: "x", name: "X").windowID.hasPrefix(WindowPresenter.editorPrefix))
    }

    @MainActor @Test func theOldDevicesDisplayIsDropped() {
        let meters = LevelMeters()
        let old = EqualizerTarget.device(uid: "rc505", name: "RC-505mk2")
        let new = EqualizerTarget.device(uid: "builtin", name: "Speakers")
        let reading = AudioProcessor.Spectrum(input: [0.1], left: [0.1], right: [0.1])
        meters.updateSpectrum(old, reading: reading, frequencies: [1_000], elapsed: 0.03)
        meters.updateSpectrum(new, reading: reading, frequencies: [1_000], elapsed: 0.03)
        meters.retainSpectra([new])
        #expect(meters.spectra[old] == nil)
        #expect(meters.spectra[new] != nil)
    }
}
