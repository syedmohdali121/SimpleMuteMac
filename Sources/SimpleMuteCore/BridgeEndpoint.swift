#if canImport(Darwin)
import Darwin
#endif
import Foundation

/// A copy of the extension the app accepts: the unpacked one SimpleMuteMac installs, or a
/// store's, each with its own ID.
public struct ExtensionCopy: Hashable, Sendable {
    public let id: String
    /// How Settings names it: "from a folder", "Edge Add-ons".
    public let name: String
    /// The store's page for it, where there is one.
    public let store: URL?
}

/// Where the app listens for the browser relay: a Unix socket only this user can reach.
public enum BridgeEndpoint {
    public static let hostName = "io.github.syedmohdali121.simplemutemac"

    /// The copy Settings › Install › From a Folder… prepares for the browser's Load unpacked,
    /// pinned by the `key` in its manifest.
    public static let unpacked = ExtensionCopy(id: "geghhhjeichbmidiecodcecehlgndcbp", name: "from a folder", store: nil)
    /// The Microsoft Edge Add-ons copy, whose ID the store assigned.
    public static let edgeAddOns = ExtensionCopy(
        id: "dpmnjppcjnhkegcndjiokmhlefbkadel", name: "Edge Add-ons",
        store: URL(string: "https://microsoftedge.microsoft.com/addons/detail/dpmnjppcjnhkegcndjiokmhlefbkadel"))
    /// The Chrome Web Store copy, whose ID the store assigned; Chrome and Brave install it.
    public static let chromeWebStore = ExtensionCopy(
        id: "neaeglbopppmapihgpgbmmjfhhekiake", name: "Chrome Web Store",
        store: URL(string: "https://chromewebstore.google.com/detail/neaeglbopppmapihgpgbmmjfhhekiake"))

    /// Extensions allowed to reach the app.
    public static let copies = [unpacked, edgeAddOns, chromeWebStore]
    public static var extensionIDs: [String] { copies.map(\.id) }

    /// The copy an origin like "chrome-extension://<id>/" belongs to, or nil if none.
    public static func copy(origin: String) -> ExtensionCopy? {
        copies.first { origin == "chrome-extension://\($0.id)/" }
    }

    public static func isAllowed(origin: String) -> Bool {
        copy(origin: origin) != nil
    }

    public static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/SimpleMuteMac", isDirectory: true)
    }

    public static var socket: URL { directory.appendingPathComponent("bridge.sock") }

    #if canImport(Darwin)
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
    #endif
}

/// What Settings says about the connected extensions: which copy each browser runs, and any
/// browser running more than one copy at once. Copies in one profile each act on every meeting
/// tab; the relay cannot tell profiles apart, so a browser with one copy in each is named too.
public enum ExtensionConnections {
    public struct Connection: Hashable, Sendable {
        public let browser: String
        /// The copy's name, from `ExtensionCopy.name`.
        public let copy: String

        public init(browser: String, copy: String) {
            self.browser = browser
            self.copy = copy
        }
    }

    /// "Microsoft Edge (Edge Add-ons)", once per browser and copy, sorted.
    public static func labels(_ connections: [Connection]) -> [String] {
        Set(connections.map { "\($0.browser) (\($0.copy))" }).sorted()
    }

    /// The browser's name from its executable's path: "Microsoft Edge" from
    /// ".../Microsoft Edge.app/Contents/MacOS/Microsoft Edge". Chrome runs from a temporary
    /// clone of itself, ".../code_sign_clone.XXXX/Google Chrome.app.bundle/Contents/MacOS/...",
    /// which names it too.
    public static func browserName(executable path: String) -> String {
        for component in path.components(separatedBy: "/") {
            for suffix in [".app", ".app.bundle"] where component.hasSuffix(suffix) && component.count > suffix.count {
                return String(component.dropLast(suffix.count))
            }
        }
        return path.isEmpty ? "unknown browser" : path
    }

    /// Browsers with more than one copy connected, sorted.
    public static func doubled(_ connections: [Connection]) -> [String] {
        Dictionary(grouping: connections, by: \.browser)
            .filter { Set($0.value.map(\.copy)).count > 1 }
            .keys.sorted()
    }
}
