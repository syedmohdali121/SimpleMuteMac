import Foundation

/// Where the app listens for the browser relay: a Unix socket only this user can reach.
public enum BridgeEndpoint {
    public static let hostName = "io.github.syedmohdali121.simplemutemac"

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SimpleMuteMac", isDirectory: true)
    }

    public static var socket: URL { directory.appendingPathComponent("bridge.sock") }
}
