import Foundation

/// Which log files to delete: anything older than a week, then the oldest until what is
/// left fits the size cap. The file being written to is never deleted, whatever its size.
public enum LogRetention {
    public struct File: Equatable {
        public let name: String
        public let size: UInt64
        public let modified: Date

        public init(name: String, size: UInt64, modified: Date) {
            self.name = name
            self.size = size
            self.modified = modified
        }
    }

    public static let maxAge: TimeInterval = 7 * 24 * 3600
    public static let maxTotal: UInt64 = 20_000_000

    /// Names to delete, from `files` (the app's own logs in the folder). The file in use
    /// counts as at least `reserve`, the size it may grow to before the next check, so the
    /// cap holds until then. Always the oldest: once one does not fit, every older one goes
    /// too, so what is kept is the recent history without gaps.
    public static func toDelete(_ files: [File], current: String?, now: Date, reserve: UInt64 = 0,
                                maxAge: TimeInterval = maxAge, maxTotal: UInt64 = maxTotal) -> [String] {
        var doomed: [String] = []
        var total: UInt64 = max(files.first { $0.name == current }?.size ?? 0, reserve)
        var full = false
        // Newest first, so the cap keeps the most recent history.
        for file in files.filter({ $0.name != current }).sorted(by: { $0.modified > $1.modified }) {
            full = full || now.timeIntervalSince(file.modified) > maxAge || total + file.size > maxTotal
            if full { doomed.append(file.name) } else { total += file.size }
        }
        return doomed
    }
}

/// The names the app gives its log files, so nothing else in the folder is exported or
/// deleted: `SimpleMuteMac-2026-11-30_20-05-11-4242.log`, its `-part2.log` and so on, and
/// the two files versions before 0.9.0 wrote.
public enum LogFiles {
    public struct Name: Equatable {
        /// Which launch wrote it; the parts of one launch share it.
        public let launch: String
        public let part: Int
    }

    private static let pattern = try! NSRegularExpression(
        pattern: "^(SimpleMuteMac-\\d{4}-\\d{2}-\\d{2}_\\d{2}-\\d{2}-\\d{2}-\\d+)(?:-part(\\d+))?\\.log$")

    public static func parse(_ name: String) -> Name? {
        switch name {
        case "SimpleMuteMac.1.log": return Name(launch: "SimpleMuteMac", part: 0)
        case "SimpleMuteMac.log": return Name(launch: "SimpleMuteMac", part: 1)
        default: break
        }
        let range = NSRange(name.startIndex..., in: name)
        guard let match = pattern.firstMatch(in: name, range: range),
              let launch = Range(match.range(at: 1), in: name) else { return nil }
        let part = Range(match.range(at: 2), in: name).flatMap { Int(name[$0]) } ?? 1
        return Name(launch: String(name[launch]), part: part)
    }
}
