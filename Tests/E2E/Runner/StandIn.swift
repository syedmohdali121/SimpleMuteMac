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
        if !waitFor(2, { !self.process.isRunning }) { process.terminate() }
    }

    /// What its control says; nil when it is in no meeting.
    var muted: Bool? { send(["do": "state"])["shows"] as? Bool }
    /// Its own mute, pressed by the user.
    func press() -> Bool { send(["do": "press"])["shows"] != nil }

    /// Behind another app the label is up to 1.2 s late, and the app allows for that.
    func setBehind(_ behind: Bool) throws {
        if name == "Teams" { _ = send(["do": "label", "after": behind ? 1.0 : 0.05]) }
        _ = try Hook.send(["do": "standIns", "on": true].merging(behind ? [:] : ["front": kind]) { $1 })
    }

    private func send(_ command: [String: Any]) -> [String: Any] {
        guard process.isRunning, var line = try? JSONSerialization.data(withJSONObject: command) else { return [:] }
        line.append(UInt8(ascii: "\n"))
        guard (try? input.fileHandleForWriting.write(contentsOf: line)) != nil else { return [:] }
        var reply = Data()
        while reply.last != UInt8(ascii: "\n") {
            let more = output.fileHandleForReading.availableData
            if more.isEmpty { return [:] }
            reply.append(more)
        }
        return (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    }
}
