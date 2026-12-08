import AudioDSP
import CoreAudio
import Foundation
import os

/// Watch with: `/usr/bin/log stream --level info --predicate 'subsystem == "VolumeEQKit"'` (full path: in zsh `log` is a builtin)
let tapLog = Logger(subsystem: "VolumeEQKit", category: "taps")

/// What `TapCoordinator` needs from a running tap: a `ProcessTap`, or a fake in tests.
@MainActor
public protocol TapSession: AnyObject {
    var processor: AudioProcessor { get }
    var sampleRate: Double { get }
    /// Set by the coordinator; the session calls it after it stopped because its device died.
    var onDeviceDied: (@MainActor @Sendable () -> Void)? { get set }
    func start() throws
    func stop()
    func updateTarget(_ target: ProcessTap.Target) throws
}

extension ProcessTap: TapSession {}

/// Keeps a set of `ProcessTap`s in sync with a declarative description of what should be tapped.
///
/// Call `apply(_:)` with the full desired state whenever anything changes (settings, devices, processes).
/// - Parameter-only changes are pushed to the running processor without touching the HAL.
/// - A changed process list updates the tap in place; a changed output device or mode replaces the tap
///   (the new one starts before the old one stops, so the app is never heard unprocessed).
/// - A removed route *drains*: it plays its `drainParameters` for `teardownDelay`, so dragging a slider back
///   through 100 % doesn't rebuild the tap. Meanwhile its processes stay excluded from output-device taps.
/// - A route that failed to start, or whose device died, is retried with a growing delay, not on every `apply`.
/// - Per-app routes are applied before output-device routes.
@MainActor
public final class TapCoordinator {
    public static let systemKey = "__system__"

    public struct Route: Equatable, Sendable {
        public var name: String
        public var target: ProcessTap.Target
        public var outputDeviceUID: String
        public var parameters: ProcessorParameters
        public var mode: ProcessTap.Mode
        /// What the tap plays while it drains after the route is removed. For a per-app route: the output device's
        /// own chain (its EQ and software volume), which is what the app sounds like once it is no longer tapped.
        public var drainParameters: ProcessorParameters

        public init(
            name: String,
            target: ProcessTap.Target,
            outputDeviceUID: String,
            parameters: ProcessorParameters = .neutral,
            mode: ProcessTap.Mode = .process,
            drainParameters: ProcessorParameters = .neutral
        ) {
            self.name = name
            self.target = target
            self.outputDeviceUID = outputDeviceUID
            self.parameters = parameters
            self.mode = mode
            self.drainParameters = drainParameters
        }

        /// Whether `other` can be served by the same running tap (only its parameters differ).
        func isSameTap(as other: Route) -> Bool {
            target == other.target && outputDeviceUID == other.outputDeviceUID && mode == other.mode
        }
    }

    public typealias SessionFactory = @MainActor (Route) -> any TapSession

    private final class Session {
        let tap: any TapSession
        var route: Route
        var removal: Task<Void, Never>?
        var isDraining: Bool { removal != nil }

        init(tap: any TapSession, route: Route) {
            self.tap = tap
            self.route = route
        }
    }

    public struct DeviceDied: Error, CustomStringConvertible {
        public let deviceUID: String
        public var description: String { "Output device \(deviceUID) stopped responding" }
    }

    private struct Failure {
        var route: Route
        var attempts: Int
        var retryAt: ContinuousClock.Instant
    }

    public var teardownDelay: Duration = .seconds(3)
    /// Delay before the first retry of a failed route; doubles with every failure, up to `maxRetryDelay`.
    public var retryDelay: Duration = .seconds(5)
    public var maxRetryDelay: Duration = .seconds(60)
    public private(set) var errors: [String: any Error] = [:]

    private let makeSession: SessionFactory
    private var sessions: [String: Session] = [:]
    private var failures: [String: Failure] = [:]
    private var lastRoutes: [String: Route] = [:]
    private var retryTask: Task<Void, Never>?

    public init(makeSession: @escaping SessionFactory = TapCoordinator.makeProcessTap) {
        self.makeSession = makeSession
    }

    /// The default session factory: a real `ProcessTap`.
    public static func makeProcessTap(_ route: Route) -> any TapSession {
        ProcessTap(
            name: route.name, target: route.target, outputDeviceUID: route.outputDeviceUID,
            processor: AudioProcessor(parameters: route.parameters), mode: route.mode
        )
    }

    /// Keys with a running tap (including draining ones).
    public var activeKeys: Set<String> { Set(sessions.keys) }

    public func processor(for key: String) -> AudioProcessor? { sessions[key]?.tap.processor }

    public func apply(_ routes: [String: Route]) {
        lastRoutes = routes
        errors = errors.filter { routes[$0.key] != nil }
        failures = failures.filter { routes[$0.key] != nil }

        for (key, session) in sessions where routes[key] == nil && !session.isDraining {
            scheduleRemoval(key, session)
        }
        let draining = drainingProcesses()
        // Per-app taps first: a process briefly captured twice beats one briefly not processed at all.
        let keys = routes.keys.sorted { (Self.order(routes[$0]!), $0) < (Self.order(routes[$1]!), $1) }
        for key in keys {
            apply(key, Self.normalized(routes[key]!, alsoExcluding: draining))
        }
        scheduleRetryIfNeeded()
    }

    public func remove(_ key: String) {
        errors[key] = nil
        failures[key] = nil
        guard let session = sessions.removeValue(forKey: key) else { return }
        session.removal?.cancel()
        session.tap.stop()
        tapLog.notice("Stopped tap \(key, privacy: .public)")
    }

