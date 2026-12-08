import AudioDevices
import AudioDSP
import CoreAudio
import Foundation

/// Captures audio from a set of processes with a Core Audio process tap, runs it through an `AudioProcessor`
/// and plays the result on an output device.
///
/// Signal flow:
///
///     app process ──(muted at source)──✕
///          │
///          └─ CATapDescription (stereo mixdown, mutedWhenTapped)
///                 │
///          private aggregate device  [main sub-device = output device, sub-tap = our tap]
///                 │  IOProc: tap input → AudioProcessor → device output
///                 ▼
///           output device
///
/// Requires macOS 14.2+ and the "System Audio Recording" permission (`NSAudioCaptureUsageDescription`).
/// Taps and private aggregate devices are destroyed automatically if the process exits or crashes,
/// so tapped apps are never left muted.
public final class ProcessTap: @unchecked Sendable {
    public enum Target: Hashable, Sendable {
        /// Tap only these process objects (per-app control).
        case processes([AudioObjectID])
        /// Tap everything except these process objects, whatever device it plays to.
        case allProcesses(excluding: [AudioObjectID])
        /// Tap only audio headed to one output device (stereo mixdown), except these process objects.
        /// Used for per-device EQ and software volume; apps playing to other devices are left alone.
        case outputDevice(uid: String, excluding: [AudioObjectID])
    }

    public enum Mode: Hashable, Sendable {
        /// Mute the source and play the processed audio on the output device.
        case process
        /// Listen only: the source keeps playing untouched; the tap just feeds the processor's level meters.
        case monitor
    }

    public let name: String
    public let mode: Mode
    public let processor: AudioProcessor
    public private(set) var target: Target
    public let outputDeviceUID: String
    public private(set) var isRunning = false
    public private(set) var sampleRate: Double = 0

    private let tapUUID = UUID()
    private var tapID = AudioObject.unknown
    private var aggregateID = AudioObject.unknown
    private var ioProcID: AudioDeviceIOProcID?
    private var sampleRateListener: AudioPropertyListener?
    /// The output device's own rate: the aggregate doesn't always re-notify when its main sub-device changes.
    private var deviceSampleRateListener: AudioPropertyListener?
    /// The HAL rejected the device-scoped monitor tap, so a global one runs instead (see `createTap`).
    private var usesGlobalFallback = false
    private var aliveListeners: [AudioPropertyListener] = []

    /// Called on the main queue when the output device or the tap's aggregate stops being alive while the tap runs
    /// (a device that dies without leaving the device list would otherwise keep its apps muted). The tap has
    /// already stopped, so the apps are audible again.
    public var onDeviceDied: (@MainActor @Sendable () -> Void)?

    /// The output device's own object ID while the tap runs.
    private var outputDeviceID = AudioObject.unknown

    /// - Parameter outputDeviceUID: where processed audio plays (`.process`), or just the clock device (`.monitor`).
    public init(
        name: String,
        target: Target,
        outputDeviceUID: String,
        processor: AudioProcessor,
        mode: Mode = .process
    ) {
        self.name = name
        self.mode = mode
        self.target = target
        self.outputDeviceUID = outputDeviceUID
        self.processor = processor
    }

    deinit { stop() }

    public func start() throws {
        guard !isRunning else { return }
        do {
            try createTap()
            try createAggregateDevice()
            try startIO()
            isRunning = true
        } catch {
            stop()
            throw error
        }
    }

