import AudioToolbox
import CoreAudio

public enum AudioDirection: String, Sendable, Hashable, CaseIterable {
    case output
    case input

    public var scope: AudioObjectPropertyScope {
        switch self {
        case .output: kAudioObjectPropertyScopeOutput
        case .input: kAudioObjectPropertyScopeInput
        }
    }
}

public enum TransportType: Sendable, Hashable {
    case builtIn, usb, bluetooth, bluetoothLE, hdmi, displayPort, airPlay, thunderbolt
    case fireWire, pci, avb, aggregate, virtual
    case unknown(UInt32)

    public init(rawValue: UInt32) {
        switch rawValue {
        case kAudioDeviceTransportTypeBuiltIn: self = .builtIn
        case kAudioDeviceTransportTypeUSB: self = .usb
        case kAudioDeviceTransportTypeBluetooth: self = .bluetooth
        case kAudioDeviceTransportTypeBluetoothLE: self = .bluetoothLE
        case kAudioDeviceTransportTypeHDMI: self = .hdmi
        case kAudioDeviceTransportTypeDisplayPort: self = .displayPort
        case kAudioDeviceTransportTypeAirPlay: self = .airPlay
        case kAudioDeviceTransportTypeThunderbolt: self = .thunderbolt
        case kAudioDeviceTransportTypeFireWire: self = .fireWire
        case kAudioDeviceTransportTypePCI: self = .pci
        case kAudioDeviceTransportTypeAVB: self = .avb
        case kAudioDeviceTransportTypeAggregate: self = .aggregate
        case kAudioDeviceTransportTypeVirtual: self = .virtual
        default: self = .unknown(rawValue)
        }
    }

    public var label: String {
        switch self {
        case .builtIn: "Built-in"
        case .usb: "USB"
        case .bluetooth: "Bluetooth"
        case .bluetoothLE: "Bluetooth LE"
        case .hdmi: "HDMI"
        case .displayPort: "DisplayPort"
        case .airPlay: "AirPlay"
        case .thunderbolt: "Thunderbolt"
        case .fireWire: "FireWire"
        case .pci: "PCI"
        case .avb: "AVB"
        case .aggregate: "Aggregate"
        case .virtual: "Virtual"
        case .unknown: "Other"
        }
    }

    /// An SF Symbol name suitable for device pickers.
    public func symbolName(for direction: AudioDirection) -> String {
        switch self {
        case .builtIn: direction == .output ? "laptopcomputer" : "mic"
        case .bluetooth, .bluetoothLE: "headphones"
        case .hdmi, .displayPort: "tv"
        case .airPlay: "airplayaudio"
        case .usb, .thunderbolt, .fireWire, .pci, .avb: "cable.connector"
        case .aggregate: "square.stack.3d.up"
        case .virtual: "waveform"
        case .unknown: direction == .output ? "hifispeaker" : "mic"
        }
    }
}

/// A snapshot of a Core Audio device. Control methods talk to the HAL directly and are cheap to call.
public struct AudioDevice: Identifiable, Hashable, Sendable {
    public let id: AudioObjectID
    public let uid: String
    public let name: String
    public let manufacturer: String
    public let transportType: TransportType
    public let outputChannelCount: Int
    public let inputChannelCount: Int
    public let isHidden: Bool

