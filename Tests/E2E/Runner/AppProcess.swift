import Darwin
import Foundation
import SimpleMuteCore

/// Starting, quitting and killing the --e2e build, and reading what it logged.
enum AppProcess {
    static var bundle = "dist/e2e/SimpleMuteMac.app"
    /// Whether the app is to look for the stand-ins rather than Teams and Zoom. From its launch
    /// on, so that it never touches a real meeting.
    static var standIns = true
    /// Where the app under test logs: its own folder, never the user's logs.
    static let logs = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("dist/e2e/logs", isDirectory: true)

    /// Launched as a person would (`open`), so it is its own responsible process for macOS
    /// permissions, with the hook switched on.
    static func launch(_ path: String = bundle, env: [String: String] = [:]) throws -> Hook.State {
        unlink(Hook.socketPath)
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var env = env
        if standIns { env["SIMPLEMUTE_STANDINS"] = "1" }
        let extra = env.sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        open.arguments = ["-n", "--env", "SIMPLEMUTE_E2E=1", "--env", "SIMPLEMUTE_LOG_DIR=\(logs.path)"] + extra + [path]
        try open.run()
        open.waitUntilExit()
        guard let state = wait(10, { try? Hook.state() }) else { throw E2EError("the app did not come up") }
        return state
    }

    static func running() -> Hook.State? { try? Hook.state() }

    static func signal(_ pid: pid_t, _ sig: Int32) -> Bool {
        guard Darwin.kill(pid, sig) == 0 else { return false }
        return wait(10, { Darwin.kill(pid, 0) != 0 ? true : nil }) ?? false
    }

    /// Lines the app logged since `mark` (a time from `logMark()`), from every launch since.
    static func logMark() -> Date { Date() }

    static func logSince(_ mark: Date) -> [String] {
        logEntries(since: mark).flatMap { $0.text.split(separator: "\n").map(String.init) }
    }

    static func logEntries(since mark: Date) -> [LogWindow.Entry] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let texts = ((try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: keys)) ?? [])
            .filter { $0.pathExtension == "log" }
            .filter { ((try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantFuture) >= mark.addingTimeInterval(-1) }
            .compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        // Stamped to the millisecond, so the mark is too.
        return LogWindow.cut(texts, from: mark.addingTimeInterval(-0.001), to: .distantFuture)
    }

    /// CPU time the process has used, in seconds.
    static func cpuSeconds(_ pid: pid_t) -> Double? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard result == 0 else { return nil }
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticks = Double(info.ri_user_time + info.ri_system_time)
        return ticks * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }
}

/// Polls until `check` gives a value, for at most `seconds`.
func wait<T>(_ seconds: TimeInterval, every step: TimeInterval = 0.05, _ check: () -> T?) -> T? {
    let end = Date().addingTimeInterval(seconds)
    repeat {
        if let value = check() { return value }
        Thread.sleep(forTimeInterval: step)
    } while Date() < end
    return check()
}

func waitFor(_ seconds: TimeInterval, _ condition: () -> Bool) -> Bool {
    wait(seconds) { condition() ? true : nil } ?? false
}
