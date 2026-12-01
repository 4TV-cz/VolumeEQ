import Foundation

/// Detects taps that receive no audio while their source is playing.
///
/// Without the System Audio Recording permission a process tap delivers digital silence, while the tapped app
/// stays muted (`mutedWhenTapped`). The app would go silent, so callers should remove such taps.
public struct SilenceWatchdog: Sendable {
    public var threshold: TimeInterval
    private var silentTime: [String: TimeInterval] = [:]

    public init(threshold: TimeInterval = 5) {
        self.threshold = threshold
    }

    /// Records one measurement period. Returns true once `key` has been silent for `threshold` seconds while
    /// its source was playing. Any non-zero input sample resets the timer.
    public mutating func update(key: String, inputPeak: Float, sourceIsPlaying: Bool, elapsed: TimeInterval) -> Bool {
        if sourceIsPlaying && inputPeak == 0 {
            silentTime[key, default: 0] += elapsed
        } else {
            silentTime[key] = 0
        }
        return silentTime[key, default: 0] >= threshold
    }

    public mutating func reset(_ key: String) {
        silentTime[key] = nil
    }

    /// Forgets keys that are no longer tracked.
    public mutating func retain(_ keys: Set<String>) {
        silentTime = silentTime.filter { keys.contains($0.key) }
    }
}
