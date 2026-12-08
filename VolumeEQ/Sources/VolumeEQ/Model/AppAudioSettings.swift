import AudioDSP
import Foundation
import os

/// What the user configured for one application (keyed by bundle ID, persisted across launches).
struct AppAudioSettings: Codable, Equatable, Sendable {
    /// Linear gain, 0…2 in the UI (100 % = unchanged).
    var volume: Double = 1
    var isMuted = false
    var balance: Double = 0
    /// nil = follow the system default output.
    var outputDeviceUID: String?
    var equalizer = EqualizerSettings()

    static let volumeRange: ClosedRange<Double> = 0...2

    init() {}

    // Tolerates settings saved by older versions (missing keys fall back to defaults).
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volume = try container.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        balance = try container.decodeIfPresent(Double.self, forKey: .balance) ?? 0
        outputDeviceUID = try container.decodeIfPresent(String.self, forKey: .outputDeviceUID)
        equalizer = try container.decodeIfPresent(EqualizerSettings.self, forKey: .equalizer) ?? EqualizerSettings()
    }

    /// Nothing differs from defaults — no need to store it.
    var isDefault: Bool { self == AppAudioSettings() }

    /// The app's audio has to go through a process tap to honour these settings.
    var needsTap: Bool {
        abs(volume - 1) > 0.001 || isMuted || abs(balance) > 0.001 || outputDeviceUID != nil || equalizer.isActive
    }
}

/// What the user configured for one output device (keyed by device UID): an EQ that applies to everything
/// played on it, and a software volume for devices without a hardware volume control (HDMI, DisplayPort, …).
struct OutputDeviceSettings: Codable, Equatable, Sendable {
    var equalizer = EqualizerSettings()
    /// 0…1, used only when the device has no hardware volume control.
    var softwareVolume: Double = 1
    var softwareMuted = false

    init(equalizer: EqualizerSettings = EqualizerSettings()) {
        self.equalizer = equalizer
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        equalizer = try container.decodeIfPresent(EqualizerSettings.self, forKey: .equalizer) ?? EqualizerSettings()
        softwareVolume = try container.decodeIfPresent(Double.self, forKey: .softwareVolume) ?? 1
        softwareMuted = try container.decodeIfPresent(Bool.self, forKey: .softwareMuted) ?? false
    }

    var isDefault: Bool { self == OutputDeviceSettings() }
}

/// An equalizer the user saved under a name (any band layout, including imported AutoEq profiles).
struct CustomPreset: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var equalizer: EqualizerSettings
}

/// UserDefaults-backed persistence (JSON-encoded). Writes are coalesced so dragging a slider doesn't write
/// on every tick; call `flush()` before quitting.
@MainActor
final class SettingsStore {
    private enum Key {
        static let appSettings = "appSettings"
        static let deviceSettings = "deviceSettings"
        static let customPresets = "customPresets"
        static let volumeKeysEnabled = "volumeKeysEnabled"
        static let keepPanelOpenWhileEditing = "keepPanelOpenWhileEditing"
        static let legacySystemEqualizer = "systemEqualizer" // ≤ 0.1: one EQ for all devices
        static let importedLegacyDomain = "importedLegacyDomain"
        static let all = [
            appSettings, deviceSettings, customPresets, volumeKeysEnabled, keepPanelOpenWhileEditing,
            legacySystemEqualizer,
        ]
    }

    /// The placeholder bundle ID (and so the UserDefaults domain) of builds before 2026-12-08.
    static let legacyDomain = "com.example.VolumeEQ"
    static let writeDelay: Duration = .milliseconds(400)

    private let defaults: UserDefaults
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var pendingWrites: [String: Data] = [:]
    private var flushTask: Task<Void, Never>?

    /// - Parameter legacyDomain: a UserDefaults domain to copy settings from once (the old bundle ID's).
    init(defaults: UserDefaults = .standard, legacyDomain: String? = SettingsStore.legacyDomain) {
        self.defaults = defaults
        if let legacyDomain { importLegacyDomain(legacyDomain) }
    }

    /// Copies the settings saved under the old bundle ID, once. Keys that already exist here are kept. The old
    /// domain is left untouched, so an older build still finds its settings.
    private func importLegacyDomain(_ domain: String) {
        guard domain != Bundle.main.bundleIdentifier,
              !defaults.bool(forKey: Key.importedLegacyDomain),
              let legacy = UserDefaults.standard.persistentDomain(forName: domain)
        else { return }
        var copied: [String] = []
        for key in Key.all where defaults.object(forKey: key) == nil {
            guard let value = legacy[key] else { continue }
            defaults.set(value, forKey: key)
            copied.append(key)
        }
        defaults.set(true, forKey: Key.importedLegacyDomain)
        Logger(subsystem: "VolumeEQ", category: "settings")
            .notice("Imported settings from \(domain, privacy: .public): \(copied.joined(separator: ", "), privacy: .public)")
    }

    var appSettings: [String: AppAudioSettings] {
        get { load([String: AppAudioSettings].self, key: Key.appSettings) ?? [:] }
        set { schedule(newValue, key: Key.appSettings) }
    }

    var deviceSettings: [String: OutputDeviceSettings] {
        get { load([String: OutputDeviceSettings].self, key: Key.deviceSettings) ?? [:] }
        set { schedule(newValue, key: Key.deviceSettings) }
    }

    var customPresets: [CustomPreset] {
        get { load([CustomPreset].self, key: Key.customPresets) ?? [] }
        set { schedule(newValue, key: Key.customPresets) }
    }

    var volumeKeysEnabled: Bool {
        get { defaults.bool(forKey: Key.volumeKeysEnabled) }
        set { defaults.set(newValue, forKey: Key.volumeKeysEnabled) }
    }

    /// Keep the menu panel open while an equalizer editor is open (default on).
    var keepPanelOpenWhileEditing: Bool {
        get { defaults.object(forKey: Key.keepPanelOpenWhileEditing) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.keepPanelOpenWhileEditing) }
    }

    /// Returns (and deletes) the single system-wide EQ saved by version 0.1, for migration.
    func takeLegacySystemEqualizer() -> EqualizerSettings? {
        guard let equalizer = load(EqualizerSettings.self, key: Key.legacySystemEqualizer) else { return nil }
        defaults.removeObject(forKey: Key.legacySystemEqualizer)
        return equalizer
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        for (key, data) in pendingWrites {
            defaults.set(data, forKey: key)
        }
        pendingWrites.removeAll()
    }

    private func load<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = pendingWrites[key] ?? defaults.data(forKey: key) else { return nil }
        return try? decoder.decode(type, from: data)
    }

    private func schedule<T: Encodable>(_ value: T, key: String) {
        guard let data = try? encoder.encode(value) else { return }
        pendingWrites[key] = data
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.writeDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
