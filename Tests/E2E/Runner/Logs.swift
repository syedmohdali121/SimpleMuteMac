import Foundation
import SimpleMuteCore

/// The log as a report needs it: one file per launch in the folder it was given, old and
/// oversized history pruned without touching the file in use, one-line snapshots unless
/// verbose logging is on, and a diagnostics zip that holds only the span asked for, whole
/// entries, with the home folder and the owner's name taken out.
extension Scenarios {
    static func logs(_ c: Context) throws {
        let fm = FileManager.default
        let dir = AppProcess.logs
        let home = fm.homeDirectoryForCurrentUser.path
        var state = try c.state
        let current = URL(fileURLWithPath: state.logFile)
        c.expect(current.deletingLastPathComponent().resolvingSymlinksInPath().path == dir.resolvingSymlinksInPath().path,
                 "the app logs to \(current.path), not to the folder it was given")
        c.expect(current.lastPathComponent.hasPrefix("SimpleMuteMac-") && current.lastPathComponent.hasSuffix("-\(state.pid).log"),
                 "the log file \(current.lastPathComponent) is not named for this launch")

        let seeded = dir.appendingPathComponent("SimpleMuteMac-e2e-seeded.log")
        let work = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("simplemute-e2e-logs-\(getpid())")
        defer {
            try? fm.removeItem(at: seeded)
            try? fm.removeItem(at: work)
            _ = try? Hook.send(["do": "setVerbose", "on": false])
        }

        // Retention: the folder holds only the file in use, plus what is seeded here.
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".log") && name != current.lastPathComponent {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        let now = Date()
        let old = dir.appendingPathComponent("SimpleMuteMac-e2e-old.log")
        try Data("x\n".utf8).write(to: old)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 24 * 3600)], ofItemAtPath: old.path)
        let big = (1...3).map { dir.appendingPathComponent("SimpleMuteMac-e2e-big\($0).log") }
        for (index, file) in big.enumerated() {
            try Data(count: 8_000_000).write(to: file)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-60 * Double(index + 1))], ofItemAtPath: file.path)
        }
        _ = try Hook.send(["do": "pruneLogs"])
        c.expect(!fm.fileExists(atPath: old.path), "a log 8 days old was kept")
        c.expect(fm.fileExists(atPath: big[0].path) && fm.fileExists(atPath: big[1].path), "recent logs under the cap were deleted")
        c.expect(!fm.fileExists(atPath: big[2].path), "the oldest log over the 20 MB cap was kept")
        c.expect(fm.fileExists(atPath: current.path), "the log in use was deleted")
        for file in big { try? fm.removeItem(at: file) }

        // Snapshots: one line, then every device once verbose is on.
        _ = try Hook.send(["do": "setVerbose", "on": false])
        Thread.sleep(forTimeInterval: 1)
        let compact = try snapshot(after: "mute")
        c.expect(compact?.split(separator: "\n").count == 1,
                 "a snapshot after a mute is not one line: \(compact ?? "none written")")
        try Hook.menu()
        state = try Hook.send(["do": "setVerbose", "on": true])
        c.expect(state.verbose, "verbose logging did not switch on")
        Thread.sleep(forTimeInterval: 1)
        let full = try snapshot(after: "mute")
        let devices = state.devices.count
        c.expect(full?.split(separator: "\n").count == devices + 1,
                 "with verbose logging, a snapshot does not list all \(devices) devices: \(full ?? "none written")")
        try Hook.menu()
        _ = try Hook.send(["do": "setVerbose", "on": false])

        // Export: only the last hour, whole entries, redacted.
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let earlier = stamp.string(from: now.addingTimeInterval(-2 * 3600))
        let recent = stamp.string(from: now.addingTimeInterval(-30 * 60))
        try "\(earlier) e2e: two hours ago\n\(recent) e2e: half an hour ago\n    [1] its second line\n"
            .write(to: seeded, atomically: true, encoding: .utf8)
        let marker = "e2e: export marker \(home)/Library/x, Syed's AirPods"
        _ = try Hook.send(["do": "log", "message": marker])
        _ = try Hook.send(["do": "exportDiagnostics", "window": "lastHour"])
        guard let zip = wait(15, { () -> String? in
            let path = (try? Hook.state().lastExport) ?? ""
            return path.isEmpty ? nil : path
        }) else { return c.expect(false, "no diagnostics zip within 15 s") }
        guard !zip.hasPrefix("failed") else { return c.expect(false, "the export \(zip)") }
        c.expect(URL(fileURLWithPath: zip).deletingLastPathComponent().lastPathComponent == "Reports",
                 "the zip was not saved under Reports: \(zip)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip, work.path]
        try ditto.run()
        ditto.waitUntilExit()
        let folder = work.appendingPathComponent(URL(fileURLWithPath: zip).deletingPathExtension().lastPathComponent)
        guard let log = try? String(contentsOf: folder.appendingPathComponent("log.txt"), encoding: .utf8),
              let summary = try? String(contentsOf: folder.appendingPathComponent("summary.txt"), encoding: .utf8)
        else { return c.expect(false, "the zip does not hold log.txt and summary.txt") }
        c.expect(log.contains("e2e: export marker ~/Library/x, …'s AirPods"), "the marker is missing or not redacted")
        c.expect(!log.contains(home) && !summary.contains(home), "the home folder is in the export")
        c.expect(log.contains("e2e: half an hour ago\n    [1] its second line"), "an entry in the window is missing or cut")
        c.expect(!log.contains("two hours ago"), "an entry from before the window is in the export")
        let first = LogWindow.entries(log).map(\.time).min() ?? .distantPast
        c.expect(first >= now.addingTimeInterval(-3600 - 5), "the export starts before the last hour")
        c.expect(summary.contains("Covers: Last hour") && summary.contains("Input devices:"), "the summary is incomplete")
        c.note("export: \(LogWindow.entries(log).count) entries, \(log.utf8.count / 1024) KB")
    }

    /// Mutes through the menu and returns the snapshot written after it.
    private static func snapshot(after action: String) throws -> String? {
        let mark = AppProcess.logMark()
        try Hook.menu()
        return wait(4) {
            AppProcess.logEntries(since: mark).first { $0.text.contains("snapshot (after \(action))") }?.text
        }
    }
}
