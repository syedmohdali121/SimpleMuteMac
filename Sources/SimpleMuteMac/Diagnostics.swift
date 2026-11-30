import Foundation
import SimpleMuteCore

/// The zip a problem report asks for: `summary.txt`, what the app and Mac are set up as,
/// and `log.txt`, the log entries from the span of time chosen, from every launch in it.
/// Both have the home folder and the owner's name taken out (`LogRedactor`), so the zip
/// can go on a public issue as it is.
///
/// Saved in the logs folder under Reports, the last few only: Downloads and the Desktop
/// would ask for a permission the app has no other use for.
enum Diagnostics {
    static let reports = Log.directory.appendingPathComponent("Reports", isDirectory: true)
    private static let kept = 5
    private static let prefix = "SimpleMuteMac-diagnostics-"

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    /// Builds the zip off the main thread; `completion` runs on the main thread.
    static func export(window: DiagnosticsWindow, summary: String,
                       completion: @escaping (Result<URL, Error>) -> Void) {
        let now = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try build(window: window, summary: summary, now: now) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// A new issue with the version filled in and a note on attaching the zip.
    static func issue(zip: URL) -> URL {
        let body = """
            **What happened?**


            **When?** (date and time, as near as you can)


            **What did you expect?**


            ---
            SimpleMuteMac \(AppInfo.versionString), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)

            Diagnostics: drag `\(zip.lastPathComponent)` (selected in the Finder window that just opened) \
            into this box. It holds device names, mute states, settings and times from the span you \
            chose, with your home folder and name taken out. Issues are public: look it over first.
            """
        var components = URLComponents(url: AppInfo.newIssue, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "body", value: body)]
        return components.url ?? AppInfo.newIssue
    }

    private static func build(window: DiagnosticsWindow, summary: String, now: Date) throws -> URL {
        Log.flush()
        let manager = FileManager.default
        let start = window.start(now: now)
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        // A file last written before the window began has nothing in it.
        let texts: [String] = (try? manager.contentsOfDirectory(at: Log.directory, includingPropertiesForKeys: keys))?
            .filter { $0.pathExtension == "log" }
            .filter { ((try? $0.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantFuture) >= start }
            .compactMap { try? Data(contentsOf: $0) }
            .map { String(decoding: $0, as: UTF8.self) } ?? []
        let entries = LogWindow.cut(texts, from: start, to: now)
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let log = entries.isEmpty
            ? "Nothing was logged between \(stamp.string(from: start)) and \(stamp.string(from: now)).\n"
            : entries.map(\.text).joined(separator: "\n") + "\n"
        let header = "Covers: \(window.title), \(stamp.string(from: start)) to \(stamp.string(from: now)) "
            + "(\(TimeZone.current.identifier)), \(entries.count) entries\n\n"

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
        try Log.redactor.redact(header + summary).write(to: folder.appendingPathComponent("summary.txt"),
                                                        atomically: true, encoding: .utf8)
        try Log.redactor.redact(log).write(to: folder.appendingPathComponent("log.txt"),
                                           atomically: true, encoding: .utf8)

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
        return zip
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
