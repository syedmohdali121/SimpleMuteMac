import Darwin
import Foundation

/// Where the app listens for the browser relay: a Unix socket only this user can reach.
public enum BridgeEndpoint {
    public static let hostName = "io.github.syedmohdali121.simplemutemac"

    /// Extensions allowed to reach the app: the unpacked one, pinned by the `key` in its
    /// manifest, and each store's copy, whose ID the store assigns.
    public static let extensionIDs = [
        "geghhhjeichbmidiecodcecehlgndcbp", // Load unpacked
        "dpmnjppcjnhkegcndjiokmhlefbkadel", // Microsoft Edge Add-ons
    ]

    public static func isAllowed(origin: String) -> Bool {
        extensionIDs.contains { origin == "chrome-extension://\($0)/" }
    }

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SimpleMuteMac", isDirectory: true)
    }

    public static var socket: URL { directory.appendingPathComponent("bridge.sock") }

    /// The executable at the other end of a connected Unix socket, run by this user, or nil.
    /// Read through the connection's audit token, so a process that has since exited and
    /// had its PID reused is never mistaken for the one that connected.
    public static func peerExecutable(of fd: Int32) -> String? {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return nil }
        var token = audit_token_t()
        var size = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &size) == 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath_audittoken(&token, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
    }
}
