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

    /// Builds the zip off the main thread; `completion` runs on the main thread. `start` was
    /// fixed when it was asked for; `reading` is the one taken for this export, already in
    /// the log, or nil if it did not come in time.
    static func export(window: DiagnosticsWindow, start: Date, summary: String, reading: SnapshotFormat.Reading?,
                       completion: @escaping (Result<Report, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try build(window: window, start: start, summary: summary, reading: reading) }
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

    /// `2026-11-30 20:42 UTC+05:30`: local time with its own offset, not the zone's name,
    /// which says where you live. Each time its own: the two ends of an hour can differ.
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let seconds = TimeZone.current.secondsFromGMT(for: date)
        return formatter.string(from: date)
            + String(format: " UTC%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds) / 3600, abs(seconds) % 3600 / 60)
    }

    private static func build(window: DiagnosticsWindow, start: Date, summary: String,
                              reading: SnapshotFormat.Reading?) throws -> Report {
        Log.flush()
        // With a reading, a second on: a line is stamped to the millisecond, rounded, and the
        // reading's own line can carry a time just after this moment. Without one, no later:
        // a reading that came after all must not turn up in a zip that says it did not.
        let end = Date().addingTimeInterval(reading == nil ? 0 : 1)
        let manager = FileManager.default
        var problems: [String] = []
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files: [URL]
        do { files = try Log.ownFiles(keys: keys) } catch {
            files = []
            problems.append("the logs folder could not be listed: \(error.localizedDescription)")
        }
        // Every part of a launch together, in order: an earlier part, last written before the
        // span, still holds the launch line the context needs.
        var launches: [String: [(part: Int, url: URL)]] = [:]
        for file in files {
            guard let name = LogFiles.parse(file.lastPathComponent) else { continue }
            launches[name.launch, default: []].append((name.part, file))
        }
        var texts: [String] = []
        for parts in launches.values {
            // A launch none of whose files was written in the span has nothing in it.
            let recent = parts.contains {
                ((try? $0.url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantFuture) >= start
            }
            guard recent else { continue }
            var text: [String] = []
            for part in parts.sorted(by: { $0.part < $1.part }) {
                do { text.append(String(decoding: try Data(contentsOf: part.url), as: UTF8.self)) } catch {
                    problems.append("\(part.url.lastPathComponent) could not be read: \(error.localizedDescription)")
                }
            }
            texts.append(text.joined(separator: "\n"))
        }
        let entries = LogWindow.cut(texts, from: start, to: end)
        let context = texts.flatMap { LogWindow.context($0, before: start) }.sorted { $0.time < $1.time }

        let asked = window == .everything ? "everything kept" : "\(stamp(start)) to \(stamp(end))"
        let found = entries.first.map { "\(entries.count) entries, \(stamp($0.time)) to \(stamp(entries.last!.time))" }
            ?? "no entries"
        var header = "Asked for: \(window.title), \(asked)\nFound: \(found)\n"
        if !context.isEmpty { header += "Context from before the span: context.txt\n" }
        if !problems.isEmpty { header += "Not included:\n" + problems.map { "  \($0)\n" }.joined() }
        let devices = reading.map { "Input devices, read for this export:\n" + SnapshotFormat.render($0, full: true) }
            ?? "Input devices: no reading came within 5 s, which may itself be the problem."
        let log = entries.isEmpty
            ? "Nothing was logged in this span.\n"
            : entries.map(\.text).joined(separator: "\n") + "\n"

        let name = prefix + {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd-HHmmss"
            return f.string(from: Date())
        }()
        let staging = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = staging.appendingPathComponent(name, isDirectory: true)
        defer { try? manager.removeItem(at: staging) }
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let redactor = Log.makeRedactor()
        func save(_ text: String, _ file: String) throws {
            try redactor.redact(text).write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
        }
        try save(header + "\n" + summary + "\n" + devices + "\n", "summary.txt")
        try save(log, "log.txt")
        if !context.isEmpty {
            try save("From before the span: the launch line of each launch running when it began, and its "
                     + "last listing of every device.\n\n"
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
        pruneReports(keeping: zip)
        return Report(zip: zip, coverage: "\(window.title): \(found)")
    }

    /// The `kept` newest, by when they were written rather than their names, which a clock
    /// set back would make lie; never `zip`, the one just made.
    private static func pruneReports(keeping zip: URL) {
        let manager = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let others = ((try? manager.contentsOfDirectory(at: reports, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(prefix) && $0.pathExtension == "zip"
                      && $0.lastPathComponent != zip.lastPathComponent }
            .sorted {
                (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                    > (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
            }
        for url in others.dropFirst(kept - 1) {
            try? manager.removeItem(at: url)
        }
    }
}
