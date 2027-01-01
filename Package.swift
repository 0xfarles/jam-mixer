// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "JamMixer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "JamMixerCore", targets: ["JamMixerCore"]),
        .executable(name: "JamMixerApp", targets: ["JamMixerApp"])
    ],
    targets: [
        .target(
            name: "CJamAtomics",
            publicHeadersPath: "include"
        ),
        .target(
            name: "JamMixerCore",
            dependencies: ["CJamAtomics"],
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation")
            ]
        ),
        .executableTarget(
            name: "JamMixerApp",
            dependencies: ["JamMixerCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI")
            ]
        ),
        .testTarget(
            name: "JamMixerCoreTests",
            dependencies: ["JamMixerCore"]
        )
    ]
)
