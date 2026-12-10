import AudioDSP
import CoreAudio
import Foundation
import Testing
@testable import AudioTaps

/// `TapCoordinator`'s diffing, with fake taps (no audio hardware, no permission).
@MainActor
@Suite struct TapCoordinatorTests {
    struct StartFailed: Error {}
    struct UpdateRejected: Error {}

    /// Records what happens to every fake tap, in order.
    final class Recorder {
        var events: [String] = []
        var failingStarts: Set<String> = []
        var rejectUpdates = false
        var sessions: [FakeSession] = []
    }

    final class FakeSession: TapSession {
        let route: TapCoordinator.Route
        let processor: AudioProcessor
        let recorder: Recorder
        var sampleRate: Double { 48_000 }
        var onDeviceDied: (@MainActor @Sendable () -> Void)?
        private(set) var target: ProcessTap.Target
        private(set) var isRunning = false

        init(route: TapCoordinator.Route, recorder: Recorder) {
            self.route = route
            self.recorder = recorder
            target = route.target
            processor = AudioProcessor(parameters: route.parameters)
        }

        func start() throws {
            if recorder.failingStarts.contains(route.name) {
                recorder.events.append("fail \(route.name)")
                throw StartFailed()
            }
            isRunning = true
            recorder.events.append("start \(route.name) → \(route.outputDeviceUID)")
        }

        func stop() {
            isRunning = false
            recorder.events.append("stop \(route.name) → \(route.outputDeviceUID)")
        }

        /// What `ProcessTap` does when its device stops being alive.
        func die() {
            stop()
            onDeviceDied?()
        }

        func updateTarget(_ target: ProcessTap.Target) throws {
            if recorder.rejectUpdates { throw UpdateRejected() }
            self.target = target
            recorder.events.append("update \(route.name)")
        }
    }

    let recorder = Recorder()

    func makeCoordinator() -> TapCoordinator {
        let recorder = recorder
        let coordinator = TapCoordinator { route in
            let session = FakeSession(route: route, recorder: recorder)
            recorder.sessions.append(session)
            return session
        }
        coordinator.teardownDelay = .milliseconds(20)
        coordinator.retryDelay = .seconds(60)
        return coordinator
    }

    func appRoute(
        _ name: String = "app", processes: [AudioObjectID] = [10, 11], device: String = "speakers",
        volume: Double = 0.5, drain: ProcessorParameters = .neutral
    ) -> TapCoordinator.Route {
        TapCoordinator.Route(
            name: name, target: .processes(processes), outputDeviceUID: device,
            parameters: ProcessorParameters(volume: volume), drainParameters: drain
        )
    }

    func outputRoute(excluding: [AudioObjectID] = [1]) -> TapCoordinator.Route {
        TapCoordinator.Route(
            name: "output", target: .outputDevice(uid: "speakers", excluding: excluding), outputDeviceUID: "speakers"
        )
    }

    @Test func parameterChangesDoNotRestart() {
        let coordinator = makeCoordinator()
        coordinator.apply(["app": appRoute(volume: 0.5)])
        coordinator.apply(["app": appRoute(volume: 0.3)])
        #expect(recorder.events == ["start app → speakers"])
        #expect(coordinator.processor(for: "app")?.currentParameters.volume == 0.3)
    }

    @Test func newHelperProcessUpdatesInPlace() {
        let coordinator = makeCoordinator()
        coordinator.apply(["app": appRoute(processes: [10])])
        coordinator.apply(["app": appRoute(processes: [10, 12])])
        #expect(recorder.events == ["start app → speakers", "update app"])
        #expect(recorder.sessions.last?.target == .processes([10, 12]))
    }

    @Test func rejectedUpdateRestarts() {
        let coordinator = makeCoordinator()
        coordinator.apply(["app": appRoute(processes: [10])])
        recorder.rejectUpdates = true
        coordinator.apply(["app": appRoute(processes: [10, 12])])
        #expect(recorder.events == ["start app → speakers", "start app → speakers", "stop app → speakers"])
    }

    @Test func outputDeviceChangeStartsTheNewTapBeforeStoppingTheOld() throws {
        let coordinator = makeCoordinator()
        coordinator.apply(["app": appRoute(device: "speakers")])
        let old = try #require(recorder.sessions.first)
        coordinator.apply(["app": appRoute(device: "headphones")])
        #expect(recorder.events == ["start app → speakers", "start app → headphones", "stop app → speakers"])
        #expect(old.processor.currentParameters.isMuted) // silenced before it let go of the app
        #expect(coordinator.processor(for: "app") === recorder.sessions.last?.processor)
    }

    /// The source device decides the tap's format, so it can't be updated in place.
    @Test func sourceDeviceChangeReplacesTheTap() {
        let coordinator = makeCoordinator()
        var route = appRoute()
        coordinator.apply(["app": route])
        route.target = .processes([10, 11], playingTo: "interface")
        coordinator.apply(["app": route])
        #expect(recorder.events == ["start app → speakers", "start app → speakers", "stop app → speakers"])
        #expect(recorder.sessions.last?.target == .processes([10, 11], playingTo: "interface"))
    }

