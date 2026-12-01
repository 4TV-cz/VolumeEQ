import CoreAudio

/// The system-wide default devices macOS keeps track of.
public enum DefaultDeviceRole: String, Sendable, CaseIterable {
    /// Where apps play by default.
    case output
    /// Where apps record from by default.
    case input
    /// Where alerts and UI sound effects play.
    case systemOutput

    public var selector: AudioObjectPropertySelector {
        switch self {
        case .output: kAudioHardwarePropertyDefaultOutputDevice
        case .input: kAudioHardwarePropertyDefaultInputDevice
        case .systemOutput: kAudioHardwarePropertyDefaultSystemOutputDevice
        }
    }

    public var direction: AudioDirection { self == .input ? .input : .output }
}

/// Device enumeration and default-device management.
public enum AudioSystem {
    /// UID prefix for the private aggregate devices this project creates, so they can be hidden from pickers.
    public static let internalDeviceUIDPrefix = "VolumeEQ.internal."

    public static func deviceIDs() throws -> [AudioObjectID] {
        try AudioObject.getArray(AudioObject.system, AudioObject.address(kAudioHardwarePropertyDevices))
    }

    /// User-visible devices (hidden devices and this project's internal aggregates are filtered out).
    public static func devices() -> [AudioDevice] {
        ((try? deviceIDs()) ?? [])
            .compactMap { try? AudioDevice(id: $0) }
            .filter { !$0.isHidden && !$0.uid.hasPrefix(internalDeviceUIDPrefix) }
    }

    public static func devices(_ direction: AudioDirection) -> [AudioDevice] {
        devices().filter { $0.channelCount(direction) > 0 }
    }

    public static func device(uid: String) -> AudioDevice? {
        devices().first { $0.uid == uid }
    }

    public static func defaultDeviceID(_ role: DefaultDeviceRole) throws -> AudioObjectID {
        try AudioObject.get(AudioObject.system, AudioObject.address(role.selector), as: AudioObjectID.self)
    }

    public static func defaultDevice(_ role: DefaultDeviceRole) -> AudioDevice? {
        guard let id = try? defaultDeviceID(role), id != AudioObject.unknown else { return nil }
        return try? AudioDevice(id: id)
    }

    public static func setDefaultDevice(_ deviceID: AudioObjectID, for role: DefaultDeviceRole) throws {
        try AudioObject.set(AudioObject.system, AudioObject.address(role.selector), to: deviceID)
    }
}
