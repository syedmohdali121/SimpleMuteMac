// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "SimpleMuteMac",
    platforms: [.macOS(.v13)],
    targets: [
        // The muting decisions live here, free of CoreAudio, so they can be tested
        // against devices that misbehave the way real ones do. Also built and tested on
        // Linux, by CI.
        .target(name: "SimpleMuteCore", path: "Sources/SimpleMuteCore"),
        .testTarget(name: "SimpleMuteCoreTests", dependencies: ["SimpleMuteCore"],
                    path: "Tests/SimpleMuteCoreTests"),
    ]
)

#if os(macOS)
package.targets += [
    .executableTarget(name: "SimpleMuteMac", dependencies: ["SimpleMuteCore"], path: "Sources/SimpleMuteMac"),
    // The browser's native-messaging host: relays the extension to the running app.
    .executableTarget(name: "SimpleMuteBridge", dependencies: ["SimpleMuteCore"],
                      path: "Sources/SimpleMuteBridge"),
    // The end-to-end harness (./e2e.sh): drives a --e2e build of the app on this Mac.
    // Never bundled; it needs a microphone, so CI does not run it.
    .executableTarget(name: "SimpleMuteE2E", dependencies: ["SimpleMuteCore"], path: "Tests/E2E/Runner"),
    // Its stand-in for Teams and Zoom.
    .executableTarget(name: "SimpleMuteStandIn", path: "Tests/E2E/StandIn"),
]
#endif
