// swift-tools-version: 6.0
import PackageDescription

// SwiftPM build of the VolumeEQ menu bar app. Works with just the Command Line Tools:
//   swift build && swift run VolumeEQ          (unbundled, for quick iteration)
//   ../scripts/bundle-app.sh                   (signed VolumeEQ.app — use this for permission testing)
// With Xcode installed you can instead generate VolumeEQ.xcodeproj from project.yml (see README).

// Embed Info.plist in the binary so even unbundled builds carry NSAudioCaptureUsageDescription.
let infoPlist = Context.packageDirectory + "/Resources/Info.plist"

let package = Package(
    name: "VolumeEQ",
    platforms: [.macOS("14.2")],
    products: [
        .executable(name: "VolumeEQ", targets: ["VolumeEQ"]),
    ],
    dependencies: [
        .package(path: "../VolumeEQKit"),
    ],
    targets: [
        .executableTarget(
            name: "VolumeEQ",
            dependencies: [
                .product(name: "AudioDevices", package: "VolumeEQKit"),
                .product(name: "AudioDSP", package: "VolumeEQKit"),
                .product(name: "AudioTaps", package: "VolumeEQKit"),
            ],
            path: "Sources/VolumeEQ",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist", "-Xlinker", infoPlist]),
            ]
        ),
        .testTarget(name: "VolumeEQTests", dependencies: ["VolumeEQ"], path: "Tests/VolumeEQTests"),
    ],
    swiftLanguageModes: [.v6]
)
