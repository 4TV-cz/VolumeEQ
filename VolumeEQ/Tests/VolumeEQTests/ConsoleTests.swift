import AudioDSP
import AudioTaps
import Foundation
import Testing
@testable import VolumeEQ

/// The menu bar panel's mixer console.
@Suite struct ConsoleTests {
    // MARK: Fader law

    @Test func appFadersFollowAConsoleScale() {
        #expect(FaderLaw.gain(at: 0) == 0)
        #expect(abs(FaderLaw.gain(at: FaderLaw.unityPosition) - 1) < 1e-12) // 0 dB at three quarters
        #expect(abs(FaderLaw.gain(at: 1) - 2) < 1e-9) // +6 dB at the top
        #expect(FaderLaw.gain(at: 1.5) <= 2 && FaderLaw.gain(at: -1) == 0)
        // Halfway up is already quiet, not −6 dB as on a linear slider.
        #expect(abs(20 * log10(FaderLaw.gain(at: 0.5)) - -8.48) < 0.01)
    }

    @Test(arguments: [0, 0.01, 0.25, 0.5, 1, 1.4, 2])
    func positionAndGainAreInverse(gain: Double) {
        #expect(abs(FaderLaw.gain(at: FaderLaw.position(for: gain)) - gain) < 1e-9)
    }

    @Test func decibelLabels() {
        #expect(FaderLaw.decibels(1) == "0.0")
        #expect(FaderLaw.decibels(0.998) == "0.0") // never "−0.0"
        #expect(FaderLaw.decibels(2) == "+6.0")
        #expect(FaderLaw.decibels(0.5) == "−6.0")
        #expect(FaderLaw.decibels(0) == "−∞")
    }

    @Test func scalesRunDownTheFader() {
        for ticks in [FaderLaw.gainTicks, FaderLaw.percentTicks] {
            #expect(ticks.map(\.position) == ticks.map(\.position).sorted(by: >))
            #expect(abs((ticks.first?.position ?? 0) - 1) < 0.01 && ticks.last?.position == 0)
        }
        #expect(FaderLaw.gainTicks.first { $0.isMain }?.position == FaderLaw.unityPosition)
    }

    // MARK: Equalizer faders

    @Test func equalizerFadersAreEvenlySpacedInDecibels() {
        let range = EqualizerSettings.gainRange
        #expect(FaderLaw.position(decibels: 0, in: range) == 0.5)
        #expect(FaderLaw.position(decibels: 6, in: range) == 0.75)
        #expect(FaderLaw.position(decibels: 20, in: range) == 1) // an imported curve can be outside
        #expect(FaderLaw.decibels(at: 0.5, in: range) == 0)
        #expect(FaderLaw.decibels(at: 0.51, in: range) == 0) // steps of 0.5 dB
        #expect(FaderLaw.decibels(at: 0.52, in: range) == 0.5)
        #expect(FaderLaw.decibels(at: 2, in: range) == 12 && FaderLaw.decibels(at: -1, in: range) == -12)
        for gain in stride(from: -12.0, through: 12, by: 0.5) {
            #expect(FaderLaw.decibels(at: FaderLaw.position(decibels: gain, in: range), in: range) == gain)
        }
    }

    @Test func equalizerScalesAreNumberedEverySixDecibels() {
        let band = FaderLaw.equalizerTicks(in: EqualizerSettings.gainRange)
        #expect(band.map(\.label) == ["12", "", "6", "", "0", "", "6", "", "12"])
        #expect(band.first { $0.isMain }?.position == 0.5)
        let preamp = FaderLaw.equalizerTicks(in: EqualizerSettings.preampRange)
        #expect(preamp.map(\.label).filter { !$0.isEmpty } == ["12", "6", "0", "6", "12", "18", "24"])
        #expect(preamp.last?.position == 0)
    }

    @Test func equalizerLabels() {
        #expect(FaderLaw.label(decibels: 0) == "0.0")
        #expect(FaderLaw.label(decibels: 3.5) == "+3.5")
        #expect(FaderLaw.label(decibels: -12) == "−12.0")
    }

    // MARK: Fader drag

    @Test func theCapStaysInsideTheFader() {
        #expect(ConsoleFader.y(for: 1, height: 200) == ConsoleFader.capHeight / 2)
        #expect(ConsoleFader.y(for: 0, height: 200) == 200 - ConsoleFader.capHeight / 2)
    }

    @Test func aDragMovesTheCapWithThePointer() {
        let travel = 200 - ConsoleFader.capHeight
        #expect(ConsoleFader.position(from: 0.5, translation: 0, height: 200) == 0.5) // touching it changes nothing
        #expect(abs(ConsoleFader.position(from: 0.5, translation: -travel / 4, height: 200) - 0.75) < 1e-9) // up = louder
        #expect(ConsoleFader.position(from: 0.5, translation: 1_000, height: 200) == 0)
        #expect(ConsoleFader.position(from: 0.5, translation: -1_000, height: 200) == 1)
    }

    // MARK: Order of the app strips while the panel is open

    func apps(_ ids: String...) -> [AudioApp] { ids.map { AudioApp(bundleID: $0, name: $0, pid: 1, processes: []) } }

    @Test func stripsKeepTheirPlacesWhileThePanelIsOpen() {
        let shown = apps("chrome", "iterm", "spotify")
        // Chrome stopped a while ago and Music started: nothing moves, Music goes to the end.
        let next = MixerModel.keepingPlaces(of: shown, adding: apps("iterm", "music", "spotify"),
                                            running: apps("chrome", "iterm", "music", "spotify"))
        #expect(next.map(\.bundleID) == ["chrome", "iterm", "spotify", "music"])
    }

    @Test func anAppThatQuitGoesAway() {
        let next = MixerModel.keepingPlaces(of: apps("chrome", "iterm"), adding: apps("iterm"), running: apps("iterm"))
        #expect(next.map(\.bundleID) == ["iterm"])
    }

    // MARK: Width

    @Test func appStripsTakeTheRoomTheyNeedUpToALimit() {
        #expect(ConsoleMetrics.appsWidth(count: 1) == ConsoleMetrics.appWidth)
        #expect(ConsoleMetrics.appsWidth(count: 2) == 2 * ConsoleMetrics.appWidth + ConsoleMetrics.stripSpacing)
        #expect(ConsoleMetrics.appsWidth(count: 0) == ConsoleMetrics.emptyAppsWidth)
        #expect(ConsoleMetrics.appsLimit(available: 2_000) == ConsoleMetrics.maxAppsWidth)
    }

    /// The devices on the right stay on screen; the app strips scroll.
    @Test func narrowScreensShowFewerAppStrips() {
        let limit = ConsoleMetrics.appsLimit(available: 600)
        #expect(limit + ConsoleMetrics.fixedWidth == 600)
        #expect(ConsoleMetrics.appsLimit(available: 100) == ConsoleMetrics.appWidth)
    }
}
