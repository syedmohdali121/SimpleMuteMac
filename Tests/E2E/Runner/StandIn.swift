import Foundation

/// Teams or Zoom, stood in for by a small app of our own (`Tests/E2E/StandIn`): the same control,
/// behaving as measured on the real one, with no window to see and nothing coming to the front.
/// `./e2e.sh --real` uses the real apps.
final class StandIn {
    /// Those in a meeting, the last joined at the end.
    private(set) static var inMeeting: [StandIn] = []
    static func inMeeting(_ name: String) -> StandIn? { inMeeting.last { $0.name == name } }

    let name: String
    private let process = Process(), input = Pipe(), output = Pipe()
    private var kind: String { name.lowercased() }

    init(_ name: String) throws {
        self.name = name
        let app = "dist/e2e/standins/\(name.lowercased()).app"
        process.executableURL = URL(fileURLWithPath: app + "/Contents/MacOS/SimpleMuteStandIn")
        process.arguments = [name.lowercased()]
        process.standardInput = input
        process.standardOutput = output
        // One that has quit is an answer missing, not the end of the run.
        signal(SIGPIPE, SIG_IGN)
        do { try process.run() } catch { throw E2EError("no stand-in for \(name) at \(app): run ./e2e.sh, which builds it") }
    }

    func join() throws {
        guard send(["do": "join"])["shows"] != nil else { throw E2EError("the stand-in for \(name) did not start") }
        Self.inMeeting.append(self)
        try setBehind(false)
    }

    /// Out of the meeting, and quit.
    func leave() {
        _ = send(["do": "leave"])
        Self.inMeeting.removeAll { $0 === self }
        try? Self.inMeeting.last?.setBehind(false)
        try? input.fileHandleForWriting.close()
        if !waitFor(2, { !self.process.isRunning }) { kill(process.processIdentifier, SIGKILL) }
    }

    /// What its control says; nil when it is in no meeting.
    var muted: Bool? { send(["do": "state"])["shows"] as? Bool }
    /// Its own mute, pressed by the user. `muting`: it mutes the device itself as well.
    func press(muting device: Bool = false) -> Bool { send(["do": "press", "device": device])["shows"] != nil }

    /// Behind another app the label is up to 1.2 s late, and the app allows for that.
    func setBehind(_ behind: Bool) throws {
        if name == "Teams" { _ = send(["do": "label", "after": behind ? 1.2 : 0.05]) }
        _ = try Hook.send(["do": "standInFront"].merging(behind ? [:] : ["name": kind]) { $1 })
    }

    /// No longer follows the microphone by itself.
    func stopFollowing() { _ = send(["do": "stopFollowing"]) }

    /// Empty when it does not answer within 3 s: it is then killed, and what follows fails.
    private func send(_ command: [String: Any]) -> [String: Any] {
        guard process.isRunning, var line = try? JSONSerialization.data(withJSONObject: command) else { return [:] }
        line.append(UInt8(ascii: "\n"))
        guard (try? input.fileHandleForWriting.write(contentsOf: line)) != nil else { return [:] }
        var reply = Data(), buffer = [UInt8](repeating: 0, count: 1024)
        let pipe = output.fileHandleForReading.fileDescriptor, end = Date().addingTimeInterval(3)
        while reply.last != UInt8(ascii: "\n") {
            var ready = pollfd(fd: pipe, events: Int16(POLLIN), revents: 0)
            let count = poll(&ready, 1, Int32(max(0, end.timeIntervalSinceNow) * 1000)) > 0 ? read(pipe, &buffer, buffer.count) : -1
            guard count > 0 else {
                kill(process.processIdentifier, SIGKILL)
                return [:]
            }
            reply.append(buffer, count: count)
        }
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }
}
