import Foundation
import os
import SimpleMuteCore

/// A plain text record of what the app did and what the devices said back, kept always.
///
/// It exists for the report that matters most — "the icon said muted, Teams said
/// muted, and I was still heard" — which cannot be reproduced on demand and cannot be
/// answered by guessing. The files hold every decision the app made and every reading
/// the HAL and Teams gave back.
///
/// One file per launch, so a report can name the run it is about, and a week of them at
/// most (`LogRetention`); Settings › Troubleshooting › Report… sends only the hours
/// asked for (`Diagnostics`). Errors also go to the system log, for Console.
///
/// Nothing here runs on the caller's time beyond taking the timestamp: the write
/// happens on its own queue, so the keypress costs what it cost before.
enum Log {
    enum Level {
        /// Written only while verbose logging is on.
        case debug
        case info
        /// Also sent to the system log, as the fixed `console` text given with it.
        case error
    }

    static let directory: URL = {
        #if E2E
        // The harness keeps its runs out of the user's logs.
        if TestHook.isActive, let path = ProcessInfo.processInfo.environment["SIMPLEMUTE_LOG_DIR"],
           path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SimpleMuteMac", isDirectory: true)
    }()

    /// A redactor for this account. Each one keeps its own aliases: one per export.
    static func makeRedactor() -> LogRedactor {
        LogRedactor(home: FileManager.default.homeDirectoryForCurrentUser.path,
                    names: [NSFullUserName(), NSUserName()])
    }

    /// The app's own log files in the folder, never a symlink or anything else put there.
    /// Throws when the folder cannot be listed, so an export can say so.
    static func ownFiles(keys: [URLResourceKey] = []) throws -> [URL] {
        let all = keys + [.isRegularFileKey, .isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: all)
        return urls.filter { url in
            guard LogFiles.parse(url.lastPathComponent) != nil else { return false }
            // Unknown kind: kept, so reading it either works or is reported.
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return true }
            return values.isRegularFile == true && values.isSymbolicLink != true
        }
    }

    /// A launch that runs for weeks moves on to a new file at this size.
    private static let partLimit: UInt64 = 5_000_000

    private static let queue = DispatchQueue(label: "io.github.syedmohdali121.simplemutemac.log", qos: .utility)
    private static let system = Logger(subsystem: Bundle.main.bundleIdentifier ?? "SimpleMuteMac", category: "app")
    /// `SimpleMuteMac-2026-11-30_20-05-11-4242`: when this launch started, and its pid.
    private static let launch: String = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return "SimpleMuteMac-\(formatter.string(from: Date()))-\(ProcessInfo.processInfo.processIdentifier)"
    }()

    // Queue confined.
    private static var part = 1
    private static var file = directory.appendingPathComponent(launch + ".log")
    private static var handle: FileHandle?
    private static var size: UInt64 = 0
    /// Which file the handle is writing to, so a handle that has been parted from the
    /// path can be told apart from one still writing where Show in Finder points.
    private static var inode: ino_t = 0
    private static var verbose = false
    private static var retention: DispatchSourceTimer?

    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // With the offset, so an export can order lines across a clock change (`LogWindow`).
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSSxxx"
        return formatter
    }()

    /// `console`: for an error, what the system log gets instead of the message. Fixed
    /// text, never a device name, a path or an error's own wording: Console is not covered by
    /// the review a report gets before it is posted. The details stay in the file.
    static func write(_ message: String, level: Level = .info, console: StaticString = "an error, see the app's log") {
        let now = Date()
        queue.async {
            if level == .debug && !verbose { return }
            if level == .error { system.error("\(console.description, privacy: .public)") }
            let line = clock.string(from: now) + " " + message + "\n"
            append(Data(line.utf8))
        }
    }

    /// The file this launch is writing to now.
    static var current: URL { queue.sync { file } }

    static func setVerbose(_ on: Bool) {
        queue.async { verbose = on }
    }

    /// Blocks until everything queued so far is on disk. For quitting, and for handing
    /// the files on.
    static func flush() {
        queue.sync { try? handle?.synchronize() }
    }

    /// Deletes what `LogRetention` says is past keeping, and waits until that is done.
    static func prune() {
        queue.sync { pruneNow() }
    }

    // MARK: - Queue confined

    private static func append(_ data: Data) {
        // A handle follows its file wherever it is moved. Dragging the log to the Trash
        // from the Finder window "Show in Finder" opens did not stop the logging, it
        // sent every line after it into the Trash, and the folder stayed empty for the
        // rest of the session — two and a half days of it, the first time it happened.
        if handle == nil || !stillAtPath() { open() }
        if size > 0 && size + UInt64(data.count) > partLimit {
            part += 1
            file = directory.appendingPathComponent("\(launch)-part\(part).log")
            open()
            pruneNow()
        }
        guard let handle else { return }
        handle.write(data)
        size += UInt64(data.count)
    }

    /// One `stat` per line, on this queue and not the caller's.
    private static func stillAtPath() -> Bool {
        var info = stat()
        return stat(file.path, &info) == 0 && info.st_ino == inode
    }

    private static func open() {
        try? handle?.close()
        handle = nil
        let manager = FileManager.default
        try? manager.createDirectory(at: directory, withIntermediateDirectories: true)
        if !manager.fileExists(atPath: file.path) {
            manager.createFile(atPath: file.path, contents: nil)
        }
        handle = try? FileHandle(forWritingTo: file)
        size = (try? handle?.seekToEnd()) ?? 0
        var info = stat()
        if let handle, fstat(handle.fileDescriptor, &info) == 0 { inode = info.st_ino } else { inode = 0 }
        if retention == nil { startRetention() }
    }

    /// At launch, then once a day: the app stays up for weeks.
    private static func startRetention() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 24 * 3600, leeway: .seconds(600))
        timer.setEventHandler { pruneNow() }
        timer.resume()
        retention = timer
    }

    private static func pruneNow() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files: [LogRetention.File] = ((try? ownFiles(keys: keys)) ?? []).compactMap { url in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return LogRetention.File(name: url.lastPathComponent, size: UInt64(values.fileSize ?? 0),
                                     modified: values.contentModificationDate ?? .distantPast)
        }
        // The file in use counts as full: it can grow to a part's size before the next check.
        for name in LogRetention.toDelete(files, current: file.lastPathComponent, now: Date(), reserve: partLimit) {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
