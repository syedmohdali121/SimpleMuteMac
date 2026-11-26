// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SimpleMuteMac",
    platforms: [.macOS(.v13)],
    targets: [
        // The muting decisions live here, free of CoreAudio, so they can be tested
        // against devices that misbehave the way real ones do.
        .target(name: "SimpleMuteCore", path: "Sources/SimpleMuteCore"),
        .executableTarget(name: "SimpleMuteMac", dependencies: ["SimpleMuteCore"], path: "Sources/SimpleMuteMac"),
        .testTarget(name: "SimpleMuteCoreTests", dependencies: ["SimpleMuteCore"],
                    path: "Tests/SimpleMuteCoreTests"),
    ]
)
