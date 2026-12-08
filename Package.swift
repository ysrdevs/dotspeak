// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dotspeak",
    // The Mac's own speech recognition, which does all the listening, came with macOS 26.
    platforms: [.macOS("26.0")],
    targets: [
        .executableTarget(
            name: "Dotspeak",
            path: "Sources/Dotspeak",
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Speech"),
            ]
        ),
    ]
)
