import AudioDSP
import Foundation
import Testing
@testable import VolumeEQ

/// `SettingsStore` on a throwaway `UserDefaults` suite (deleted after each test).
@MainActor
@Suite final class SettingsStoreTests {
    let suiteName = "VolumeEQTests.\(UUID().uuidString)"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
    }

    deinit {
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(suiteName).plist")
        try? FileManager.default.removeItem(at: plist)
    }

    func makeStore() -> SettingsStore { SettingsStore(defaults: defaults, legacyDomain: nil) }

    func storeJSON(_ json: String, key: String) {
        defaults.set(Data(json.utf8), forKey: key)
    }

    func backups(of key: String) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("\(key).unreadable.") }
    }

    @Test func hiddenDevicesAreSavedPerDirection() {
        let store = makeStore()
        #expect(store.hiddenOutputDevices.isEmpty && store.hiddenInputDevices.isEmpty)
        store.hiddenOutputDevices = ["MSLoopbackDriverDevice_UID"]
        store.hiddenInputDevices = ["MSLoopbackDriverDevice_UID", "jp_co_roland_RDUSB027ADev_Device:00113100"]

        let reloaded = makeStore()
        #expect(reloaded.hiddenOutputDevices == ["MSLoopbackDriverDevice_UID"])
        #expect(reloaded.hiddenInputDevices == ["MSLoopbackDriverDevice_UID", "jp_co_roland_RDUSB027ADev_Device:00113100"])
    }

    @Test func roundTrip() {
        let store = makeStore()
        var settings = AppAudioSettings()
        settings.volume = 0.4
        settings.balance = -0.3
        settings.equalizer.isEnabled = true
        settings.equalizer.setGain(4, forBand: 2)
        store.appSettings = ["com.example.player": settings]
        store.customPresets = [CustomPreset(name: "Mine", equalizer: settings.equalizer)]
        #expect(store.appSettings["com.example.player"] == settings) // pending, not yet written
        store.flush()

        let reopened = makeStore()
        #expect(reopened.appSettings == ["com.example.player": settings])
        #expect(reopened.customPresets.map(\.name) == ["Mine"])
    }

    @Test func nothingIsWrittenBeforeFlush() {
        let store = makeStore()
        store.appSettings = ["a": AppAudioSettings()]
        #expect(defaults.data(forKey: "appSettings") == nil)
        store.flush()
        #expect(defaults.data(forKey: "appSettings") != nil)
    }

    @Test func oldPayloadsWithMissingKeysStillLoad() {
        storeJSON(#"{"com.example.old": {"volume": 0.5}}"#, key: "appSettings")
        let settings = makeStore().appSettings["com.example.old"]
        #expect(settings?.volume == 0.5)
        #expect(settings?.equalizer == EqualizerSettings())
    }

    @Test func oneUnreadableEntryDoesNotWipeTheOthers() throws {
        let json = #"""
        {
          "com.example.good": {"volume": 0.5},
          "com.example.bad": {"volume": "loud"},
          "com.example.newer": {"equalizer": {"bands": [{"type": "fromTheFuture", "frequency": 100, "gain": 1, "q": 1}]}}
        }
        """#
        storeJSON(json, key: "appSettings")
        let settings = makeStore().appSettings
        #expect(settings.keys.sorted() == ["com.example.good"])
        // The original is kept, and the readable part is written back at once (no new backup next launch).
        let backup = try #require(backups(of: "appSettings").first)
        #expect(defaults.data(forKey: backup) == Data(json.utf8))
        _ = makeStore().appSettings
        #expect(backups(of: "appSettings").count == 1)
    }

    @Test func unreadableListKeepsTheReadablePresets() {
        storeJSON(#"[{"name": "Fine", "equalizer": {}}, {"name": 42}]"#, key: "customPresets")
        #expect(makeStore().customPresets.map(\.name) == ["Fine"])
        #expect(backups(of: "customPresets").count == 1)
    }

    @Test func garbageIsSetAsideNotOverwrittenSilently() {
        storeJSON("not json", key: "deviceSettings")
        #expect(makeStore().deviceSettings.isEmpty)
        #expect(backups(of: "deviceSettings").count == 1)
    }

    @Test func outOfRangeValuesAreClamped() {
        storeJSON(#"{"a": {"volume": 9, "balance": -3}, "b": {"volume": -1, "balance": 0.2}}"#, key: "appSettings")
        storeJSON(#"{"hdmi": {"softwareVolume": 1.7}}"#, key: "deviceSettings")
        let store = makeStore()
        #expect(store.appSettings["a"]?.volume == AppAudioSettings.volumeRange.upperBound)
        #expect(store.appSettings["a"]?.balance == -1)
        #expect(store.appSettings["b"]?.volume == 0)
        #expect(store.deviceSettings["hdmi"]?.softwareVolume == 1)
    }

    @Test func legacyEqualizerStaysUntilRemoved() throws {
        var eq = EqualizerSettings(isEnabled: true)
        eq.setGain(3, forBand: 0)
        defaults.set(try JSONEncoder().encode(eq), forKey: "systemEqualizer")
        let store = makeStore()
        #expect(store.legacySystemEqualizer == eq)
        #expect(store.legacySystemEqualizer == eq) // reading doesn't delete it
        store.removeLegacySystemEqualizer()
        #expect(store.legacySystemEqualizer == nil)
    }
}
