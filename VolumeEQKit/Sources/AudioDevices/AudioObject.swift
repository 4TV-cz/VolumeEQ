import CoreAudio

/// Typed helpers over the `AudioObject*PropertyData` C API.
public enum AudioObject {
    public static let system = AudioObjectID(kAudioObjectSystemObject)
    public static let unknown = AudioObjectID(kAudioObjectUnknown)

    public static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    public static func has(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        return AudioObjectHasProperty(objectID, &address)
    }

    public static func isSettable(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var address = address
        var settable: DarwinBoolean = false
        return AudioObjectIsPropertySettable(objectID, &address, &settable) == noErr && settable.boolValue
    }

    /// Reads a fixed-size property value.
    public static func get<T: BitwiseCopyable>(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        as type: T.Type = T.self
    ) throws -> T {
        var address = address
        var size = UInt32(MemoryLayout<T>.size)
        return try withUnsafeTemporaryAllocation(
            byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment
        ) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            try CoreAudioError.check(
                AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, raw.baseAddress!),
                "Get \(address.mSelector.fourCharCode) on object \(objectID)"
            )
            return raw.load(as: T.self)
        }
    }

    /// Reads a fixed-size property value that takes a qualifier (for example a PID).
    public static func get<T: BitwiseCopyable, Q: BitwiseCopyable>(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        qualifier: Q,
        as type: T.Type = T.self
    ) throws -> T {
        var address = address
        var qualifier = qualifier
        var size = UInt32(MemoryLayout<T>.size)
        return try withUnsafeTemporaryAllocation(
            byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment
        ) { raw in
            raw.initializeMemory(as: UInt8.self, repeating: 0)
            try CoreAudioError.check(
                AudioObjectGetPropertyData(
                    objectID, &address, UInt32(MemoryLayout<Q>.size), &qualifier, &size, raw.baseAddress!
                ),
                "Get \(address.mSelector.fourCharCode) on object \(objectID)"
            )
            return raw.load(as: T.self)
        }
    }

    /// Reads a variable-length array property (for example `kAudioHardwarePropertyDevices`).
    public static func getArray<T: BitwiseCopyable>(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        of type: T.Type = T.self
    ) throws -> [T] {
        var address = address
        var size: UInt32 = 0
        try CoreAudioError.check(
            AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &size),
            "Get size of \(address.mSelector.fourCharCode) on object \(objectID)"
        )
        let capacity = Int(size) / MemoryLayout<T>.stride
        guard capacity > 0 else { return [] }
        return try [T](unsafeUninitializedCapacity: capacity) { buffer, initializedCount in
            try CoreAudioError.check(
                AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, buffer.baseAddress!),
                "Get \(address.mSelector.fourCharCode) on object \(objectID)"
            )
            initializedCount = min(capacity, Int(size) / MemoryLayout<T>.stride)
        }
    }

    /// Reads a `CFString` property (names, UIDs, bundle IDs).
    public static func getString(_ objectID: AudioObjectID, _ address: AudioObjectPropertyAddress) throws -> String {
        var address = address
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        try CoreAudioError.check(
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, &value),
            "Get \(address.mSelector.fourCharCode) on object \(objectID)"
        )
        // The HAL follows the CF "Copy" rule: the caller owns the returned string.
        return value.map { $0.takeRetainedValue() as String } ?? ""
    }

    /// Writes a fixed-size property value.
    public static func set<T: BitwiseCopyable>(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        to value: T
    ) throws {
        var address = address
        var value = value
        try CoreAudioError.check(
            AudioObjectSetPropertyData(objectID, &address, 0, nil, UInt32(MemoryLayout<T>.size), &value),
            "Set \(address.mSelector.fourCharCode) on object \(objectID)"
        )
    }
}
