import AudioDSP
import CoreAudio
import Foundation
import os

/// Watch with: `/usr/bin/log stream --level info --predicate 'subsystem == "VolumeEQKit"'` (full path: in zsh `log` is a builtin)
let tapLog = Logger(subsystem: "VolumeEQKit", category: "taps")

/// Keeps a set of `ProcessTap`s in sync with a declarative description of what should be tapped.
///
/// Call `apply(_:)` with the full desired state whenever anything changes (settings, devices, processes).
/// Parameter-only changes are pushed to the running processor without touching the HAL; output-device changes
/// rebuild the tap; removed routes fade to neutral and are torn down after `teardownDelay`, so dragging a
/// slider back through 100 % does not rebuild the tap.
@MainActor
public final class TapCoordinator {
    public static let systemKey = "__system__"

    public struct Route: Equatable, Sendable {
        public var name: String
        public var target: ProcessTap.Target
        public var outputDeviceUID: String
        public var parameters: ProcessorParameters
        public var mode: ProcessTap.Mode

        public init(
            name: String,
            target: ProcessTap.Target,
            outputDeviceUID: String,
            parameters: ProcessorParameters = .neutral,
            mode: ProcessTap.Mode = .process
        ) {
            self.name = name
            self.target = target
            self.outputDeviceUID = outputDeviceUID
            self.parameters = parameters
            self.mode = mode
        }
    }

    private final class Session {
        let tap: ProcessTap
        var route: Route
        var removal: Task<Void, Never>?

        init(tap: ProcessTap, route: Route) {
            self.tap = tap
            self.route = route
        }
    }

    public var teardownDelay: Duration = .seconds(3)
    public private(set) var errors: [String: any Error] = [:]
    private var sessions: [String: Session] = [:]

    public init() {}

    public var activeKeys: Set<String> { Set(sessions.keys) }

    public func hasSession(_ key: String) -> Bool { sessions[key] != nil }

    public func processor(for key: String) -> AudioProcessor? { sessions[key]?.tap.processor }

    public func apply(_ routes: [String: Route]) {
        for (key, session) in sessions where routes[key] == nil && session.removal == nil {
            scheduleRemoval(key, session)
        }

        for (key, route) in routes {
            guard let session = sessions[key] else {
                start(key, route)
                continue
            }
            session.removal?.cancel()
            session.removal = nil

            if session.route.outputDeviceUID != route.outputDeviceUID || session.route.mode != route.mode {
                restart(key, session, route)
                continue
            }
            if session.route.target != route.target {
                do {
                    try session.tap.updateTarget(route.target)
                } catch {
                    restart(key, session, route)
                    continue
                }
            }
            if session.route.parameters != route.parameters {
                session.tap.processor.update(route.parameters)
            }
            session.route = route
        }
    }

    public func remove(_ key: String) {
        guard let session = sessions.removeValue(forKey: key) else { return }
        session.removal?.cancel()
        session.tap.stop()
        errors[key] = nil
        tapLog.notice("Stopped tap \(key, privacy: .public)")
    }

    public func removeAll() {
        for key in Array(sessions.keys) { remove(key) }
        errors.removeAll()
    }

    /// Peak levels of every running tap since the previous call (resets them). Use a single reader.
    public func consumeMeters() -> [String: AudioProcessor.Meters] {
        sessions.mapValues { $0.tap.processor.consumeMeters() }
    }

    // MARK: - Private

    private func start(_ key: String, _ route: Route) {
        let processor = AudioProcessor(parameters: route.parameters)
        let tap = ProcessTap(
            name: route.name, target: route.target, outputDeviceUID: route.outputDeviceUID,
            processor: processor, mode: route.mode
        )
        do {
            let started = ContinuousClock.now
            try tap.start()
            let milliseconds = Int((ContinuousClock.now - started) / .milliseconds(1))
            sessions[key] = Session(tap: tap, route: route)
            errors[key] = nil
            tapLog.notice("""
                Started \(route.mode == .monitor ? "monitor" : "tap", privacy: .public) \(key, privacy: .public) \
                → \(route.outputDeviceUID, privacy: .public) at \(Int(tap.sampleRate)) Hz in \(milliseconds) ms, \
                target \(String(describing: route.target), privacy: .public)
                """)
        } catch {
            errors[key] = error
            tapLog.error("Failed to start tap \(key, privacy: .public): \(String(describing: error), privacy: .public)")
        }
    }

    private func restart(_ key: String, _ session: Session, _ route: Route) {
        tapLog.notice("Restarting tap \(key, privacy: .public)")
        session.removal?.cancel()
        session.tap.stop()
        sessions[key] = nil
        start(key, route)
    }

    private func scheduleRemoval(_ key: String, _ session: Session) {
        session.route.parameters = .neutral
        session.tap.processor.update(.neutral)
        session.removal = Task { [weak self, delay = teardownDelay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.remove(key)
        }
    }
}