    /// Stops I/O and destroys the aggregate device and tap. The tapped processes become audible again.
    public func stop() {
        sampleRateListener?.invalidate()
        sampleRateListener = nil
        deviceSampleRateListener?.invalidate()
        deviceSampleRateListener = nil
        aliveListeners.forEach { $0.invalidate() }
        aliveListeners = []
        outputDeviceID = AudioObject.unknown
        if let ioProcID, aggregateID != AudioObject.unknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != AudioObject.unknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObject.unknown
        }
        if tapID != AudioObject.unknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObject.unknown
        }
        isRunning = false
    }

    /// Changes which processes are tapped without rebuilding the device (for example when a browser
    /// spawns a new helper process). Throws if the HAL rejects the update; callers can then restart.
    public func updateTarget(_ requested: Target) throws {
        var newTarget = requested
        if usesGlobalFallback, case .outputDevice(_, let excluded) = requested {
            newTarget = .allProcesses(excluding: excluded) // don't ask again for what the HAL rejected
        }
        guard newTarget != target else { return }
        guard tapID != AudioObject.unknown else {
            target = newTarget
            return
        }
        let description = makeDescription(for: newTarget)
        var address = AudioObject.address(kAudioTapPropertyDescription)
        var reference = Unmanaged.passUnretained(description)
        let status = withExtendedLifetime(description) {
            AudioObjectSetPropertyData(
                tapID, &address, 0, nil, UInt32(MemoryLayout<Unmanaged<CATapDescription>>.size), &reference
            )
        }
        try CoreAudioError.check(status, "Update tap \(name)")
        target = newTarget
    }

    // MARK: - Setup

    private func makeDescription(for target: Target) -> CATapDescription {
        let description = switch target {
        case .processes(let ids): CATapDescription(stereoMixdownOfProcesses: ids)
        case .allProcesses(let excluded): CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        case .outputDevice(let uid, let excluded): CATapDescription(excludingProcesses: excluded, deviceUID: uid, stream: 0)
        }
        if case .outputDevice = target {
            description.isMixdown = true
            description.isMono = false
        }
        description.uuid = tapUUID
        description.name = name
        description.isPrivate = true
        description.muteBehavior = mode == .process ? .mutedWhenTapped : .unmuted
        return description
    }

    private func createTap() throws {
        var id = AudioObject.unknown
        var status = AudioHardwareCreateProcessTap(makeDescription(for: target), &id)
        if status != noErr, mode == .monitor, case .outputDevice(_, let excluded) = target {
            // A listen-only meter may fall back to a global tap. A processing tap must not: it would mute apps
            // playing to other devices and replay them here, so it fails instead.
            tapLog.error("Device monitor \(self.name, privacy: .public) failed (\(status.fourCharCode, privacy: .public)); using a global tap")
            target = .allProcesses(excluding: excluded)
            usesGlobalFallback = true
            status = AudioHardwareCreateProcessTap(makeDescription(for: target), &id)
        }
        try CoreAudioError.check(status, "Create tap \(name)")
        tapID = id
    }

    private func createAggregateDevice() throws {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: AudioSystem.internalDeviceUIDPrefix + tapUUID.uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputDeviceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputDeviceUID],
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                    // The tapped app may be clocked by a different device than the one we play to.
                    kAudioSubTapDriftCompensationKey: true,
                ],
            ],
        ]
        var id = AudioObject.unknown
        try CoreAudioError.check(
            AudioHardwareCreateAggregateDevice(description as CFDictionary, &id),
            "Create aggregate device for \(name)"
        )
        aggregateID = id
    }

    private func startIO() throws {
        let rate = try? AudioObject.get(
            aggregateID, AudioObject.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self
        )
        sampleRate = rate ?? 48_000
        processor.setSampleRate(sampleRate)

        // The aggregate's input lists the output device's own input streams (a headset's microphone, if any) before
        // the tap's stream.
        let inputScope = AudioObject.address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        let aggregateInputs = (try? AudioObject.getArray(aggregateID, inputScope, of: AudioStreamID.self))?.count ?? 0
        // Only the system object and this one device are asked: enumerating all devices here (other taps'
        // aggregates included, some mid-restart) blocked the main thread in coreaudiod.
        outputDeviceID = AudioSystem.deviceID(uid: outputDeviceUID) ?? AudioObject.unknown
        let deviceInputs = outputDeviceID == AudioObject.unknown ? 0
            : (try? AudioObject.getArray(outputDeviceID, inputScope, of: AudioStreamID.self))?.count ?? 0
        let firstTapStream = min(deviceInputs, max(0, aggregateInputs - 1))
        let bridge = StereoBufferBridge(firstInputBuffer: firstTapStream)
        tapLog.info("Tap \(self.name, privacy: .public): \(aggregateInputs) input streams, tap from #\(firstTapStream)")
        let processor = self.processor
        let writesOutput = mode == .process

        var procID: AudioDeviceIOProcID?
        try CoreAudioError.check(
            // A nil queue makes the HAL call the block directly on its real-time I/O thread.
            AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, input, _, output, _ in
                bridge.render(input: input, output: output, processor: processor, writesOutput: writesOutput)
            },
            "Create IOProc for \(name)"
        )
        ioProcID = procID
        if firstTapStream > 0, let procID {
            // The IOProc doesn't need the device's own inputs. (This doesn't stop the HAL from running them: the orange
            // microphone indicator still shows while the aggregate runs. See TODO.md.)
            let status = Self.enableInputStreams(from: firstTapStream, on: aggregateID, for: procID)
            if status != noErr {
                tapLog.error("Tap \(self.name, privacy: .public): input stream usage not set (\(status.fourCharCode, privacy: .public))")
            }
        }
        try CoreAudioError.check(AudioDeviceStart(aggregateID, procID), "Start aggregate device for \(name)")

        // Keep the EQ tuned when the output device switches sample rate (for example 44.1 → 48 kHz). Listen on the
        // aggregate and on the output device itself: the aggregate doesn't always re-notify.
        let rateAddress = AudioObject.address(kAudioDevicePropertyNominalSampleRate)
        do {
            sampleRateListener = try AudioPropertyListener(objectID: aggregateID, address: rateAddress, queue: .main) {
                [weak self] in self?.sampleRateChanged()
            }
            if outputDeviceID != AudioObject.unknown {
                deviceSampleRateListener = try AudioPropertyListener(objectID: outputDeviceID, address: rateAddress, queue: .main) {
                    [weak self] in self?.sampleRateChanged()
                }
            }
        } catch {
            tapLog.error("Tap \(self.name, privacy: .public): no sample-rate listener: \(String(describing: error), privacy: .public)")
        }
        for object in [aggregateID, outputDeviceID] where object != AudioObject.unknown {
            if let listener = try? AudioPropertyListener(
                objectID: object, address: AudioObject.address(kAudioDevicePropertyDeviceIsAlive), queue: .main,
                handler: { [weak self] in self?.aliveChanged() }
            ) {
                aliveListeners.append(listener)
            }
        }
    }

    private func aliveChanged() {
        guard isRunning else { return }
        let address = AudioObject.address(kAudioDevicePropertyDeviceIsAlive)
        let dead = [aggregateID, outputDeviceID].contains { object in
            // An object that can no longer be read is gone too.
            object != AudioObject.unknown && ((try? AudioObject.get(object, address, as: UInt32.self)) ?? 0) == 0
        }
        guard dead else { return }
        tapLog.error("Tap \(self.name, privacy: .public): \(self.outputDeviceUID, privacy: .public) is no longer alive; stopping")
        stop()
        let onDeviceDied = onDeviceDied
        MainActor.assumeIsolated { onDeviceDied?() }
    }

    /// Turns `procID`'s input streams on `device` off below index `first` and on from there.
    private static func enableInputStreams(
        from first: Int, on device: AudioObjectID, for procID: AudioDeviceIOProcID
    ) -> OSStatus {
        var address = AudioObject.address(kAudioDevicePropertyIOProcStreamUsage, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        var status = AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size)
        guard status == noErr else { return status }
        let header = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn) ?? 16
        let byteCount = max(Int(size), MemoryLayout<AudioHardwareIOProcStreamUsage>.size)
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: byteCount, alignment: MemoryLayout<AudioHardwareIOProcStreamUsage>.alignment
        )
        defer { raw.deallocate() }
        raw.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
        let usage = raw.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
        usage.pointee.mIOProc = unsafeBitCast(procID, to: UnsafeMutableRawPointer.self)
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, raw)
        guard status == noErr else { return status }
        let streams = min(Int(usage.pointee.mNumberStreams), (Int(size) - header) / MemoryLayout<UInt32>.size)
        let isOn = (raw + header).assumingMemoryBound(to: UInt32.self)
        for index in 0..<max(0, streams) {
            isOn[index] = index >= first ? 1 : 0
        }
        return AudioObjectSetPropertyData(device, &address, 0, nil, size, raw)
    }

    private func sampleRateChanged() {
        guard aggregateID != AudioObject.unknown,
              let rate = try? AudioObject.get(
                  aggregateID, AudioObject.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self
              ),
              rate > 0, rate != sampleRate
        else { return }
        tapLog.notice("Tap \(self.name, privacy: .public): sample rate \(Int(self.sampleRate)) → \(Int(rate)) Hz")
        sampleRate = rate
        processor.setSampleRate(rate)
    }
}
