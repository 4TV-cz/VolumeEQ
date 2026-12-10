import CoreAudio
import Dispatch
import os

/// Registers a block-based Core Audio property listener and removes it on `invalidate()` or deinit.
///
/// Keep a strong reference for as long as you want notifications. The handler runs asynchronously on `queue`, and
/// never after `invalidate()`.
///
/// The HAL delivers a notification with `dispatch_sync` on the queue its block was registered with, sometimes from a
/// thread that holds a HAL lock (for example while it tears down a device that went away). If that queue were the
/// main queue while the main thread is itself in a HAL call that needs the same lock (creating an aggregate device
/// does), neither could go on: VolumeEQ froze like this when Bluetooth headphones left headset mode while a tap was
/// restarting. So the block is registered on a private queue that only hands the notification on to `queue`: the HAL
/// never waits for the main thread.
public final class AudioPropertyListener: @unchecked Sendable {
    /// Where the HAL delivers notifications. Nothing runs here but handing them on, so it never blocks.
    static let notificationQueue = DispatchQueue(label: "VolumeEQ.AudioPropertyListener")

    public let objectID: AudioObjectID
    public let address: AudioObjectPropertyAddress
    // Stored as a block so the exact same block can be passed to the remove call.
    private let block: AudioObjectPropertyListenerBlock
    /// Cleared by `invalidate()`; notifications still on their way to `queue` are then dropped.
    private let isActive: OSAllocatedUnfairLock<Bool>

    public init(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue = .main,
        handler: @escaping @Sendable () -> Void
    ) throws {
        self.objectID = objectID
        self.address = address
        let isActive = OSAllocatedUnfairLock(initialState: true)
        self.isActive = isActive
        self.block = Self.deliveryBlock(to: queue, isActive: isActive, handler: handler)
        var mutableAddress = address
        do {
            try CoreAudioError.check(
                AudioObjectAddPropertyListenerBlock(objectID, &mutableAddress, Self.notificationQueue, block),
                "Add listener for \(address.mSelector.fourCharCode) on object \(objectID)"
            )
        } catch {
            isActive.withLock { $0 = false } // nothing to remove in deinit
            throw error
        }
    }

    /// The block the HAL calls: it hands the notification on to `queue` without waiting for it.
    static func deliveryBlock(
        to queue: DispatchQueue,
        isActive: OSAllocatedUnfairLock<Bool>,
        handler: @escaping @Sendable () -> Void
    ) -> AudioObjectPropertyListenerBlock {
        { _, _ in
            queue.async {
                guard isActive.withLock({ $0 }) else { return }
                handler()
            }
        }
    }

    public func invalidate() {
        let wasActive = isActive.withLock { active in
            defer { active = false }
            return active
        }
        guard wasActive else { return }
        var mutableAddress = address
        AudioObjectRemovePropertyListenerBlock(objectID, &mutableAddress, Self.notificationQueue, block)
    }

    deinit { invalidate() }
}
