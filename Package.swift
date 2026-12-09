// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dotspeak",
    // The Mac's own speech recognition, which does all the listening, came with macOS 26.
    platforms: [.macOS("26.0")],
    targets: [
        // Catches what Objective-C raises, which Swift cannot.
        .target(name: "Caught", path: "Sources/Caught", publicHeadersPath: "include"),
        .executableTarget(
            name: "Dotspeak",
            dependencies: ["Caught"],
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