    public init(id: AudioObjectID) throws {
        self.id = id
        uid = try AudioObject.getString(id, AudioObject.address(kAudioDevicePropertyDeviceUID))
        name = (try? AudioObject.getString(id, AudioObject.address(kAudioObjectPropertyName))) ?? uid
        manufacturer = (try? AudioObject.getString(id, AudioObject.address(kAudioObjectPropertyManufacturer))) ?? ""
        let transport = try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyTransportType), as: UInt32.self)
        transportType = TransportType(rawValue: transport ?? 0)
        outputChannelCount = Self.channelCount(id, .output)
        inputChannelCount = Self.channelCount(id, .input)
        let hidden = try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyIsHidden), as: UInt32.self)
        isHidden = (hidden ?? 0) != 0
    }

    public var hasOutput: Bool { outputChannelCount > 0 }
    public var hasInput: Bool { inputChannelCount > 0 }

    public func channelCount(_ direction: AudioDirection) -> Int {
        direction == .output ? outputChannelCount : inputChannelCount
    }

    /// Total channel count across all streams in `direction`, read from the stream configuration.
    public static func channelCount(_ id: AudioObjectID, _ direction: AudioDirection) -> Int {
        var address = AudioObject.address(kAudioDevicePropertyStreamConfiguration, scope: direction.scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - Volume, mute, balance

extension AudioDevice {
    /// Scalar volume in 0...1, or nil if the device has no volume control in that direction.
    ///
    /// Prefers the "virtual main volume" (what the macOS Sound menu uses), then a main-element control,
    /// then the average of per-channel controls.
    public func volume(_ direction: AudioDirection) -> Float? {
        let scope = direction.scope
        if let value = serviceFloat(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope) {
            return value
        }
        let main = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope)
        if AudioObject.has(id, main), let value = try? AudioObject.get(id, main, as: Float32.self) {
            return value
        }
        let values = channelElements(direction).compactMap { channel -> Float32? in
            let address = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: channel)
            guard AudioObject.has(id, address) else { return nil }
            return try? AudioObject.get(id, address, as: Float32.self)
        }
        return values.isEmpty ? nil : values.reduce(0, +) / Float(values.count)
    }

    public func canSetVolume(_ direction: AudioDirection) -> Bool {
        let scope = direction.scope
        if serviceIsSettable(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope) { return true }
        if AudioObject.isSettable(id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope)) { return true }
        return channelElements(direction).contains {
            AudioObject.isSettable(id, AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: $0))
        }
    }

    public func setVolume(_ volume: Float, _ direction: AudioDirection) throws {
        let value = min(max(volume, 0), 1)
        let scope = direction.scope
        if try setServiceFloat(kAudioHardwareServiceDeviceProperty_VirtualMainVolume, scope: scope, value: value) {
            return
        }
        let main = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope)
        if AudioObject.isSettable(id, main) {
            try AudioObject.set(id, main, to: value)
            return
        }
        var didSet = false
        for channel in channelElements(direction) {
            let address = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: scope, element: channel)
            guard AudioObject.isSettable(id, address) else { continue }
            try AudioObject.set(id, address, to: value)
            didSet = true
        }
        if !didSet {
            throw CoreAudioError(kAudioHardwareUnsupportedOperationError, operation: "Set volume on \(name)")
        }
    }

    /// Mute state, or nil if the device has no mute control in that direction.
    public func isMuted(_ direction: AudioDirection) -> Bool? {
        let address = AudioObject.address(kAudioDevicePropertyMute, scope: direction.scope)
        guard AudioObject.has(id, address), let value = try? AudioObject.get(id, address, as: UInt32.self) else {
            return nil
        }
        return value != 0
    }

    public func setMuted(_ muted: Bool, _ direction: AudioDirection) throws {
        let flag: UInt32 = muted ? 1 : 0
        let main = AudioObject.address(kAudioDevicePropertyMute, scope: direction.scope)
        if AudioObject.isSettable(id, main) {
            try AudioObject.set(id, main, to: flag)
            return
        }
        var didSet = false
        for channel in channelElements(direction) {
            let address = AudioObject.address(kAudioDevicePropertyMute, scope: direction.scope, element: channel)
            guard AudioObject.isSettable(id, address) else { continue }
            try AudioObject.set(id, address, to: flag)
            didSet = true
        }
        if !didSet {
            throw CoreAudioError(kAudioHardwareUnsupportedOperationError, operation: "Set mute on \(name)")
        }
    }

    /// Output stereo balance in -1 (left) ... +1 (right), or nil if unsupported.
    public var balance: Float? {
        serviceFloat(kAudioHardwareServiceDeviceProperty_VirtualMainBalance, scope: kAudioObjectPropertyScopeOutput)
            .map { $0 * 2 - 1 }
    }

    public func setBalance(_ balance: Float) throws {
        let value = (min(max(balance, -1), 1) + 1) / 2
        let didSet = try setServiceFloat(
            kAudioHardwareServiceDeviceProperty_VirtualMainBalance, scope: kAudioObjectPropertyScopeOutput, value: value
        )
        if !didSet {
            throw CoreAudioError(kAudioHardwareUnsupportedOperationError, operation: "Set balance on \(name)")
        }
    }

    /// The gain the device's own volume control and mute apply to everything played on it, as linear factors per
    /// channel (1 = unchanged, 0 = silent). nil if the device has no hardware volume control.
    ///
    /// This is applied inside the device, after any process tap, so meters that measure in a tap must be scaled by it
    /// to show what actually reaches the speakers.
    public func hardwareOutputGain() -> (left: Float, right: Float)? {
        if isMuted(.output) == true { return (0, 0) }
        func gain(_ element: AudioObjectPropertyElement) -> Float? {
            let scalar = AudioObject.address(kAudioDevicePropertyVolumeScalar, scope: kAudioObjectPropertyScopeOutput, element: element)
            if AudioObject.has(id, scalar), let value = try? AudioObject.get(id, scalar, as: Float32.self), value <= 0 {
                return 0 // bottom of the range: silent, whatever the dB floor says
            }
            let decibels = AudioObject.address(kAudioDevicePropertyVolumeDecibels, scope: kAudioObjectPropertyScopeOutput, element: element)
            guard AudioObject.has(id, decibels), let value = try? AudioObject.get(id, decibels, as: Float32.self) else {
                return nil
            }
            return value.isFinite ? powf(10, value / 20) : 0
        }
        let main = gain(kAudioObjectPropertyElementMain)
        let left = gain(1), right = gain(2)
        switch (main, left, right) {
        case let (main?, left?, right?): return (main * left, main * right)
        case let (main?, _, _): return (main, main)
        case let (nil, left?, right?): return (left, right)
        case let (nil, left?, nil): return (left, left)
        default: return nil
        }
    }

    /// Volume addresses the HAL exposes so callers can listen for changes (main element plus channels).
    public func volumeAddresses(_ direction: AudioDirection) -> [AudioObjectPropertyAddress] {
        let elements = [kAudioObjectPropertyElementMain] + channelElements(direction)
        let selectors = [kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute]
        return selectors.flatMap { selector in
            elements.map { AudioObject.address(selector, scope: direction.scope, element: $0) }
        }
        .filter { AudioObject.has(id, $0) }
    }

    private func channelElements(_ direction: AudioDirection) -> [AudioObjectPropertyElement] {
        let count = channelCount(direction)
        return count > 0 ? (1...count).map { AudioObjectPropertyElement($0) } : []
    }

    // The "virtual main" volume/balance selectors come from AudioToolbox's AudioHardwareService.h. Since
    // macOS 10.11 the HAL serves them through the regular AudioObject API (the AudioHardwareService*
    // functions are deprecated). They are what the macOS Sound menu and volume keys drive.
    private func serviceFloat(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> Float32? {
        let address = AudioObject.address(selector, scope: scope)
        guard AudioObject.has(id, address) else { return nil }
        return try? AudioObject.get(id, address, as: Float32.self)
    }

    private func serviceIsSettable(_ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope) -> Bool {
        let address = AudioObject.address(selector, scope: scope)
        return AudioObject.has(id, address) && AudioObject.isSettable(id, address)
    }

    private func setServiceFloat(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        value: Float32
    ) throws -> Bool {
        guard serviceIsSettable(selector, scope: scope) else { return false }
        try AudioObject.set(id, AudioObject.address(selector, scope: scope), to: value)
        return true
    }
}

// MARK: - Sample rate

extension AudioDevice {
    public var nominalSampleRate: Double? {
        try? AudioObject.get(id, AudioObject.address(kAudioDevicePropertyNominalSampleRate), as: Float64.self)
    }

    /// Common sample rates the device supports.
    public var availableSampleRates: [Double] {
        let ranges = (try? AudioObject.getArray(
            id, AudioObject.address(kAudioDevicePropertyAvailableNominalSampleRates), of: AudioValueRange.self
        )) ?? []
        let common: [Double] = [8_000, 11_025, 16_000, 22_050, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000]
        return common.filter { rate in ranges.contains { $0.mMinimum <= rate && rate <= $0.mMaximum } }
    }

    public func setNominalSampleRate(_ rate: Double) throws {
        try AudioObject.set(id, AudioObject.address(kAudioDevicePropertyNominalSampleRate), to: Float64(rate))
    }
}
