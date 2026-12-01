import Foundation

/// Ensures only one VolumeEQ runs per user, however it was launched (Finder, `open -n`, the binary directly,
/// `swift run`) and wherever the copy lives. Two instances would both tap the same apps.
///
/// Uses an advisory `flock` on a file in the per-user temporary directory; the kernel releases it when the
/// process exits or crashes, so a stale lock can't block future launches.
enum SingleInstanceLock {
    /// Kept open for the lifetime of the process (closing it would release the lock).
    nonisolated(unsafe) private static var descriptor: Int32 = -1

    static var lockPath: String {
        let identifier = Bundle.main.bundleIdentifier ?? "VolumeEQ"
        return (NSTemporaryDirectory() as NSString).appendingPathComponent("\(identifier).lock")
    }

    /// Returns true if this process now holds the lock. Retries for `timeout` seconds so a quick restart succeeds
    /// while the previous instance is still shutting down.
    static func acquire(timeout: TimeInterval = 3) -> Bool {
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return true } // can't create the lock file: don't block launching
        let deadline = Date().addingTimeInterval(timeout)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard errno == EWOULDBLOCK, Date() < deadline else {
                close(fd)
                return false
            }
            usleep(100_000)
        }
        // Record the owner for diagnostics (`cat` the lock file).
        let pid = "\(getpid())\n"
        ftruncate(fd, 0)
        _ = pid.withCString { write(fd, $0, strlen($0)) }
        descriptor = fd
        return true
    }
}
