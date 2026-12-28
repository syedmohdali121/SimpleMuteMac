import Foundation

/// The app's end-to-end test hook (`Sources/SimpleMuteMac/E2E/TestHook.swift`): one JSON
/// command per connection, one JSON reply.
enum Hook {
    static var socketPath: String { NSTemporaryDirectory() + "simplemute-e2e.sock" }

    struct State {
        let raw: [String: Any]
        var muted: Bool { raw["muted"] as? Bool ?? false }
        var inputActive: Bool { raw["inputActive"] as? Bool ?? false }
        var summary: String { raw["summary"] as? String ?? "" }
        var platform: String { raw["platform"] as? String ?? "" }
        /// Still pressing a meeting app's button, or waiting to see what it shows.
        var checking: Bool { raw["checking"] as? Bool ?? false }
        var synced: Bool { raw["synced"] as? Bool ?? false }
        var unconfirmed: [String] { raw["unconfirmed"] as? [String] ?? [] }
        var visible: Bool { raw["visible"] as? Bool ?? false }
        var badge: Bool { raw["badge"] as? Bool ?? false }
        var triggerProblems: [String] { raw["triggerProblems"] as? [String] ?? [] }
        var pid: pid_t { pid_t(raw["pid"] as? Int ?? 0) }
        var singleKey: String { raw["singleKey"] as? String ?? "" }
        var holdToTalk: Bool { raw["holdToTalk"] as? Bool ?? false }
        var shortcut: (keyCode: UInt16, modifiers: UInt32) {
            let s = raw["shortcut"] as? [String: Any] ?? [:]
            return (UInt16(s["keyCode"] as? Int ?? 0), UInt32(s["modifiers"] as? Int ?? 0))
        }
        func capturing(_ uid: String) -> Bool {
            devices.first { $0["uid"] as? String == uid }?["capturing"] as? Bool ?? false
        }
        var devices: [[String: Any]] { raw["devices"] as? [[String: Any]] ?? [] }
        var update: String { raw["update"] as? String ?? "" }
        var updateDetail: String { raw["updateDetail"] as? String ?? "" }
        var updateBadge: Bool { raw["updateBadge"] as? Bool ?? false }
        var installProblem: String { raw["installProblem"] as? String ?? "" }
        var logFile: String { raw["logFile"] as? String ?? "" }
        var lastExport: String { raw["lastExport"] as? String ?? "" }
        var verbose: Bool { raw["verbose"] as? Bool ?? false }
    }

    static func send(_ command: [String: Any]) throws -> State {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw E2EError("socket") }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { raw.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0.prefix(raw.count))) }
        }
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard ok == 0 else { throw E2EError("the app's test hook is not listening (is a --e2e build running?)") }
        var out = try JSONSerialization.data(withJSONObject: command)
        out.append(UInt8(ascii: "\n"))
        _ = out.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
            if data.last == UInt8(ascii: "\n") { break }
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw E2EError("bad reply") }
        if let error = object["error"] as? String { throw E2EError("hook: \(error)") }
        return State(raw: object)
    }

    static func state() throws -> State { try send(["do": "state"]) }
    /// When the last thing that could change the mute was done: silence is measured from
    /// here, so audio that leaked while the change was on its way is counted.
    static var lastAction = Date()
    @discardableResult static func menu() throws -> State { lastAction = Date(); return try send(["do": "menu"]) }
    @discardableResult static func shortcut() throws -> State { lastAction = Date(); return try send(["do": "shortcut"]) }
    static func notify(_ name: String) throws { _ = try send(["do": "notify", "name": name]) }
}

struct E2EError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}