    @Test func perAppRoutesAreAppliedBeforeTheOutputRoute() {
        let coordinator = makeCoordinator()
        // "a" sorts before "app" and "z" after it: the order must come from the target kind, not the key.
        coordinator.apply(["a": outputRoute(), "z": appRoute("z", processes: [30]), "app": appRoute()])
        #expect(recorder.events == ["start app → speakers", "start z → speakers", "start output → speakers"])
    }

    @Test func removedRouteDrainsWithItsDrainParametersThenStops() async throws {
        let coordinator = makeCoordinator()
        let deviceChain = ProcessorParameters(volume: 0.4) // e.g. the HDMI output's software volume
        coordinator.apply(["app": appRoute(volume: 0.5, drain: deviceChain), "output": outputRoute(excluding: [1, 10, 11])])
        let appTap = try #require(recorder.sessions.first)

        // The app goes back to 100 %: its route disappears and the output tap no longer excludes it...
        coordinator.apply(["output": outputRoute(excluding: [1])])
        // ...but while the app's tap drains it keeps the device chain, and the output tap keeps excluding it.
        #expect(appTap.processor.currentParameters == deviceChain)
        #expect(appTap.isRunning)
        #expect(recorder.sessions.last?.target == .outputDevice(uid: "speakers", excluding: [1, 10, 11]))

        try await Task.sleep(for: .milliseconds(150))
        #expect(!appTap.isRunning)
        #expect(recorder.sessions.last?.target == .outputDevice(uid: "speakers", excluding: [1]))
        // The output tap took the processes back before the app's tap let go of them.
        #expect(recorder.events.suffix(2) == ["update output", "stop app → speakers"])
        #expect(coordinator.activeKeys == ["output"])
    }

    @Test func routeReturningDuringDrainKeepsTheTap() async throws {
        let coordinator = makeCoordinator()
        coordinator.apply(["app": appRoute(volume: 0.5)])
        coordinator.apply([:])
        coordinator.apply(["app": appRoute(volume: 0.6)])
        try await Task.sleep(for: .milliseconds(150))
        #expect(recorder.events == ["start app → speakers"])
        #expect(coordinator.processor(for: "app")?.currentParameters.volume == 0.6)
    }

    @Test func failedStartIsNotRetriedOnEveryApply() {
        let coordinator = makeCoordinator()
        recorder.failingStarts = ["app"]
        coordinator.apply(["app": appRoute(volume: 0.5)])
        coordinator.apply(["app": appRoute(volume: 0.4)]) // a slider tick
        coordinator.apply(["app": appRoute(volume: 0.3)])
        #expect(recorder.events == ["fail app"])
        #expect(coordinator.errors["app"] != nil)

        // A different tap (other device) is tried at once.
        recorder.failingStarts = []
        coordinator.apply(["app": appRoute(device: "headphones")])
        #expect(recorder.events == ["fail app", "start app → headphones"])
        #expect(coordinator.errors["app"] == nil)
    }

    @Test func errorsOfRemovedRoutesAreCleared() {
        let coordinator = makeCoordinator()
        recorder.failingStarts = ["app"]
        coordinator.apply(["app": appRoute()])
        #expect(coordinator.errors["app"] != nil)
        coordinator.apply([:])
        #expect(coordinator.errors.isEmpty)
    }

    @Test func failedRouteIsRetriedAfterTheDelay() async throws {
        let coordinator = makeCoordinator()
        coordinator.retryDelay = .milliseconds(20)
        recorder.failingStarts = ["app"]
        coordinator.apply(["app": appRoute()])
        recorder.failingStarts = []
        try await Task.sleep(for: .milliseconds(200))
        #expect(recorder.events == ["fail app", "start app → speakers"])
        #expect(coordinator.errors.isEmpty)
    }

    @Test func deadDeviceIsDroppedAndRetriedLater() async throws {
        let coordinator = makeCoordinator()
        coordinator.retryDelay = .milliseconds(50)
        coordinator.apply(["app": appRoute()])
        let tap = try #require(recorder.sessions.first)
        recorder.failingStarts = ["app"] // the device is still gone at the first retry

        tap.die()
        #expect(coordinator.activeKeys.isEmpty)
        #expect(coordinator.errors["app"] is TapCoordinator.DeviceDied)
        coordinator.apply(["app": appRoute(volume: 0.4)]) // not retried on every apply
        #expect(recorder.events == ["start app → speakers", "stop app → speakers"])

        try await Task.sleep(for: .milliseconds(120))
        #expect(recorder.events.last == "fail app")
        recorder.failingStarts = []
        try await Task.sleep(for: .milliseconds(400))
        #expect(recorder.events.last == "start app → speakers")
        #expect(coordinator.errors.isEmpty)
    }

    @Test func drainingTapWhoseDeviceDiesIsJustDropped() throws {
        let coordinator = makeCoordinator()
        coordinator.teardownDelay = .seconds(60)
        coordinator.apply(["app": appRoute()])
        let tap = try #require(recorder.sessions.first)
        coordinator.apply([:])
        tap.die()
        #expect(coordinator.activeKeys.isEmpty)
        #expect(coordinator.errors.isEmpty)
    }
}
