// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MidiSynth",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "MidiSynth",
            path: "Sources/MidiSynth",
            linkerSettings: [
                .linkedFramework("CoreMIDI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AudioToolbox"),
            ]
        )
    ],
    swiftLanguageModes: [.v5]
)
