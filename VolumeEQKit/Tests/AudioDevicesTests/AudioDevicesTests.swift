import CoreAudio
import Testing
@testable import AudioDevices

@Suite struct AudioDevicesTests {
    @Test func fourCharCodesArePrintable() {
        #expect(kAudioHardwarePropertyDevices.fourCharCode == "'dev#'")
        #expect(OSStatus(kAudioHardwareBadObjectError).fourCharCode == "'!obj'")
        #expect(UInt32(7).fourCharCode == "7")
    }

    @Test func transportTypesMapFromHAL() {
        #expect(TransportType(rawValue: kAudioDeviceTransportTypeBuiltIn) == .builtIn)
        #expect(TransportType(rawValue: kAudioDeviceTransportTypeBluetooth) == .bluetooth)
        #expect(TransportType(rawValue: 0x1234) == .unknown(0x1234))
    }

    @Test func errorDescriptionIncludesOperationAndCode() {
        let error = CoreAudioError(kAudioHardwareUnsupportedOperationError, operation: "Set volume")
        #expect(error.description.contains("Set volume"))
        #expect(error.description.contains("'unop'"))
    }

    /// Smoke test against the real HAL. Machines without audio hardware (some CI runners) simply have no devices.
    @Test func enumeratingDevicesDoesNotThrow() throws {
        let ids = try AudioSystem.deviceIDs()
        for device in AudioSystem.devices() {
            #expect(ids.contains(device.id))
            #expect(!device.uid.isEmpty)
        }
    }
}
