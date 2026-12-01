import Foundation
import Testing
@testable import AudioDSP

@Suite struct EqualizerTests {
    @Test func defaultLayoutIsTenBandGraphic() {
        let eq = EqualizerSettings()
        #expect(eq.bands.map(\.frequency) == EqualizerSettings.graphicFrequencies)
        #expect(eq.bands.allSatisfy { $0.type == .peaking && $0.gain == 0 })
    }

    @Test func flatOrDisabledEqualizerIsInactive() {
        #expect(!EqualizerSettings(isEnabled: true).isActive)
        var eq = EqualizerSettings(isEnabled: false)
        eq.setGain(6, forBand: 3)
        #expect(!eq.isActive)
        eq.isEnabled = true
        #expect(eq.isActive)
    }

    @Test func builtInPresetsAreWellFormed() {
        #expect(EqualizerPreset.builtIn.count >= 10)
        #expect(Set(EqualizerPreset.builtIn.map(\.name)).count == EqualizerPreset.builtIn.count)
        for preset in EqualizerPreset.builtIn {
            #expect(preset.gains.count == EqualizerSettings.graphicFrequencies.count, "\(preset.name)")
            #expect(preset.gains.allSatisfy { EqualizerSettings.gainRange.contains($0) }, "\(preset.name)")
        }
    }

    @Test func applyingPresetCopiesGainsAndName() throws {
        let preset = try #require(EqualizerPreset.named("bass boost"))
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(preset)
        #expect(eq.bands.map(\.gain) == preset.gains)
        #expect(eq.preamp == preset.preamp)
        #expect(eq.presetName == "Bass Boost")
        eq.setGain(1, forBand: 9)
        #expect(eq.presetName == nil)
    }

    @Test func gainsAreClamped() {
        var eq = EqualizerSettings()
        eq.setGain(40, forBand: 0)
        eq.setPreamp(-100)
        #expect(eq.bands[0].gain == EqualizerSettings.gainRange.upperBound)
        #expect(eq.preamp == EqualizerSettings.preampRange.lowerBound)
    }

    @Test func responseIncludesPreampAndBands() {
        var eq = EqualizerSettings(isEnabled: true, preamp: -6, isAutoPreampEnabled: false)
        #expect(abs(eq.responseDB(at: 1_000) + 6) < 0.001)
        eq.setGain(6, forBand: 5) // 1 kHz
        #expect(abs(eq.responseDB(at: 1_000)) < 0.1)
    }

    @Test func settingsRoundTripThroughJSON() throws {
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(try #require(EqualizerPreset.named("Vocal Booster")))
        let data = try JSONEncoder().encode(eq)
        #expect(try JSONDecoder().decode(EqualizerSettings.self, from: data) == eq)
    }
}

@Suite struct HeadroomTests {
    @Test func autoPreampCancelsLargestBoost() throws {
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(try #require(EqualizerPreset.named("Bass Boost")))
        #expect(eq.isAutoPreampEnabled)
        let boost = eq.maxBandBoost()
        #expect(boost > 6)
        #expect(abs(eq.effectivePreamp + boost) < 1e-9)
        let curve = eq.responseDB(at: (0...200).map { 20 * pow(1_000, Double($0) / 200) })
        #expect(curve.max()! < 0.05) // never boosts above unity
    }

    @Test func cutsOnlyCurveNeedsNoPreamp() throws {
        var eq = EqualizerSettings(isEnabled: true)
        eq.apply(try #require(EqualizerPreset.named("Bass Reducer")))
        #expect(eq.maxBandBoost() == 0)
        #expect(eq.effectivePreamp == 0)
    }

    @Test func manualPreampSwitchesAutoOff() {
        var eq = EqualizerSettings(isEnabled: true)
        eq.setPreamp(-3)
        #expect(!eq.isAutoPreampEnabled)
        #expect(eq.effectivePreamp == -3)
        #expect(eq.isActive) // a manual preamp alone changes the sound
    }

    @Test func settingsSavedBeforeAutoPreampDecodeWithAutoOn() throws {
        let legacy = #"{"isEnabled":true,"preamp":-4,"bands":[{"type":"peaking","frequency":1000,"gain":6,"q":1.41}],"presetName":"X"}"#
        let eq = try JSONDecoder().decode(EqualizerSettings.self, from: Data(legacy.utf8))
        #expect(eq.isAutoPreampEnabled)
        #expect(eq.bands.count == 1)
        #expect(eq.presetName == "X")
    }

    @Test func graphicLayoutIsRecognised() throws {
        #expect(EqualizerSettings().isGraphic)
        let imported = try AutoEqImport.parse("Filter 1: ON PK Fc 100 Hz Gain 2 dB Q 1")
        #expect(!imported.isGraphic)
    }
}

@Suite struct AutoEqImportTests {
    let sample = """
    Preamp: -6.2 dB
    Filter 1: ON LSC Fc 105 Hz Gain 5.5 dB Q 0.70
    Filter 2: ON PK Fc 2600 Hz Gain -3.1 dB Q 1.41
    Filter 3: OFF PK Fc 5000 Hz Gain 9.0 dB Q 2.00
    Filter 4: ON HSC Fc 10000 Hz Gain -2.0 dB Q 0.70
    """

    @Test func parsesPreampAndEnabledFilters() throws {
        let eq = try AutoEqImport.parse(sample, name: "HD 650")
        #expect(eq.isEnabled)
        #expect(!eq.isAutoPreampEnabled)
        #expect(eq.preamp == -6.2)
        #expect(eq.presetName == "HD 650")
        #expect(eq.bands.map(\.type) == [.lowShelf, .peaking, .highShelf]) // OFF filter skipped
        #expect(eq.bands[1] == EqualizerBand(type: .peaking, frequency: 2_600, gain: -3.1, q: 1.41))
    }

    @Test func rejectsFilesWithoutFilters() {
        #expect(throws: AutoEqImport.ParseError.noFilters) {
            try AutoEqImport.parse("Preamp: -3 dB\n# nothing else")
        }
    }

    @Test func rejectsUnknownFilterTypes() {
        #expect(throws: AutoEqImport.ParseError.unsupportedFilter(number: 1, type: "BP")) {
            try AutoEqImport.parse("Filter 1: ON BP Fc 100 Hz Q 1")
        }
    }
}