    public func removeAll() {
        retryTask?.cancel()
        retryTask = nil
        lastRoutes = [:]
        for key in Array(sessions.keys) { remove(key) }
        errors.removeAll()
        failures.removeAll()
    }

    /// Peak levels of every running tap since the previous call (resets them). Use a single reader.
    public func consumeMeters() -> [String: AudioProcessor.Meters] {
        sessions.mapValues { $0.tap.processor.consumeMeters() }
    }

    // MARK: - Private

    private func apply(_ key: String, _ route: Route) {
        guard let session = sessions[key] else {
            start(key, route)
            return
        }
        session.removal?.cancel()
        session.removal = nil

        if session.route.outputDeviceUID != route.outputDeviceUID || session.route.mode != route.mode {
            restart(key, session, route)
            return
        }
        if session.route.target != route.target {
            do {
                try session.tap.updateTarget(route.target)
            } catch {
                restart(key, session, route)
                return
            }
        }
        if session.route.parameters != route.parameters {
            session.tap.processor.update(route.parameters)
        }
        session.route = route
    }

    private func start(_ key: String, _ route: Route) {
        if let failure = failures[key], failure.route.isSameTap(as: route), ContinuousClock.now < failure.retryAt {
            return // keep the error; retried later
        }
        let tap = makeSession(route)
        tap.onDeviceDied = { [weak self, weak tap] in
            guard let self, let tap else { return }
            self.sessionDied(key, tap)
        }
        do {
            let started = ContinuousClock.now
            try tap.start()
            let milliseconds = Int((ContinuousClock.now - started) / .milliseconds(1))
            sessions[key] = Session(tap: tap, route: route)
            errors[key] = nil
            failures[key] = nil
            tapLog.notice("""
                Started \(route.mode == .monitor ? "monitor" : "tap", privacy: .public) \(key, privacy: .public) \
                → \(route.outputDeviceUID, privacy: .public) at \(Int(tap.sampleRate)) Hz in \(milliseconds) ms, \
                target \(String(describing: route.target), privacy: .public)
                """)
        } catch {
            errors[key] = error
            let attempts = (failures[key].map { $0.route.isSameTap(as: route) ? $0.attempts : 0 } ?? 0) + 1
            let delay = min(retryDelay * (1 << min(attempts - 1, 16)), maxRetryDelay)
            failures[key] = Failure(route: route, attempts: attempts, retryAt: .now + delay)
            tapLog.error("""
                Failed to start tap \(key, privacy: .public) (attempt \(attempts)): \
                \(String(describing: error), privacy: .public)
                """)
        }
    }

    /// Replaces a tap (other output device or mode). The old one is muted first and stopped only after the new one
    /// runs: stopping a tap unmutes its app, which would otherwise be heard unprocessed in between.
    private func restart(_ key: String, _ session: Session, _ route: Route) {
        tapLog.notice("Restarting tap \(key, privacy: .public)")
        session.removal?.cancel()
        var muted = session.route.parameters
        muted.isMuted = true
        session.tap.processor.update(muted)
        sessions[key] = nil
        failures[key] = nil // a deliberate change retries at once
        start(key, route)
        session.tap.stop()
    }

    private func scheduleRemoval(_ key: String, _ session: Session) {
        session.route.parameters = session.route.drainParameters
        session.tap.processor.update(session.route.drainParameters)
        session.removal = Task { [weak self, delay = teardownDelay] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.finishDrain(key)
        }
    }

    private func finishDrain(_ key: String) {
        guard let session = sessions[key], session.isDraining else { return }
        sessions[key] = nil
        // Output-device taps take the processes back before this tap lets go of them.
        apply(lastRoutes)
        session.tap.stop()
        tapLog.notice("Stopped tap \(key, privacy: .public)")
    }

    /// A running tap stopped because its device died: forget it and retry later, like a failed start.
    private func sessionDied(_ key: String, _ tap: any TapSession) {
        guard let session = sessions[key], session.tap === tap else { return }
        sessions[key] = nil
        session.removal?.cancel()
        tapLog.error("Tap \(key, privacy: .public) lost its device \(session.route.outputDeviceUID, privacy: .public)")
        if !session.isDraining {
            errors[key] = DeviceDied(deviceUID: session.route.outputDeviceUID)
            failures[key] = Failure(route: session.route, attempts: 1, retryAt: .now + retryDelay)
        }
        apply(lastRoutes)
    }

    private func scheduleRetryIfNeeded() {
        retryTask?.cancel()
        retryTask = nil
        guard let next = failures.values.map(\.retryAt).min() else { return }
        retryTask = Task { [weak self] in
            try? await Task.sleep(until: next, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            self.apply(self.lastRoutes)
        }
    }

    /// Processes held by draining process-mode taps (still muted by them).
    private func drainingProcesses() -> [AudioObjectID] {
        sessions.values.filter { $0.isDraining && $0.route.mode == .process }.flatMap { session -> [AudioObjectID] in
            if case .processes(let ids) = session.route.target { return ids }
            return []
        }
    }

    private static func order(_ route: Route) -> Int {
        if case .processes = route.target { return 0 }
        return 1
    }

    /// Sorts exclusion lists (so equal lists compare equal) and adds `extra` to output-device / global taps.
    private static func normalized(_ route: Route, alsoExcluding extra: [AudioObjectID]) -> Route {
        var route = route
        switch route.target {
        case .processes:
            break
        case .outputDevice(let uid, let excluded):
            route.target = .outputDevice(uid: uid, excluding: Array(Set(excluded + extra)).sorted())
        case .allProcesses(let excluded):
            route.target = .allProcesses(excluding: Array(Set(excluded + extra)).sorted())
        }
        return route
    }
}
