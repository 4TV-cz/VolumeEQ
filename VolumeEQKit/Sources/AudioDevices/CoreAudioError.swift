import CoreAudio
import Foundation

/// An error returned by a Core Audio HAL call.
public struct CoreAudioError: Error, CustomStringConvertible, Sendable {
    public let status: OSStatus
    public let operation: String

    public init(_ status: OSStatus, operation: String) {
        self.status = status
        self.operation = operation
    }

    public var description: String {
        "\(operation) failed with \(status.fourCharCode) (\(status))"
    }

    /// Throws a `CoreAudioError` when `status` is not `noErr`.
    public static func check(_ status: OSStatus, _ operation: @autoclosure () -> String) throws {
        if status != noErr {
            throw CoreAudioError(status, operation: operation())
        }
    }
}

extension OSStatus {
    /// The status rendered as a four-character code (for example `'!obj'`) when printable.
    public var fourCharCode: String { UInt32(bitPattern: self).fourCharCode }
}

extension UInt32 {
    /// The value rendered as a four-character code (for example `'vmvc'`) when printable.
    public var fourCharCode: String {
        let bytes = [24, 16, 8, 0].map { UInt8((self >> UInt32($0)) & 0xFF) }
        guard bytes.allSatisfy({ (0x20...0x7E).contains($0) }) else { return String(self) }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}
