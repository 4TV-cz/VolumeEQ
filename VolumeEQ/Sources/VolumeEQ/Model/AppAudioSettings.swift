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
        volume = clamped(try container.decodeIfPresent(Double.self, forKey: .volume), to: Self.volumeRange, default: 1)
        isMuted = try container.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        balance = clamped(try container.decodeIfPresent(Double.self, forKey: .balance), to: -1...1, default: 0)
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

/// What the user configured for one output device (keyed by device UID): an EQ and a balance that apply to
/// everything played on it, and a software volume for devices without a hardware volume control (HDMI, …).
struct OutputDeviceSettings: Codable, Equatable, Sendable {
    var equalizer = EqualizerSettings()
    /// 0…1, used only when the device has no hardware volume control.
    var softwareVolume: Double = 1
    var softwareMuted = false
    /// -1 = left only … 0 = centre … +1 = right only (done in software, like the EQ).
    var balance: Double = 0

    init(equalizer: EqualizerSettings = EqualizerSettings()) {
        self.equalizer = equalizer
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        equalizer = try container.decodeIfPresent(EqualizerSettings.self, forKey: .equalizer) ?? EqualizerSettings()
        softwareVolume = clamped(try container.decodeIfPresent(Double.self, forKey: .softwareVolume), to: 0...1, default: 1)
        softwareMuted = try container.decodeIfPresent(Bool.self, forKey: .softwareMuted) ?? false
        balance = clamped(try container.decodeIfPresent(Double.self, forKey: .balance), to: -1...1, default: 0)
    }

    var isDefault: Bool { self == OutputDeviceSettings() }
}

/// A stored number brought back into range (hand-edited or older settings); missing or not finite → `fallback`.
private func clamped(_ value: Double?, to range: ClosedRange<Double>, default fallback: Double) -> Double {
    guard let value, value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

/// Decodes one element of a collection on its own, so an unreadable entry doesn't take the others with it.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        value = try? decoder.singleValueContainer().decode(Value.self)
    }
}

/// An equalizer the user saved under a name (any band layout, including imported AutoEq profiles).
struct CustomPreset: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var equalizer: EqualizerSettings
}

extension CustomPreset {
    // A preset without an id (hand-written or older) gets a new one.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decode(String.self, forKey: .name)
        equalizer = try container.decodeIfPresent(EqualizerSettings.self, forKey: .equalizer) ?? EqualizerSettings()
    }
}

/// UserDefaults-backed persistence (JSON-encoded). Writes are coalesced so dragging a slider doesn't encode or
/// write on every tick; call `flush()` before quitting and when a window closes.
///
/// Collections are decoded entry by entry: an entry that can't be read (a newer or damaged format) is dropped and
/// logged, and the stored data is first copied to `<key>.unreadable.<timestamp>`, so nothing is lost for good.
@MainActor
final class SettingsStore {
    private enum Key {
        static let appSettings = "appSettings"
        static let deviceSettings = "deviceSettings"
        static let customPresets = "customPresets"
        static let volumeKeysEnabled = "volumeKeysEnabled"
        static let keepPanelOpenWhileEditing = "keepPanelOpenWhileEditing"
        static let hiddenOutputDevices = "hiddenOutputDevices"
        static let hiddenInputDevices = "hiddenInputDevices"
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
    private let log = Logger(subsystem: "VolumeEQ", category: "settings")
    /// Values waiting for `flush()`, by key.
    private var pendingValues: [String: any Encodable] = [:]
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
        log.notice("Imported settings from \(domain, privacy: .public): \(copied.joined(separator: ", "), privacy: .public)")
    }

    var appSettings: [String: AppAudioSettings] {
        get { loadDictionary(key: Key.appSettings) }
        set { schedule(newValue, key: Key.appSettings) }
    }

    var deviceSettings: [String: OutputDeviceSettings] {
        get { loadDictionary(key: Key.deviceSettings) }
        set { schedule(newValue, key: Key.deviceSettings) }
    }

