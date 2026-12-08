// swift-tools-version: 6.0
import PackageDescription

// VolumeEQKit — the audio engine behind VolumeEQ.
//
//  AudioDevices  Core Audio HAL: devices, default devices, volume / mute / balance, sample rate, listeners.
//  AudioDSP      Real-time-safe DSP: biquad EQ (RBJ cookbook), presets, gain smoothing, soft limiter.
//  AudioTaps     Per-app audio: process discovery, Core Audio process taps, aggregate devices, IOProcs.
//  volumectl     Command-line tool to exercise the engine without the UI.
let package = Package(
    name: "VolumeEQKit",
    platforms: [.macOS("14.2")], // Core Audio process taps require macOS 14.2+
    products: [
        .library(name: "AudioDevices", targets: ["AudioDevices"]),
        .library(name: "AudioDSP", targets: ["AudioDSP"]),
        .library(name: "AudioTaps", targets: ["AudioTaps"]),
        .executable(name: "volumectl", targets: ["volumectl"]),
    ],
    targets: [
        .target(
            name: "AudioDevices",
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox")]
        ),
        .target(name: "AudioDSP"),
        .target(
            name: "AudioTaps",
            dependencies: ["AudioDevices", "AudioDSP"],
            linkerSettings: [.linkedFramework("CoreAudio"), .linkedFramework("AppKit")]
        ),
        .executableTarget(
            name: "volumectl",
            dependencies: ["AudioDevices", "AudioDSP", "AudioTaps"]
        ),
        .testTarget(name: "AudioDSPTests", dependencies: ["AudioDSP"]),
        .testTarget(name: "AudioDevicesTests", dependencies: ["AudioDevices"]),
        .testTarget(name: "AudioTapsTests", dependencies: ["AudioTaps", "AudioDSP"]),
    ],
    swiftLanguageModes: [.v6]
)
