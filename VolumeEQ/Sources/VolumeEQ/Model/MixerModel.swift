import AppKit
import AudioDevices
import AudioDSP
import AudioTaps
import CoreAudio
import Observation
import os

enum EqualizerTarget: Hashable {
    /// The EQ of an output device: applies to everything played on it.
    case device(uid: String, name: String)
    case app(bundleID: String, name: String)

    var title: String {
        switch self {
        case .device(_, let name): "\(name) — Output EQ"
        case .app(_, let name): "\(name) — App EQ"
        }
    }

    var name: String {
        switch self {
        case .device(_, let name), .app(_, let name): name
        }
    }

    /// What the equalizer applies to, in a few words.
    var scope: String {
        switch self {
        case .device: "Output EQ · everything on this device"
        case .app: "App EQ"
        }
    }
}

/// What an equalizer editor window edits. The output editor follows the current output device: switching outputs
/// (in the panel, in System Settings, by plugging in headphones) switches the open editor to that device's EQ,
/// spectrum and pan. Each device keeps its own EQ.
enum EditorSubject: Hashable {
    case currentOutput
    case app(bundleID: String, name: String)

    init(_ target: EqualizerTarget) {
        switch target {
        case .device: self = .currentOutput
        case .app(let bundleID, let name): self = .app(bundleID: bundleID, name: name)
        }
    }

    var windowID: String {
        switch self {
        case .currentOutput: "eq.output"
        case .app(let bundleID, _): "eq.app.\(bundleID)"
        }
    }

    /// The target it stands for with this default output; nil = there is no output device.
    func target(defaultOutput: (uid: String, name: String)?) -> EqualizerTarget? {
        switch self {
        case .currentOutput: defaultOutput.map { .device(uid: $0.uid, name: $0.name) }
        case .app(let bundleID, let name): .app(bundleID: bundleID, name: name)
        }
    }
}

private let log = Logger(subsystem: "VolumeEQ", category: "model")

/// The app's single source of truth: mirrors Core Audio state, owns user settings and keeps the
/// process taps in sync with them.
@MainActor
@Observable
final class MixerModel {
    // MARK: Devices
    private(set) var outputDevices: [AudioDevice] = []
    private(set) var inputDevices: [AudioDevice] = []
    private(set) var defaultOutput: AudioDevice?
    private(set) var defaultInput: AudioDevice?
    /// Devices hidden in the menu bar panel's pickers (Settings → Devices), by UID. They keep working.
    private(set) var hiddenOutputDevices: Set<String>
    private(set) var hiddenInputDevices: Set<String>
    /// Hardware volume, or VolumeEQ's software volume for devices without a volume control.
    private(set) var outputVolume: Float = 0
    private(set) var outputMuted = false
    /// The default output has no hardware volume control, so VolumeEQ applies the volume in software.
    private(set) var outputUsesSoftwareVolume = false
    private(set) var inputVolume: Float = 0
    private(set) var inputMuted = false

    // MARK: Apps & settings
    /// Apps shown in the menu: playing now, played recently, or customised.
    private(set) var apps: [AudioApp] = []
    private(set) var appSettings: [String: AppAudioSettings]
    private(set) var deviceSettings: [String: OutputDeviceSettings]
    private(set) var customPresets: [CustomPreset]
    private(set) var tapErrors: [String: String] = [:]
    private(set) var permission: AudioCapturePermission.Status = .unknown

    // MARK: Volume keys
    private(set) var volumeKeysEnabled: Bool
    /// Keep the menu bar panel open while an equalizer editor is open.
    private(set) var keepsPanelOpenWhileEditing: Bool
    private(set) var accessibilityTrusted = VolumeKeyMonitor.isTrusted

    /// Live levels for the UI (separate object, so meter updates don't re-render everything).
    let meters = LevelMeters()

    /// How long an app stays listed after it stops playing.
    static let recentActivityWindow: TimeInterval = 60
    /// Monitor key for the output device's listen-only tap.
    static let outputMonitorKey = "__output__"
    static let silenceMessage =
        "No audio reached VolumeEQ for 5 s, so normal playback was restored. Allow System Audio Recording for VolumeEQ in Privacy & Security, then change a setting to retry."

