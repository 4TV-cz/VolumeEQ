import CoreAudio
import Dispatch

/// Registers a block-based Core Audio property listener and removes it on `invalidate()` or deinit.
///
/// Keep a strong reference for as long as you want notifications.
public final class AudioPropertyListener: @unchecked Sendable {
    public let objectID: AudioObjectID
    public let address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    // Stored as a block so the exact same block can be passed to the remove call.
    private let block: AudioObjectPropertyListenerBlock
    private var isRegistered = false

    public init(
        objectID: AudioObjectID,
        address: AudioObjectPropertyAddress,
        queue: DispatchQueue = .main,
        handler: @escaping @Sendable () -> Void
    ) throws {
        self.objectID = objectID
        self.address = address
        self.queue = queue
        self.block = { _, _ in handler() }
        var mutableAddress = address
        try CoreAudioError.check(
            AudioObjectAddPropertyListenerBlock(objectID, &mutableAddress, queue, block),
            "Add listener for \(address.mSelector.fourCharCode) on object \(objectID)"
        )
        isRegistered = true
    }

    public func invalidate() {
        guard isRegistered else { return }
        isRegistered = false
        var mutableAddress = address
        AudioObjectRemovePropertyListenerBlock(objectID, &mutableAddress, queue, block)
    }

    deinit { invalidate() }
}
