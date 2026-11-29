import Foundation

#if !E2E
enum TestHook {
    static let isActive = false
}
#else

/// The end-to-end harness's way in: compiled only into `./build.sh --e2e`, and listening only
/// when launched with `SIMPLEMUTE_E2E=1`. One JSON command per connection, one JSON reply,
/// on a socket in this user's temporary folder that only this user can open.
enum TestHook {
    static var socketPath: String { NSTemporaryDirectory() + "simplemute-e2e.sock" }
    static let isActive = ProcessInfo.processInfo.environment["SIMPLEMUTE_E2E"] == "1"

    static func start(_ handle: @escaping ([String: Any]) -> [String: Any]) {
        guard isActive else { return }
        let path = socketPath
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return Log.write("e2e: socket failed") }
        var addr = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { close(fd); return Log.write("e2e: path too long") }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
        }
        let old = umask(0o177)
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        umask(old)
        guard bound == 0, listen(fd, 4) == 0 else { close(fd); return Log.write("e2e: bind failed") }
        Log.write("e2e: test hook listening")
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else { continue }
                serve(client, handle)
            }
        }
    }

    private static func serve(_ client: Int32, _ handle: @escaping ([String: Any]) -> [String: Any]) {
        defer { close(client) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while !data.contains(UInt8(ascii: "\n")) && data.count < 65536 {
            let n = read(client, &buffer, buffer.count)
            guard n > 0 else { break }
            data.append(buffer, count: n)
        }
        let line = data.split(separator: UInt8(ascii: "\n")).first.map(Data.init) ?? Data()
        let command = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
        let reply = DispatchQueue.main.sync { handle(command) }
        guard var out = try? JSONSerialization.data(withJSONObject: reply, options: [.sortedKeys]) else { return }
        out.append(UInt8(ascii: "\n"))
        _ = out.withUnsafeBytes { write(client, $0.baseAddress, $0.count) }
    }
}
#endif