    @ObservationIgnored private var allApps: [AudioApp] = []
    @ObservationIgnored private var lastActive: [String: Date] = [:]
    @ObservationIgnored private var softwareVolumeDevices: Set<String> = []
    @ObservationIgnored private let coordinator = TapCoordinator()
    /// Listen-only taps that feed the meters while the menu is open (never mute or change audio).
    @ObservationIgnored private let monitors = TapCoordinator()
    /// The processing routes from the last reconcile (which apps/outputs VolumeEQ is processing).
    @ObservationIgnored private var processingRoutes: [String: TapCoordinator.Route] = [:]
    @ObservationIgnored private let store: SettingsStore
    @ObservationIgnored private var systemListeners: [AudioPropertyListener] = []
    /// The visible devices at the last reload (see `deviceListChanged`).
    @ObservationIgnored private var knownDevices: [AudioDevice] = []
    /// Channels of the default output's main stream (see `ProcessTap.Target.processes`).
    @ObservationIgnored private var defaultOutputChannels = 0
    @ObservationIgnored private var volumeListeners: [AudioPropertyListener] = []
    @ObservationIgnored private var processListeners: [AudioObjectID: [AudioPropertyListener]] = [:]
    @ObservationIgnored private var housekeepingTimer: Timer?
    @ObservationIgnored private var meterTimer: Timer?
    @ObservationIgnored private var metersVisible = false
    @ObservationIgnored private var processReloadTask: Task<Void, Never>?
    @ObservationIgnored private var iconCache: [String: NSImage] = [:]
    @ObservationIgnored private var watchdog = SilenceWatchdog()
    @ObservationIgnored private var blockedKeys: Set<String> = []
    @ObservationIgnored private var silenceHints: [String: String] = [:]
    @ObservationIgnored private var watchdogPeaks: [String: AudioProcessor.Meters] = [:]
    @ObservationIgnored private var logPeaks: [String: AudioProcessor.Meters] = [:]
    @ObservationIgnored private var lastWatchdogTick = Date()
    @ObservationIgnored private var lastMeterTick = Date()
    /// Gain the default output's own volume control applies after VolumeEQ's taps (1 for software volume, which is
    /// already applied inside the tap). The output meter is scaled by it so it follows the Output slider and mute.
    @ObservationIgnored private var outputPostGain = StereoLevel(left: 1, right: 1)
    /// Equalizer editors currently on screen; each gets live per-band levels.
    /// Open equalizer editors; `editorTargets` is what they show now.
    @ObservationIgnored private var visibleEditors: Set<EditorSubject> = []

    private var editorTargets: Set<EqualizerTarget> { Set(visibleEditors.compactMap { target(for: $0) }) }
    /// Which processor feeds each open editor's band meters, and with which bands.
    /// Processors whose analyzer runs for an open equalizer editor.
    @ObservationIgnored private var analyzedProcessors: [ObjectIdentifier: AudioProcessor] = [:]
    @ObservationIgnored private var lastLogTick = Date()
    @ObservationIgnored private lazy var volumeKeys = VolumeKeyMonitor { [weak self] key, fine in
        self?.handleVolumeKey(key, fineStep: fine) ?? false
    }
    @ObservationIgnored private let hud = VolumeHUD()

    init(store: SettingsStore = SettingsStore()) {
        self.store = store
        appSettings = store.appSettings
        deviceSettings = store.deviceSettings
        customPresets = store.customPresets
        volumeKeysEnabled = store.volumeKeysEnabled
        keepsPanelOpenWhileEditing = store.keepPanelOpenWhileEditing
        hiddenOutputDevices = store.hiddenOutputDevices
        hiddenInputDevices = store.hiddenInputDevices
    }

    func setKeepsPanelOpenWhileEditing(_ enabled: Bool) {
        keepsPanelOpenWhileEditing = enabled
        store.keepPanelOpenWhileEditing = enabled
    }

    // MARK: Hidden devices

    func isHidden(_ device: AudioDevice, _ direction: AudioDirection) -> Bool {
        (direction == .output ? hiddenOutputDevices : hiddenInputDevices).contains(device.uid)
    }

    func setHidden(_ hidden: Bool, _ device: AudioDevice, _ direction: AudioDirection) {
        switch direction {
        case .output:
            if hidden { hiddenOutputDevices.insert(device.uid) } else { hiddenOutputDevices.remove(device.uid) }
            store.hiddenOutputDevices = hiddenOutputDevices
        case .input:
            if hidden { hiddenInputDevices.insert(device.uid) } else { hiddenInputDevices.remove(device.uid) }
            store.hiddenInputDevices = hiddenInputDevices
        }
    }

    /// The devices a picker in the menu bar panel offers: all but the hidden ones. The device in use (`keeping`) is
    /// always offered, so the picker can show it checked.
    func pickerDevices(_ direction: AudioDirection, keeping uid: String?) -> [AudioDevice] {
        direction == .output
            ? Self.listed(outputDevices, uid: \.uid, hidden: hiddenOutputDevices, keeping: uid)
            : Self.listed(inputDevices, uid: \.uid, hidden: hiddenInputDevices, keeping: uid)
    }

    nonisolated static func listed<Device>(
        _ devices: [Device], uid: KeyPath<Device, String>, hidden: Set<String>, keeping kept: String?
    ) -> [Device] {
        devices.filter { device in
            let uid = device[keyPath: uid]
            return uid == kept || !hidden.contains(uid)
        }
    }

