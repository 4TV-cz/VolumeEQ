import Foundation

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
    static let lockNames = ["VolumeEQ.lock", "com.example.VolumeEQ.lock"]

    static var lockPath: String { path(for: lockNames[0]) }

    private static func path(for name: String) -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent(name)
    }

    /// Returns true if this process now holds every lock. Retries for `timeout` seconds so a quick restart succeeds
    /// while the previous instance is still shutting down.
    static func acquire(timeout: TimeInterval = 3) -> Bool {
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
