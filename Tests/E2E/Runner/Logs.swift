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

        // Named as the app names its logs, so they count as its own; `notes.log` does not.
        func owned(_ day: Int) -> URL { dir.appendingPathComponent(String(format: "SimpleMuteMac-2026-01-%02d_00-00-00-1.log", day)) }
        // A launch in two parts: the first, last written before the span, holds its launch line.
        let seeded = owned(9)
        let seededPart2 = dir.appendingPathComponent(seeded.deletingPathExtension().lastPathComponent + "-part2.log")
        let foreign = dir.appendingPathComponent("notes.log")
        let work = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("simplemute-e2e-logs-\(getpid())")
        // Verbose logging under the harness is held in memory by the app, never in your settings.
        defer {
            for file in [seeded, seededPart2, foreign, work] { try? fm.removeItem(at: file) }
            _ = try? Hook.send(["do": "setVerbose", "on": false])
        }

        // Retention: the folder holds only the file in use, plus what is seeded here.
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".log") && name != current.lastPathComponent {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        let now = Date()
        let old = owned(1)
        try Data("x\n".utf8).write(to: old)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-8 * 24 * 3600)], ofItemAtPath: old.path)
        // The file in use counts as a full 5 MB part: 5 + 7 + 7 fits in 20 MB, a third 7 does not.
        let big = (2...4).map(owned)
        for (index, file) in big.enumerated() {
            try Data(count: 7_000_000).write(to: file)
            try fm.setAttributes([.modificationDate: now.addingTimeInterval(-60 * Double(index + 1))], ofItemAtPath: file.path)
        }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSxxx"
        try "\(stamp.string(from: now.addingTimeInterval(-60))) e2e: not the app's own file\n".write(to: foreign, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-9 * 24 * 3600)], ofItemAtPath: foreign.path)
        _ = try Hook.send(["do": "pruneLogs"])
        c.expect(!fm.fileExists(atPath: old.path), "a log 8 days old was kept")
        c.expect(fm.fileExists(atPath: big[0].path) && fm.fileExists(atPath: big[1].path), "recent logs under the cap were deleted")
        c.expect(!fm.fileExists(atPath: big[2].path), "the oldest log over the 20 MB cap was kept")
        c.expect(fm.fileExists(atPath: current.path), "the log in use was deleted")
        c.expect(fm.fileExists(atPath: foreign.path), "a file the app did not write was deleted")
        for file in big { try? fm.removeItem(at: file) }
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: foreign.path)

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

        // Export: only the last hour, whole entries, the launch's start as context, redacted.
        let earlier = stamp.string(from: now.addingTimeInterval(-2 * 3600))
        let recent = stamp.string(from: now.addingTimeInterval(-30 * 60))
        let listing = stamp.string(from: now.addingTimeInterval(-2 * 3600 + 1))
        let between = stamp.string(from: now.addingTimeInterval(-90 * 60))
        try "\(earlier) ===== SimpleMuteMac e2e seeded launch\n\(listing) snapshot (launch): e2e seeded listing\n    [1] Mic\n"
            .write(to: seeded, atomically: true, encoding: .utf8)
        try fm.setAttributes([.modificationDate: now.addingTimeInterval(-2 * 3600)], ofItemAtPath: seeded.path)
        try "\(between) e2e: part two, before the span\n\(recent) e2e: half an hour ago\n    [1] its second line\n"
            .write(to: seededPart2, atomically: true, encoding: .utf8)
        // The short name is taken out only from three characters on (LogRedactor).
        let user = NSUserName().count >= 3 ? NSUserName() : "Anne-Marie"
        let marker = "e2e: export marker \(home)/Library/x, Anne-Marie's AirPods, AirPods de \(user), AC-3C-0B-12-34-56"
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
        func read(_ name: String) -> String? { try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) }
        guard let log = read("log.txt"), let summary = read("summary.txt")
        else { return c.expect(false, "the zip does not hold log.txt and summary.txt") }
        let context = read("context.txt") ?? ""
        c.expect(log.contains("e2e: export marker ~/Library/x, …'s AirPods, AirPods de …, BT-"),
                 "the marker is missing or not redacted: \(log.split(separator: "\n").first { $0.contains("export marker") } ?? "missing")")
        c.expect(!(log + summary + context).contains(home) && !log.contains("AC-3C"), "the home folder or an address is in the export")
        c.expect(log.contains("e2e: half an hour ago\n    [1] its second line"), "an entry in the window is missing or cut")
        c.expect(!log.contains("e2e seeded launch") && context.contains("===== SimpleMuteMac e2e seeded launch")
                 && context.contains("e2e seeded listing\n    [1] Mic") && !context.contains("part two"),
                 "context.txt does not hold the launch line and full listing from the launch's first part: \(context)")
        c.expect(!log.contains("not the app's own file"), "a file the app did not write was exported")
        let first = LogWindow.entries(log).map(\.time).min() ?? .distantPast
        c.expect(first >= now.addingTimeInterval(-3600 - 5), "the export starts before the last hour")
        // On a line the app wrote, not one this test did.
        let written = log.split(separator: "\n").first { $0.contains("e2e: export marker") } ?? ""
        c.expect(written.range(of: "^\\d{4}-\\d{2}-\\d{2} \\d{2}:\\d{2}:\\d{2}\\.\\d{3}[+-]\\d{2}:\\d{2} ", options: .regularExpression) != nil,
                 "the app's log lines carry no UTC offset: \(written)")
        // Whatever label follows: a capture change can rightly mark it superseded.
        c.expect(log.contains("snapshot (diagnostics"), "the export's own reading is not in log.txt")
        c.expect(summary.contains("Asked for: Last hour") && summary.contains("Found: ")
                 && summary.contains("snapshot (diagnostics"), "the summary is incomplete")
        c.note("export: \(LogWindow.entries(log).count) entries, \(log.utf8.count / 1024) KB; context \(LogWindow.entries(context).count)")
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