    func start() {
        monitors.teardownDelay = .seconds(15) // reopening the menu soon after reuses them
        installSystemListeners()
        reloadDevices()
        reloadProcesses()
        refreshPermission()
        if volumeKeysEnabled { volumeKeys.start() }

        housekeepingTimer = Self.makeTimer(interval: 5) { [weak self] in self?.housekeeping() }
        scheduleMeterTimer()

        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.flush()
                self?.coordinator.removeAll()
                self?.monitors.removeAll()
            }
        }
        // An editor or Settings closed: save what was changed in it.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.store.flush() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Devices need a moment to come back after wake.
                _ = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    self?.rebuildAudioState(reason: "wake from sleep")
                }
            }
        }
    }

    // MARK: - Device volume

    func setVolume(_ value: Float, direction: AudioDirection) {
        let value = min(max(value, 0), 1)
        if direction == .output, outputUsesSoftwareVolume, let device = defaultOutput {
            updateDeviceSettings(device.uid) {
                $0.softwareVolume = Double(value)
                if value > 0 { $0.softwareMuted = false }
            }
            refreshVolumes()
            return
        }
        guard let device = direction == .output ? defaultOutput : defaultInput else { return }
        try? device.setVolume(value, direction)
        if value > 0, device.isMuted(direction) == true {
            try? device.setMuted(false, direction)
        }
        refreshVolumes()
    }

    func toggleMute(direction: AudioDirection) {
        if direction == .output, outputUsesSoftwareVolume, let device = defaultOutput {
            updateDeviceSettings(device.uid) { $0.softwareMuted.toggle() }
            refreshVolumes()
            return
        }
        guard let device = direction == .output ? defaultOutput : defaultInput else { return }
        try? device.setMuted(!(device.isMuted(direction) ?? false), direction)
        refreshVolumes()
    }

    func canAdjustVolume(_ direction: AudioDirection) -> Bool {
        if direction == .output && outputUsesSoftwareVolume { return true }
        return (direction == .output ? defaultOutput : defaultInput)?.canSetVolume(direction) == true
    }

    func selectDefault(_ device: AudioDevice, direction: AudioDirection) {
        try? AudioSystem.setDefaultDevice(device.id, for: direction == .output ? .output : .input)
        reloadDevices()
    }

    var menuBarSymbol: String {
        if outputMuted || outputVolume == 0 { return "speaker.slash.fill" }
        if outputVolume < 0.34 { return "speaker.wave.1.fill" }
        if outputVolume < 0.67 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    // MARK: - Volume keys

    func setVolumeKeysEnabled(_ enabled: Bool) {
        volumeKeysEnabled = enabled
        store.volumeKeysEnabled = enabled
        if enabled { volumeKeys.start() } else { volumeKeys.stop() }
        accessibilityTrusted = VolumeKeyMonitor.isTrusted
    }

    func openAccessibilitySettings() {
        NSWorkspace.shared.open(VolumeKeyMonitor.accessibilitySettingsURL)
    }

    var volumeKeysActive: Bool { volumeKeys.isRunning }

    /// Volume keys only control VolumeEQ's software volume; devices with a hardware control stay with macOS.
    private func handleVolumeKey(_ key: VolumeKey, fineStep: Bool) -> Bool {
        guard outputUsesSoftwareVolume, let device = defaultOutput else { return false }
        let step: Float = fineStep ? 1 / 64 : 1 / 16
        switch key {
        case .up: setVolume(min(1, (outputVolume / step).rounded() * step + step), direction: .output)
        case .down: setVolume(max(0, (outputVolume / step).rounded() * step - step), direction: .output)
        case .mute: toggleMute(direction: .output)
        }
        hud.show(volume: outputVolume, isMuted: outputMuted, deviceName: device.name)
        return true
    }

    // MARK: - Per-app settings

    func settings(for app: AudioApp) -> AppAudioSettings {
        appSettings[app.bundleID] ?? AppAudioSettings()
    }

    func setVolume(_ volume: Double, for app: AudioApp) {
        // Snap to 100 % so users can easily return to "untouched" (which removes the tap).
        let snapped = abs(volume - 1) < 0.03 ? 1 : volume
        updateSettings(app.bundleID) { $0.volume = snapped }
    }

    func toggleMute(_ app: AudioApp) {
        updateSettings(app.bundleID) { $0.isMuted.toggle() }
    }

    func setBalance(_ balance: Double, for app: AudioApp) {
        setBalance(balance, for: .app(bundleID: app.bundleID, name: app.name))
    }

    /// The balance of an app, or of everything played on an output device.
    func balance(for target: EqualizerTarget) -> Double {
        switch target {
        case .device(let uid, _): deviceSettings[uid]?.balance ?? 0
        case .app(let bundleID, _): appSettings[bundleID]?.balance ?? 0
        }
    }

    func setBalance(_ balance: Double, for target: EqualizerTarget) {
        let value = balance.isFinite ? min(max(balance, -1), 1) : 0
        let snapped = abs(value) < 0.05 ? 0 : value
        switch target {
        case .device(let uid, _): updateDeviceSettings(uid) { $0.balance = snapped }
        case .app(let bundleID, _): updateSettings(bundleID) { $0.balance = snapped }
        }
    }

    func setOutputDevice(_ uid: String?, for app: AudioApp) {
        updateSettings(app.bundleID) { $0.outputDeviceUID = uid }
    }

    func reset(_ app: AudioApp) {
        updateSettings(app.bundleID) { $0 = AppAudioSettings() }
    }

    func resetAllApps() {
        appSettings = [:]
        store.appSettings = appSettings
        blockedKeys.removeAll()
        reconcileTaps()
    }

    func icon(for app: AudioApp) -> NSImage {
        if let cached = iconCache[app.bundleID] { return cached }
        let icon = NSRunningApplication(processIdentifier: app.pid)?.icon
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleID)
                .map { NSWorkspace.shared.icon(forFile: $0.path) }
            ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSImage()
        iconCache[app.bundleID] = icon
        return icon
    }

    // MARK: - Equalizers & presets

    /// The EQ target for the current default output device.
    var defaultOutputTarget: EqualizerTarget? {
        defaultOutput.map { .device(uid: $0.uid, name: $0.name) }
    }

    /// What an editor window edits right now.
    func target(for subject: EditorSubject) -> EqualizerTarget? {
        subject.target(defaultOutput: defaultOutput.map { ($0.uid, $0.name) })
    }

    /// The editor a `volumeeq://equalizer` request asks for: an app's (named as listed, else as installed), or the
    /// current output's.
    func subject(for request: EditorRequest) -> EditorSubject {
        guard let bundleID = request.bundleID else { return .currentOutput }
        let name = allApps.first { $0.bundleID == bundleID }?.name
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
                .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
            ?? bundleID
        return .app(bundleID: bundleID, name: name)
    }

    func equalizer(for target: EqualizerTarget) -> EqualizerSettings {
        switch target {
        case .device(let uid, _): deviceSettings[uid]?.equalizer ?? EqualizerSettings()
        case .app(let bundleID, _): appSettings[bundleID]?.equalizer ?? EqualizerSettings()
        }
    }

    func setEqualizer(_ equalizer: EqualizerSettings, for target: EqualizerTarget) {
        switch target {
        case .device(let uid, _): updateDeviceSettings(uid) { $0.equalizer = equalizer }
        case .app(let bundleID, _): updateSettings(bundleID) { $0.equalizer = equalizer }
        }
    }

    @discardableResult
    func saveCustomPreset(named name: String, from equalizer: EqualizerSettings) -> CustomPreset {
        var stored = equalizer
        stored.presetName = name
        stored.isEnabled = true
        let preset = CustomPreset(name: name, equalizer: stored)
        customPresets.removeAll { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        customPresets.append(preset)
        customPresets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        store.customPresets = customPresets
        return preset
    }

    func deleteCustomPreset(_ preset: CustomPreset) {
        customPresets.removeAll { $0.id == preset.id }
        store.customPresets = customPresets
    }

    // MARK: - Permission

    func refreshPermission() {
        let status = AudioCapturePermission.status
        accessibilityTrusted = VolumeKeyMonitor.isTrusted
        if volumeKeysEnabled && !volumeKeys.isRunning && accessibilityTrusted {
            volumeKeys.start()
        }
        guard status != permission else { return }
        permission = status
        if status == .authorized { blockedKeys.removeAll() }
        reconcileTaps()
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(AudioCapturePermission.settingsURL)
    }

    // MARK: - Meters (single reader of the processors' peak meters)

    /// An equalizer editor window appeared or went away: its band meters need a level source while visible.
    func setEditorVisible(_ subject: EditorSubject, _ visible: Bool) {
        if visible {
            guard visibleEditors.insert(subject).inserted else { return }
        } else {
            guard visibleEditors.remove(subject) != nil else { return }
            syncAnalyzers()
            meters.retainSpectra(editorTargets)
        }
        scheduleMeterTimer()
        reconcileMonitors()
    }

    /// Meters are needed by the menu bar panel or by an open equalizer editor.
    private var metersActive: Bool { metersVisible || !visibleEditors.isEmpty }

    /// The menu bar panel is open: update meters at 30 Hz, otherwise once a second for the watchdog only.
    func setMetersVisible(_ visible: Bool) {
        guard visible != metersVisible else { return }
        metersVisible = visible
        if !visible { meters.clear() }
        scheduleMeterTimer()
        reconcileMonitors()
    }

    /// While the menu is open, every playing app and the output get a level reading: processed ones from their
    /// processing tap, the rest from a listen-only monitor tap.
    private func reconcileMonitors() {
        guard metersActive, permission != .denied, let defaultUID = defaultOutput?.uid else {
            monitors.apply([:])
            return
        }
        let editedDevices = Set(editorTargets.compactMap { target -> String? in
            if case .device(let uid, _) = target { return uid }
            return nil
        })
        let editedApps = Set(editorTargets.compactMap { target -> String? in
            if case .app(let bundleID, _) = target { return bundleID }
            return nil
        })
        var routes: [String: TapCoordinator.Route] = [:]
        if processingRoutes[TapCoordinator.systemKey] == nil,
           metersVisible || editedDevices.contains(defaultUID),
           let ownProcess = AudioProcessList.currentProcessObjectID {
            // Everything headed to the output except VolumeEQ's own (already metered) per-app streams.
            let processed = processingRoutes.values.flatMap(\.target.processIDs)
            routes[Self.outputMonitorKey] = TapCoordinator.Route(
                name: "VolumeEQ Meter Output",
                target: .outputDevice(uid: defaultUID, excluding: [ownProcess] + processed),
                outputDeviceUID: defaultUID,
                mode: .monitor
            )
        }
        for app in allApps where app.isPlaying && processingRoutes[app.bundleID] == nil
            && ((metersVisible && apps.contains { $0.bundleID == app.bundleID }) || editedApps.contains(app.bundleID)) {
            routes[app.bundleID] = TapCoordinator.Route(
                name: "VolumeEQ Meter \(app.name)",
                target: tapTarget(for: app),
                outputDeviceUID: defaultUID,
                mode: .monitor
            )
        }
        // A processing tap replaces its monitor right away (no grace period needed).
        for key in monitors.activeKeys where routes[key] == nil
            && (processingRoutes[key] != nil || (key == Self.outputMonitorKey && processingRoutes[TapCoordinator.systemKey] != nil)) {
            monitors.remove(key)
        }
        monitors.apply(routes)
    }

    private func scheduleMeterTimer() {
        meterTimer?.invalidate()
        meterTimer = Self.makeTimer(interval: metersActive ? 1.0 / 30 : 1) { [weak self] in self?.pollMeters() }
    }

    /// A repeating main-thread timer that also fires while the user drags a slider.
    ///
    /// `Timer.scheduledTimer` only runs in the run loop's default mode; during mouse tracking the main run loop is
    /// in `.eventTracking` mode, which would freeze the meters until the slider is released. `.common` covers both.
    private static func makeTimer(interval: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: true) { _ in
            MainActor.assumeIsolated { action() }
        }
        timer.tolerance = interval * 0.1
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func pollMeters() {
        let readings = coordinator.consumeMeters()
        let monitorReadings = monitors.consumeMeters()
        for (key, reading) in readings {
            watchdogPeaks[key] = (watchdogPeaks[key] ?? .silent).merged(with: reading)
            logPeaks[key] = (logPeaks[key] ?? .silent).merged(with: reading)
        }
        for (key, reading) in monitorReadings {
            logPeaks["monitor " + key] = (logPeaks["monitor " + key] ?? .silent).merged(with: reading)
        }
        let now = Date()
        let meterElapsed = now.timeIntervalSince(lastMeterTick)
        if metersVisible {
            meters.update(displayLevels(readings, monitorReadings), elapsed: meterElapsed)
        }
        if !visibleEditors.isEmpty {
            updateSpectra(elapsed: meterElapsed)
        }
        lastMeterTick = now

        let elapsed = now.timeIntervalSince(lastWatchdogTick)
        if elapsed >= 1 {
            runWatchdog(elapsed: elapsed)
            watchdogPeaks.removeAll()
            lastWatchdogTick = now
        }
        if now.timeIntervalSince(lastLogTick) >= 5 {
            func format(_ level: Float) -> String {
                let decibels = Decibels.fromLinear(Double(level))
                return decibels.isFinite ? String(format: "%.1f", decibels) : "silent"
            }
            for (key, peaks) in logPeaks.sorted(by: { $0.key < $1.key }) {
                log.info("Level \(key, privacy: .public): in \(format(peaks.input), privacy: .public) → out L \(format(peaks.outputLeft), privacy: .public) / R \(format(peaks.outputRight), privacy: .public) dBFS")
            }
            logPeaks.removeAll()
            lastLogTick = now
        }
    }

    /// Feeds each open equalizer editor's spectrum from the taps that carry its audio: the processing tap if there
    /// is one (so it shows the EQ's effect), otherwise a listen-only monitor.
    private func updateSpectra(elapsed: TimeInterval) {
        let sources = syncAnalyzers()
        // One read per processor (reading resets it), shared by every editor it feeds.
        var readings: [ObjectIdentifier: AudioProcessor.Spectrum] = [:]
        for (id, processor) in analyzedProcessors {
            let spectrum = processor.consumeSpectrum()
            if spectrum.left.count == AudioProcessor.analyzerFrequencies.count { readings[id] = spectrum }
        }
        let targets = editorTargets
        meters.retainSpectra(targets) // an output editor that moved to another device drops the old one's display
        for target in targets {
            let processors = sources[target] ?? []
            guard !processors.isEmpty else {
                meters.clearSpectrum(target)
                continue
            }
            let reading = processors.compactMap { readings[ObjectIdentifier($0)] }
                .reduce(AudioProcessor.Spectrum.empty) { $0.merged(with: $1) }
            guard !reading.left.isEmpty else { continue } // the band layout isn't picked up yet
            meters.updateSpectrum(target, reading: reading, frequencies: AudioProcessor.analyzerFrequencies, elapsed: elapsed)
        }
    }

    /// Runs the analyzer on exactly the processors the open editors need; returns them per editor.
    @discardableResult
    private func syncAnalyzers() -> [EqualizerTarget: [AudioProcessor]] {
        var sources: [EqualizerTarget: [AudioProcessor]] = [:]
        var needed: [ObjectIdentifier: AudioProcessor] = [:]
        for target in editorTargets {
            let processors = analyzerProcessors(for: target)
            sources[target] = processors
            for processor in processors { needed[ObjectIdentifier(processor)] = processor }
        }
        for (id, processor) in analyzedProcessors where needed[id] == nil {
            processor.setAnalyzerBands([])
        }
        for (id, processor) in needed where analyzedProcessors[id] == nil {
            processor.setAnalyzerBands(AudioProcessor.analyzerFrequencies, q: AudioProcessor.analyzerQ)
        }
        analyzedProcessors = needed
        return sources
    }

    /// The taps that carry a target's audio. A device: everything else on it (output tap or monitor, only for the
    /// default output) plus every app that has its own tap playing to it.
    private func analyzerProcessors(for target: EqualizerTarget) -> [AudioProcessor] {
        switch target {
        case .device(let uid, _):
            var processors: [AudioProcessor] = []
            if uid == defaultOutput?.uid,
               let processor = coordinator.processor(for: TapCoordinator.systemKey) ?? monitors.processor(for: Self.outputMonitorKey) {
                processors.append(processor)
            }
            for (key, route) in processingRoutes.sorted(by: { $0.key < $1.key })
            where key != TapCoordinator.systemKey && route.outputDeviceUID == uid {
                if let processor = coordinator.processor(for: key) { processors.append(processor) }
            }
            return processors
        case .app(let bundleID, _):
            return [coordinator.processor(for: bundleID) ?? monitors.processor(for: bundleID)].compactMap { $0 }
        }
    }

    /// Per-app levels (processing tap, else monitor) and the output level (loudest of everything playing on the
    /// default output), keyed for `LevelMeters`.
    private func displayLevels(
        _ readings: [String: AudioProcessor.Meters],
        _ monitorReadings: [String: AudioProcessor.Meters]
    ) -> [String: StereoLevel] {
        var display: [String: StereoLevel] = [:]
        for app in apps {
            if let reading = readings[app.bundleID] ?? monitorReadings[app.bundleID] {
                display[app.bundleID] = StereoLevel(left: reading.outputLeft, right: reading.outputRight)
            }
        }
        var output = readings[TapCoordinator.systemKey] ?? monitorReadings[Self.outputMonitorKey]
        for (key, route) in processingRoutes where key != TapCoordinator.systemKey && route.outputDeviceUID == defaultOutput?.uid {
            if let reading = readings[key] { output = (output ?? .silent).merged(with: reading) }
        }
        if let output {
            // Measured before the device's own volume; show what actually reaches the speakers.
            display[TapCoordinator.systemKey] = StereoLevel(
                left: output.outputLeft * outputPostGain.left,
                right: output.outputRight * outputPostGain.right
            )
        }
        return display
    }

    /// Removes taps that receive only silence while their source plays (permission missing), so apps are
    /// never left muted.
    private func runWatchdog(elapsed: TimeInterval) {
        let active = coordinator.activeKeys
        var hints: [String: String] = [:]
        var removed = false
        for key in active {
            let input = watchdogPeaks[key]?.input ?? 0
            guard watchdog.update(key: key, inputPeak: input, sourceIsPlaying: sourceIsPlaying(key), elapsed: elapsed) else {
                continue
            }
            switch permission {
            case .authorized:
                break // genuine digital silence
            case .notDetermined:
                hints[key] = "Waiting for System Audio Recording permission…"
            case .denied, .unknown:
                log.error("Tap \(key, privacy: .public) received only silence; removing it")
                blockedKeys.insert(key)
                watchdog.reset(key)
                coordinator.remove(key)
                removed = true
            }
        }
        watchdog.retain(coordinator.activeKeys)
        silenceHints = hints
        if removed { reconcileTaps() } else { syncTapErrors(extra: [:]) }
    }

    private func sourceIsPlaying(_ key: String) -> Bool {
        if key == TapCoordinator.systemKey {
            return allApps.contains { $0.isPlaying && appSettings[$0.bundleID]?.needsTap != true }
        }
        return allApps.first { $0.bundleID == key }?.isPlaying ?? false
    }

    // MARK: - Core Audio observation

    private func listen(
        _ objectID: AudioObjectID,
        _ address: AudioObjectPropertyAddress,
        _ action: @escaping @MainActor @Sendable (MixerModel) -> Void
    ) -> AudioPropertyListener? {
        try? AudioPropertyListener(objectID: objectID, address: address, queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                action(self)
            }
        }
    }

    private func installSystemListeners() {
        let system = AudioObject.system
        systemListeners = [
            listen(system, AudioObject.address(kAudioHardwarePropertyDevices)) { $0.deviceListChanged() },
            listen(system, AudioObject.address(kAudioHardwarePropertyDefaultOutputDevice)) { $0.reloadDevices() },
            listen(system, AudioObject.address(kAudioHardwarePropertyDefaultInputDevice)) { $0.reloadDevices() },
            listen(system, AudioObject.address(kAudioHardwarePropertyProcessObjectList)) { $0.scheduleProcessReload() },
            listen(system, AudioObject.address(kAudioHardwarePropertyServiceRestarted)) {
                $0.rebuildAudioState(reason: "coreaudiod restarted")
            },
        ].compactMap { $0 }
    }

    /// Throws away every tap and listener and rebuilds from scratch (after sleep or an audio-server restart,
    /// when object IDs may be stale).
    private func rebuildAudioState(reason: String) {
        log.notice("Rebuilding audio state: \(reason, privacy: .public)")
        coordinator.removeAll()
        monitors.removeAll()
        processListeners.removeAll()
        volumeListeners.removeAll()
        installSystemListeners()
        reloadDevices()
        reloadProcesses()
    }

    /// Every tap adds and later removes a private aggregate device. Only a change in the visible devices needs a
    /// reload (and a reconcile of all taps).
    private func deviceListChanged() {
        let devices = AudioSystem.devices()
        guard devices != knownDevices else { return }
        reloadDevices(devices)
    }

    func reloadDevices(_ devices: [AudioDevice] = AudioSystem.devices()) {
        knownDevices = devices
        outputDevices = devices.filter(\.hasOutput)
        inputDevices = devices.filter(\.hasInput)
        softwareVolumeDevices = Set(outputDevices.filter { !$0.canSetVolume(.output) }.map(\.uid))
        let outputID = try? AudioSystem.defaultDeviceID(.output)
        let inputID = try? AudioSystem.defaultDeviceID(.input)
        defaultOutput = outputDevices.first { $0.id == outputID }
        defaultInput = inputDevices.first { $0.id == inputID }
        defaultOutputChannels = defaultOutput.map { AudioDevice.mainOutputStreamChannelCount($0.id) } ?? 0
        migrateLegacySystemEqualizer()
        installVolumeListeners()
        refreshVolumes()
        reconcileTaps()
    }

    private func installVolumeListeners() {
        var listeners: [AudioPropertyListener] = []
        for (device, direction) in [(defaultOutput, AudioDirection.output), (defaultInput, .input)] {
            guard let device else { continue }
            for address in device.volumeAddresses(direction) {
                if let listener = listen(device.id, address, { $0.refreshVolumes() }) {
                    listeners.append(listener)
                }
            }
        }
        volumeListeners = listeners
    }

    private func refreshVolumes() {
        if let device = defaultOutput, softwareVolumeDevices.contains(device.uid) {
            let settings = deviceSettings[device.uid] ?? OutputDeviceSettings()
            outputUsesSoftwareVolume = true
            outputVolume = Float(settings.softwareVolume)
            outputMuted = settings.softwareMuted
        } else {
            outputUsesSoftwareVolume = false
            outputVolume = defaultOutput?.volume(.output) ?? 0
            outputMuted = defaultOutput?.isMuted(.output) ?? false
        }
        if outputUsesSoftwareVolume {
            outputPostGain = StereoLevel(left: 1, right: 1)
        } else if let gain = defaultOutput?.hardwareOutputGain() {
            outputPostGain = StereoLevel(left: gain.left, right: gain.right)
        } else {
            outputPostGain = StereoLevel(left: 1, right: 1)
        }
        inputVolume = defaultInput?.volume(.input) ?? 0
        inputMuted = defaultInput?.isMuted(.input) ?? false
    }

    /// Coalesces bursts of process notifications (apps start several helpers at once).
    private func scheduleProcessReload() {
        processReloadTask?.cancel()
        processReloadTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            self?.reloadProcesses()
        }
    }

    func reloadProcesses() {
        processReloadTask?.cancel()
        let processes = AudioProcessList.all()
        syncProcessListeners(processes.map(\.id))
        allApps = AudioAppResolver.group(processes)
        let now = Date()
        for app in allApps where app.isPlaying {
            lastActive[app.bundleID] = now
        }
        updateVisibleApps()
        reconcileTaps()
    }

    private func syncProcessListeners(_ ids: [AudioObjectID]) {
        let current = Set(ids)
        for id in Array(processListeners.keys) where !current.contains(id) {
            processListeners[id] = nil
        }
        for id in ids where processListeners[id] == nil {
            processListeners[id] = [
                listen(id, AudioObject.address(kAudioProcessPropertyIsRunningOutput)) { $0.scheduleProcessReload() },
                // It moved to another device, which may need another kind of tap (`tapTarget(for:)`).
                listen(id, AudioObject.address(kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput)) {
                    $0.scheduleProcessReload()
                },
            ].compactMap { $0 }
        }
    }

    private func updateVisibleApps() {
        let now = Date()
        let visible = allApps.filter { app in
            app.isPlaying
                || appSettings[app.bundleID]?.isDefault == false
                || lastActive[app.bundleID].map { now.timeIntervalSince($0) < Self.recentActivityWindow } == true
        }
        let next = metersVisible ? Self.keepingPlaces(of: apps, adding: visible, running: allApps) : visible
        if next != apps { apps = next }
    }

    /// The apps to show while the panel is open: channel strips must not move under the pointer. Every app keeps its
    /// place until it quits, even when it would no longer be listed, and new ones go to the end. The next time the
    /// panel opens they are in order again.
    nonisolated static func keepingPlaces(of shown: [AudioApp], adding visible: [AudioApp], running: [AudioApp]) -> [AudioApp] {
        let kept = shown.compactMap { old in running.first { $0.bundleID == old.bundleID } }
        let places = Set(kept.map(\.bundleID))
        return kept + visible.filter { !places.contains($0.bundleID) }
    }

    private func housekeeping() {
        updateVisibleApps()
        refreshPermission()
    }

    // MARK: - Settings persistence

    private func updateSettings(_ bundleID: String, _ mutate: (inout AppAudioSettings) -> Void) {
        var settings = appSettings[bundleID] ?? AppAudioSettings()
        mutate(&settings)
        appSettings[bundleID] = settings.isDefault ? nil : settings
        store.appSettings = appSettings
        blockedKeys.remove(bundleID) // a deliberate change retries a tap the watchdog removed
        reconcileTaps()
    }

    private func updateDeviceSettings(_ uid: String, _ mutate: (inout OutputDeviceSettings) -> Void) {
        var settings = deviceSettings[uid] ?? OutputDeviceSettings()
        mutate(&settings)
        deviceSettings[uid] = settings.isDefault ? nil : settings
        store.deviceSettings = deviceSettings
        blockedKeys.remove(TapCoordinator.systemKey)
        reconcileTaps()
    }

    /// Version 0.1 had one system-wide EQ; it becomes the EQ of the current default output device.
    /// Kept until there is a default output to give it to.
    private func migrateLegacySystemEqualizer() {
        guard let legacy = store.legacySystemEqualizer, let uid = defaultOutput?.uid else { return }
        if deviceSettings[uid]?.equalizer == nil || deviceSettings[uid]?.equalizer == EqualizerSettings() {
            updateDeviceSettings(uid) { $0.equalizer = legacy }
            log.notice("Migrated the system EQ to output device \(uid, privacy: .public)")
        } else {
            log.notice("Dropped the old system EQ: output device \(uid, privacy: .public) already has one")
        }
        store.removeLegacySystemEqualizer()
    }

    /// Writes pending settings now (the panel or a window closed).
    func saveSettings() {
        store.flush()
    }

    // MARK: - Taps

    /// What an output device adds to every stream played on it.
    private struct OutputChain {
        var equalizer: EqualizerSettings?
        var gain = 1.0
        var isMuted = false
        var balance = 0.0
        var needsTap: Bool { equalizer != nil || abs(gain - 1) > 0.001 || isMuted || abs(balance) > 0.001 }
    }

    private func outputChain(for uid: String) -> OutputChain {
        let settings = deviceSettings[uid] ?? OutputDeviceSettings()
        let software = softwareVolumeDevices.contains(uid)
        return OutputChain(
            equalizer: settings.equalizer.isActive ? settings.equalizer : nil,
            gain: software ? settings.softwareVolume : 1,
            isMuted: software && settings.softwareMuted,
            balance: settings.balance
        )
    }

    private func tapTarget(for app: AudioApp) -> ProcessTap.Target {
        .processes(app.processObjectIDs, playingTo: defaultOutput.flatMap {
            app.multichannelSource(defaultOutput: $0.id, uid: $0.uid, channelCount: defaultOutputChannels)
        })
    }

    /// Computes which taps should exist and hands that to the coordinator (which diffs against what runs).
    private func reconcileTaps() {
        guard let defaultUID = defaultOutput?.uid else {
            coordinator.removeAll()
            monitors.removeAll()
            processingRoutes = [:]
            syncTapErrors(extra: [:])
            return
        }
        let availableOutputs = Set(outputDevices.map(\.uid))
        var routes: [String: TapCoordinator.Route] = [:]
        var tappedProcesses: [AudioObjectID] = []
        var extraErrors: [String: String] = [:]

        for app in allApps {
            guard let settings = appSettings[app.bundleID], settings.needsTap else { continue }
            if blockedKeys.contains(app.bundleID) {
                extraErrors[app.bundleID] = Self.silenceMessage
                continue
            }
            let output = settings.outputDeviceUID.flatMap { availableOutputs.contains($0) ? $0 : nil } ?? defaultUID
            // Per-app taps bypass the device tap, so they apply their output device's chain themselves.
            let chain = outputChain(for: output)
            var equalizers: [EqualizerSettings] = []
            if settings.equalizer.isActive { equalizers.append(settings.equalizer) }
            if let deviceEQ = chain.equalizer { equalizers.append(deviceEQ) }
            let balance = ProcessorParameters.combinedBalance(settings.balance, chain.balance)
            routes[app.bundleID] = TapCoordinator.Route(
                name: "VolumeEQ \(app.name)",
                target: tapTarget(for: app),
                outputDeviceUID: output,
                parameters: ProcessorParameters(
                    volume: settings.volume * chain.gain * balance.gain,
                    isMuted: settings.isMuted || chain.isMuted,
                    balance: balance.balance,
                    equalizers: equalizers
                ),
                // Once the app's own settings are gone it sounds like the device chain; keep that while draining.
                drainParameters: ProcessorParameters(
                    volume: chain.gain,
                    isMuted: chain.isMuted,
                    balance: chain.balance,
                    equalizers: chain.equalizer.map { [$0] } ?? []
                )
            )
            tappedProcesses += app.processObjectIDs
        }

        let chain = outputChain(for: defaultUID)
        if chain.needsTap {
            if blockedKeys.contains(TapCoordinator.systemKey) {
                extraErrors[TapCoordinator.systemKey] = Self.silenceMessage
            } else if let ownProcess = AudioProcessList.currentProcessObjectID {
                routes[TapCoordinator.systemKey] = TapCoordinator.Route(
                    name: "VolumeEQ Output",
                    // Only audio headed to this device; excludes ourselves (feedback) and apps with their own tap.
                    target: .outputDevice(uid: defaultUID, excluding: [ownProcess] + tappedProcesses),
                    outputDeviceUID: defaultUID,
                    parameters: ProcessorParameters(
                        volume: chain.gain,
                        isMuted: chain.isMuted,
                        balance: chain.balance,
                        equalizers: chain.equalizer.map { [$0] } ?? []
                    )
                )
            } else {
                extraErrors[TapCoordinator.systemKey] = "Output processing unavailable: VolumeEQ has no audio object yet."
            }
        }

        processingRoutes = permission == .denied ? [:] : routes
        // Never tap without permission: muted-when-tapped apps would go silent.
        if permission == .denied {
            coordinator.removeAll()
            for key in routes.keys {
                extraErrors[key] = "Allow System Audio Recording for VolumeEQ in Privacy & Security."
            }
        } else {
            coordinator.apply(routes)
        }
        syncTapErrors(extra: extraErrors)
        updateVisibleApps()
        reconcileMonitors()
    }

    private func syncTapErrors(extra: [String: String]) {
        var errors = coordinator.errors.mapValues { "\($0)" }
        errors.merge(extra) { current, _ in current }
        errors.merge(silenceHints) { current, _ in current }
        // Keep "blocked" messages visible between reconciles.
        for key in blockedKeys where errors[key] == nil {
            errors[key] = Self.silenceMessage
        }
        if errors != tapErrors { tapErrors = errors }
    }
}
