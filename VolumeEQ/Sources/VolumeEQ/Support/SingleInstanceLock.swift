import AppKit
import os

/// Ensures only one VolumeEQ runs per user, however it was launched (Finder, `open -n`, the binary directly,
/// `swift run`) and wherever the copy lives. Two instances would both tap the same apps.
///
/// Uses an advisory `flock` on a file in the per-user temporary directory; the kernel releases it when the
/// process exits or crashes, so a stale lock can't block future launches.
enum SingleInstanceLock {
    /// Kept open for the lifetime of the process (closing them would release the locks).
    nonisolated(unsafe) private static var descriptors: [Int32] = []

    /// Fixed names, not the bundle ID: after the bundle ID changed (com.example.VolumeEQ → com.fourtv.volumeeq) an old
    /// and a new copy each took their own lock, ran side by side and both tapped the same app, which left coreaudiod
    /// hanging. The legacy name is held too, so an old copy started later exits as well.
    static let lockNames = ["VolumeEQ.lock", "\(legacyBundleIdentifier).lock"]

    /// The placeholder bundle ID of builds before 2026-12-08. Those copies only know their own lock.
    static let legacyBundleIdentifier = "com.example.VolumeEQ"

    /// Posted by a second launch so the running VolumeEQ shows its panel (the second one then exits).
    static let showPanelNotification = Notification.Name("com.fourtv.volumeeq.showPanel")

    private static let log = Logger(subsystem: "VolumeEQ", category: "app")

    /// Makes this process the only VolumeEQ: an old-ID copy is asked to quit (and forced if it doesn't); a current
    /// copy that already runs is asked to show its panel, and then this process exits. Call before touching audio.
    @MainActor
    static func becomeTheOnlyInstance() {
        quitLegacyCopies()
        if acquire(timeout: 0) { return }
        // Another copy runs, or is just quitting (a restart). Ask it to show its panel right away, then wait a
        // moment in case it is going away.
        DistributedNotificationCenter.default().postNotificationName(
            showPanelNotification, object: nil, userInfo: nil, deliverImmediately: true
        )
        if acquire(timeout: 3) { return }
        log.notice("Another VolumeEQ is already running (see \(lockPath, privacy: .public)); exiting")
        exit(0)
    }

    /// Copies with the old bundle ID don't know the new lock; ask them to quit, and force them after 5 s.
    @MainActor
    private static func quitLegacyCopies() {
        let copies = NSRunningApplication.runningApplications(withBundleIdentifier: legacyBundleIdentifier)
        guard !copies.isEmpty else { return }
        log.notice("Quitting \(copies.count) VolumeEQ copies with the old bundle ID")
        copies.forEach { $0.terminate() }
        if !waitUntilTerminated(copies, seconds: 5) {
            log.error("An old VolumeEQ didn't quit; forcing it")
            copies.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
            _ = waitUntilTerminated(copies, seconds: 2)
        }
    }

    @MainActor
    private static func waitUntilTerminated(_ apps: [NSRunningApplication], seconds: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while apps.contains(where: { !$0.isTerminated }), Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1)) // lets `isTerminated` update
        }
        return apps.allSatisfy(\.isTerminated)
    }

    static var lockPath: String { path(for: lockNames[0]) }

    private static func path(for name: String) -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent(name)
    }

    /// Returns true if this process now holds every lock. Retries for `timeout` seconds so a quick restart succeeds
    /// while the previous instance is still shutting down.
    private static func acquire(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        var held: [Int32] = []
        for name in lockNames {
            let fd = open(path(for: name), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            guard fd >= 0 else { continue } // can't create a lock file: don't block launching
            while flock(fd, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK, Date() < deadline else {
                    close(fd)
                    held.forEach { close($0) }
                    return false
                }
                usleep(100_000)
            }
            // Record the owner for diagnostics (`cat` the lock file).
            let pid = "\(getpid())\n"
            ftruncate(fd, 0)
            _ = pid.withCString { write(fd, $0, strlen($0)) }
            held.append(fd)
        }
        descriptors = held
        return true
    }
}
