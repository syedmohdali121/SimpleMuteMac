import Foundation
import SimpleMuteCore

/// The zip a problem report asks for:
/// - `summary.txt`: what the app and Mac are set up as, and every input device as read
///   for this export;
/// - `log.txt`: the log entries from the span of time chosen, from every launch in it;
/// - `context.txt`, when a launch began before that span: its launch line and the last
///   full device listing before the span, so a call that started earlier has its start.
///
/// All of it goes through one `LogRedactor`, so a Bluetooth address has the same alias in
/// every file. Saved in the logs folder under Reports, the last few only: Downloads and
/// the Desktop would ask for a permission the app has no other use for.
enum Diagnostics {
    static let reports = Log.directory.appendingPathComponent("Reports", isDirectory: true)
    private static let kept = 5
    private static let prefix = "SimpleMuteMac-diagnostics-"

    struct Report: Equatable {
        let zip: URL
        /// What the log in it covers, for Settings to show.
        let coverage: String
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Builds the zip off the main thread; `completion` runs on the main thread. `devices`
    /// is the reading taken for this export, already in the log.
    static func export(window: DiagnosticsWindow, summary: String, devices: [SnapshotFormat.Device],
                       appMuted: Bool, completion: @escaping (Result<Report, Error>) -> Void) {
        let now = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try build(window: window, summary: summary, devices: devices, appMuted: appMuted, now: now)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A new issue with the version filled in and a note on attaching the zip, if there is one.
    static func issue(zip: URL?) -> URL {
        let attach = zip.map {
            "Diagnostics: drag `\($0.lastPathComponent)` (Settings › Troubleshooting › Show Zip) into this box. "
                + "It holds device names, mute states, settings and times from the span you chose; your home "
                + "folder, your name and Bluetooth addresses are taken out where they can be found. "
                + "Issues are public: look it over first."
        } ?? "The diagnostics could not be saved. The logs are in ~/Library/Logs/SimpleMuteMac; "
            + "look a file over before attaching it."
        let body = """
            **What happened?**


            **When?** (date and time, as near as you can)


            **What did you expect?**


            ---
            SimpleMuteMac \(AppInfo.versionString), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)

            \(attach)
            """
        var components = URLComponents(url: AppInfo.newIssue, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "body", value: body)]
        return components.url ?? AppInfo.newIssue
    }

    /// `UTC+05:30`: the offset, not the zone's name, which says where you live.
    static func utcOffset(at date: Date = Date()) -> String {
        let seconds = TimeZone.current.secondsFromGMT(for: date)
        return String(format: "UTC%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3600, abs(seconds) % 3600 / 60)
    }

    private static func build(window: DiagnosticsWindow, summary: String, devices: [SnapshotFormat.Device],
                              appMuted: Bool, now: Date) throws -> Report {
        Log.flush()
        let manager = FileManager.default
        let start = window.start(now: now)
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        // A file last written before the window began has nothing in it.
        let files = Log.ownFiles(keys: keys).filter {
            ((try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantFuture) >= start
        }
        // The parts of a launch together, in order, so its context is found in its first part.
        var launches: [String: [(part: Int, text: String)]] = [:]
        var unreadable: [String] = []
        for file in files {
            guard let name = LogFiles.parse(file.lastPathComponent) else { continue }
            do {
                let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
                launches[name.launch, default: []].append((name.part, text))
            } catch {
                unreadable.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let texts = launches.values.map { $0.sorted { $0.part < $1.part }.map(\.text).joined(separator: "\n") }
        let entries = LogWindow.cut(texts, from: start, to: now)
        let context = texts.flatMap { LogWindow.context($0, before: start) }.sorted { $0.time < $1.time }

        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm"
        let from = window == .everything ? (entries.first?.time ?? now) : start
        let coverage = "\(stamp.string(from: from)) to \(stamp.string(from: now)) (\(utcOffset(at: now))), "
            + "\(entries.count) entries"
        var header = "Covers: \(window.title), \(coverage)\n"
        if !unreadable.isEmpty {
            header += "Could not be read, so not included:\n" + unreadable.map { "  \($0)\n" }.joined()
        }
        let reading = "Input devices, read for this export:\n" + SnapshotFormat.render(reason: "for this export", appMuted: appMuted, devices: devices, full: true)
        let log = entries.isEmpty
            ? "Nothing was logged in this span.\n"
            : entries.map(\.text).joined(separator: "\n") + "\n"

        let name = prefix + {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            return f.string(from: now)
        }()
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = staging.appendingPathComponent(name, isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let redactor = Log.makeRedactor()
        func save(_ text: String, _ file: String) throws {
            try redactor.redact(text).write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try save(header + "\n" + summary + "\n" + reading + "\n", "summary.txt")
        try save(log, "log.txt")
        if !context.isEmpty {
            try save("From before the span: each launch's first line, and its last listing of every device.\n\n"
                     + context.map(\.text).joined(separator: "\n") + "\n", "context.txt")
        }

        try manager.createDirectory(at: reports, withIntermediateDirectories: true)
        let zip = reports.appendingPathComponent(name + ".zip")
        try? manager.removeItem(at: zip)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", folder.path, zip.path]
        ditto.standardOutput = FileHandle.nullDevice
        ditto.standardError = FileHandle.nullDevice
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0, manager.fileExists(atPath: zip.path) else {
            throw Failure("The diagnostics could not be zipped (ditto exited with \(ditto.terminationStatus)).")
        }
        pruneReports()
        return Report(zip: zip, coverage: coverage)
    }

    private static func pruneReports() {
        let manager = FileManager.default
        let zips = ((try? manager.contentsOfDirectory(atPath: reports.path)) ?? [])
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".zip") }
            .sorted(by: >)
        for name in zips.dropFirst(kept) {
            try? manager.removeItem(at: reports.appendingPathComponent(name))
        }
    }
}