    var customPresets: [CustomPreset] {
        get { loadArray(key: Key.customPresets) }
        set { schedule(newValue, key: Key.customPresets) }
    }

    var volumeKeysEnabled: Bool {
        get { defaults.bool(forKey: Key.volumeKeysEnabled) }
        set { defaults.set(newValue, forKey: Key.volumeKeysEnabled) }
    }

    /// Keep the menu bar panel open while an equalizer editor is open (default on).
    var keepPanelOpenWhileEditing: Bool {
        get { defaults.object(forKey: Key.keepPanelOpenWhileEditing) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.keepPanelOpenWhileEditing) }
    }

    /// UIDs of the output devices hidden in the menu bar panel (Settings → Devices).
    var hiddenOutputDevices: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.hiddenOutputDevices) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.hiddenOutputDevices) }
    }

    /// UIDs of the input devices hidden in the menu bar panel (Settings → Devices).
    var hiddenInputDevices: Set<String> {
        get { Set(defaults.stringArray(forKey: Key.hiddenInputDevices) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Key.hiddenInputDevices) }
    }

    /// The single system-wide EQ saved by version 0.1, for migration. Call `removeLegacySystemEqualizer()` once it
    /// has been migrated.
    var legacySystemEqualizer: EqualizerSettings? {
        defaults.data(forKey: Key.legacySystemEqualizer).flatMap { try? decoder.decode(EqualizerSettings.self, from: $0) }
    }

    func removeLegacySystemEqualizer() {
        defaults.removeObject(forKey: Key.legacySystemEqualizer)
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        for (key, value) in pendingValues {
            do {
                defaults.set(try encoder.encode(value), forKey: key)
            } catch {
                log.error("Couldn't save \(key, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }
        pendingValues.removeAll()
    }

    private func loadDictionary<Value: Codable>(key: String) -> [String: Value] {
        if let pending = pendingValues[key] as? [String: Value] { return pending }
        guard let data = defaults.data(forKey: key) else { return [:] }
        guard let entries = try? decoder.decode([String: Lossy<Value>].self, from: data) else {
            setAside(data, key: key, lost: "everything (not a readable dictionary)")
            return [:]
        }
        let kept = entries.compactMapValues(\.value)
        if kept.count < entries.count {
            let lost = entries.keys.filter { entries[$0]?.value == nil }.sorted()
            setAside(data, key: key, lost: lost.joined(separator: ", "))
            write(kept, key: key)
        }
        return kept
    }

    private func loadArray<Element: Codable>(key: String) -> [Element] {
        if let pending = pendingValues[key] as? [Element] { return pending }
        guard let data = defaults.data(forKey: key) else { return [] }
        guard let entries = try? decoder.decode([Lossy<Element>].self, from: data) else {
            setAside(data, key: key, lost: "everything (not a readable list)")
            return []
        }
        let kept = entries.compactMap(\.value)
        if kept.count < entries.count {
            setAside(data, key: key, lost: "\(entries.count - kept.count) of \(entries.count) entries")
            write(kept, key: key)
        }
        return kept
    }

    /// Keeps a copy of stored data that couldn't be fully read, before anything overwrites it.
    private func setAside(_ data: Data, key: String, lost: String) {
        let backupKey = "\(key).unreadable.\(Int(Date().timeIntervalSince1970))"
        defaults.set(data, forKey: backupKey)
        log.error("Couldn't read \(key, privacy: .public): \(lost, privacy: .public). Original kept as \(backupKey, privacy: .public)")
    }

    /// Writes the readable part right away, so the same entries aren't reported again on every launch.
    private func write<T: Encodable>(_ value: T, key: String) {
        if let data = try? encoder.encode(value) { defaults.set(data, forKey: key) }
    }

    private func schedule<T: Encodable>(_ value: T, key: String) {
        pendingValues[key] = value
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: Self.writeDelay)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
}
