import AudioDevices
import CoreAudio
import Darwin

/// A Core Audio client process (macOS 14+ exposes one AudioObject per process talking to the HAL).
public struct AudioProcess: Identifiable, Hashable, Sendable {
    public let id: AudioObjectID
    public let pid: pid_t
    public let bundleID: String?
    public let isRunningOutput: Bool
    public let isRunningInput: Bool
    /// The devices it plays to (empty while it doesn't play).
    public let outputDeviceIDs: [AudioObjectID]

    public init(id: AudioObjectID) throws {
        self.id = id
        pid = try AudioObject.get(id, AudioObject.address(kAudioProcessPropertyPID), as: pid_t.self)
        let bundleID = try? AudioObject.getString(id, AudioObject.address(kAudioProcessPropertyBundleID))
        self.bundleID = (bundleID?.isEmpty ?? true) ? nil : bundleID
        isRunningOutput = Self.flag(id, kAudioProcessPropertyIsRunningOutput)
        isRunningInput = Self.flag(id, kAudioProcessPropertyIsRunningInput)
        let devices = AudioObject.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)
        outputDeviceIDs = ((try? AudioObject.getArray(id, devices, of: AudioObjectID.self)) ?? []).sorted()
    }

    /// For tests.
    init(id: AudioObjectID, pid: pid_t, bundleID: String?, isRunningOutput: Bool, outputDeviceIDs: [AudioObjectID]) {
        self.id = id
        self.pid = pid
        self.bundleID = bundleID
        self.isRunningOutput = isRunningOutput
        isRunningInput = false
        self.outputDeviceIDs = outputDeviceIDs
    }

    /// The executable name from the kernel (fallback when there is no bundle).
    public var executableName: String {
        var buffer = [CChar](repeating: 0, count: 1024)
        let length = proc_name(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return "pid \(pid)" }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func flag(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        ((try? AudioObject.get(id, AudioObject.address(selector), as: UInt32.self)) ?? 0) != 0
    }
}

public enum AudioProcessList {
    public static func objectIDs() throws -> [AudioObjectID] {
        try AudioObject.getArray(AudioObject.system, AudioObject.address(kAudioHardwarePropertyProcessObjectList))
    }

    public static func all() -> [AudioProcess] {
        ((try? objectIDs()) ?? []).compactMap { try? AudioProcess(id: $0) }
    }

    public static func objectID(for pid: pid_t) -> AudioObjectID? {
        let id = try? AudioObject.get(
            AudioObject.system,
            AudioObject.address(kAudioHardwarePropertyTranslatePIDToProcessObject),
            qualifier: pid,
            as: AudioObjectID.self
        )
        guard let id, id != AudioObject.unknown else { return nil }
        return id
    }

    /// This process's own audio object. Exclude it from global taps to avoid feedback loops.
    public static var currentProcessObjectID: AudioObjectID? { objectID(for: getpid()) }
}
