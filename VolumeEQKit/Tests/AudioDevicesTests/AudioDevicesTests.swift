import CoreAudio
import Dispatch
import os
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

@Suite struct AudioPropertyListenerTests {
    private func notify(_ block: AudioObjectPropertyListenerBlock) {
        withUnsafePointer(to: AudioObject.address(kAudioHardwarePropertyDevices)) { block(1, $0) }
    }

    /// The HAL calls the block with `dispatch_sync`, sometimes while holding its own locks, so the block must return
    /// even while the handler's queue (in the app: the main queue) is busy.
    @Test func deliveryDoesNotWaitForTheHandlerQueue() {
        let target = DispatchQueue(label: "AudioPropertyListenerTests.target")
        let release = DispatchSemaphore(value: 0)
        target.async { release.wait() } // the handler's queue is busy
        let called = DispatchSemaphore(value: 0)
        let block = AudioPropertyListener.deliveryBlock(to: target, isActive: OSAllocatedUnfairLock(initialState: true)) {
            called.signal()
        }

        notify(block) // returns although `target` is blocked
        #expect(called.wait(timeout: .now()) == .timedOut)
        release.signal()
        #expect(called.wait(timeout: .now() + 2) == .success)
    }

    @Test func notificationsStillOnTheirWayAfterInvalidationAreDropped() {
        let target = DispatchQueue(label: "AudioPropertyListenerTests.target")
        let release = DispatchSemaphore(value: 0)
        target.async { release.wait() }
        let isActive = OSAllocatedUnfairLock(initialState: true)
        let called = OSAllocatedUnfairLock(initialState: false)
        let block = AudioPropertyListener.deliveryBlock(to: target, isActive: isActive) { called.withLock { $0 = true } }

        notify(block)
        isActive.withLock { $0 = false } // what invalidate() does
        release.signal()
        target.sync {}
        #expect(!called.withLock { $0 })
    }

    /// Smoke test against the real HAL: the system object exists even without audio hardware.
    @Test func registersAndInvalidatesOnTheSystemObject() throws {
        let listener = try AudioPropertyListener(
            objectID: AudioObject.system, address: AudioObject.address(kAudioHardwarePropertyDevices)
        ) {}
        listener.invalidate()
        listener.invalidate() // a second call does nothing
    }
}
