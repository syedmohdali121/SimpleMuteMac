import Darwin
import Foundation
import SimpleMuteCore

/// The app's end of the browser bridge: a Unix socket in the user's Application Support
/// folder that only this user can open, and that only accepts the relay bundled with this
/// app (`SimpleMuteBridge`), which browsers start for the SimpleMuteMac extension.
///
/// Messages are native-messaging frames carrying JSON objects. Everything runs on one
/// private queue; callbacks arrive on the main queue.
final class BrowserBridge {
    final class Connection {
        let id: Int
        fileprivate let fd: Int32
        fileprivate var decoder = NativeFraming.Decoder()
        fileprivate var source: DispatchSourceRead?
        /// From the relay's first message: the extension's origin and the browser's path.
        fileprivate(set) var origin = ""
        fileprivate(set) var browser = ""

        fileprivate init(id: Int, fd: Int32) {
            self.id = id
            self.fd = fd
        }
    }

    var onMessage: ((_ connection: Int, _ browser: String, _ message: [String: Any]) -> Void)?
    var onClose: ((_ connection: Int) -> Void)?

    private let queue = DispatchQueue(label: "io.github.syedmohdali121.simplemutemac.bridge")
    private var listener: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var nextID = 1
    /// The relay this app ships, the only program allowed to connect.
    private let relayPath = Bundle.main.bundleURL
        .appendingPathComponent("Contents/MacOS/SimpleMuteBridge").resolvingSymlinksInPath().path

    func start() {
        queue.async { [weak self] in self?.listen() }
    }

    func send(_ message: [String: Any], to id: Int) {
        guard let json = try? JSONSerialization.data(withJSONObject: message) else { return }
        queue.async { [weak self] in
            guard let connection = self?.connections[id] else { return }
            let framed = NativeFraming.frame(json)
            let ok = framed.withUnsafeBytes { raw -> Bool in
                var offset = 0
                while offset < raw.count {
                    let written = write(connection.fd, raw.baseAddress! + offset, raw.count - offset)
                    if written <= 0 { return false }
                    offset += written
                }
                return true
            }
            if !ok { self?.close(connection, "write failed") }
        }
    }

    // MARK: - Listening

    private func listen() {
        let directory = BridgeEndpoint.directory
        let path = BridgeEndpoint.socket.path
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        } catch {
            Log.write("bridge: cannot prepare \(directory.path): \(error)")
            return
        }
        // Only this app ever creates it, and only one copy runs: anything there is stale.
        unlink(path)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            Log.write("bridge: socket path too long (\(path.utf8.count) bytes), browser sync unavailable")
            return
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
        }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return Log.write("bridge: socket() failed, errno \(errno)") }
        // The socket file takes the process umask at bind; none but this user may open it.
        let previous = umask(0o177)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(previous)
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            Log.write("bridge: cannot listen on \(path), errno \(errno)")
            Darwin.close(fd)
            return
        }
        chmod(path, 0o600)
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        listener = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptAll() }
        source.resume()
        acceptSource = source
        Log.write("bridge: listening")
    }

    private func acceptAll() {
        while true {
            let fd = accept(listener, nil, nil)
            guard fd >= 0 else { return }
            guard let refusal = refusal(of: fd) else {
                open(fd)
                continue
            }
            Log.write("bridge: refused a connection: \(refusal)")
            Darwin.close(fd)
        }
    }

    /// Why a peer may not talk to the app, or nil when it is this app's relay run by this
    /// user. The socket's permissions already keep other users out; this keeps out other
    /// programs of this user that would pose as the extension.
    private func refusal(of fd: Int32) -> String? {
        var uid: uid_t = 0, gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else { return "another user" }
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout<pid_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else {
            return "no peer process"
        }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return "peer path unknown" }
        let peer = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath().path
        return peer == relayPath ? nil : "not the bundled relay (\(peer))"
    }

    // MARK: - Connections

    private func open(_ fd: Int32) {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let connection = Connection(id: nextID, fd: fd)
        nextID += 1
        connections[connection.id] = connection
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self, weak connection] in
            guard let self, let connection else { return }
            self.read(connection)
        }
        source.resume()
        connection.source = source
    }

    private func read(_ connection: Connection) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        let count = Darwin.read(connection.fd, &buffer, buffer.count)
        if count == 0 { return close(connection, "closed") }
        if count < 0 {
            if errno == EAGAIN || errno == EINTR { return }
            return close(connection, "read failed, errno \(errno)")
        }
        let frames: [Data]
        do {
            frames = try connection.decoder.feed(Data(buffer[0..<count]))
        } catch {
            return close(connection, "broken framing (\(error))")
        }
        for frame in frames {
            guard let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
                  let type = object["type"] as? String else {
                return close(connection, "a message that is not a JSON object with a type")
            }
            if type == "relay" {
                connection.origin = object["origin"] as? String ?? ""
                connection.browser = object["browser"] as? String ?? ""
                Log.write("bridge: connection \(connection.id) from \(Self.browserName(connection.browser)), "
                          + "origin \(connection.origin)")
                continue
            }
            let id = connection.id
            let browser = Self.browserName(connection.browser)
            DispatchQueue.main.async { [weak self] in self?.onMessage?(id, browser, object) }
        }
    }

    private func close(_ connection: Connection, _ why: String) {
        guard connections.removeValue(forKey: connection.id) != nil else { return }
        connection.source?.cancel()
        Darwin.close(connection.fd)
        Log.write("bridge: connection \(connection.id) ended: \(why)")
        let id = connection.id
        DispatchQueue.main.async { [weak self] in self?.onClose?(id) }
    }

    /// "Microsoft Edge" from ".../Microsoft Edge.app/Contents/MacOS/Microsoft Edge".
    static func browserName(_ path: String) -> String {
        let app = path.components(separatedBy: "/").first { $0.hasSuffix(".app") }
        return app.map { String($0.dropLast(4)) } ?? (path.isEmpty ? "unknown browser" : path)
    }
}
