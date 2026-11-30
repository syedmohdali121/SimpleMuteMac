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

    /// Names to delete, from `files` (the `.log` files in the folder).
    public static func toDelete(_ files: [File], current: String?, now: Date,
                                maxAge: TimeInterval = maxAge, maxTotal: UInt64 = maxTotal) -> [String] {
        var doomed: [String] = []
        var total: UInt64 = files.first { $0.name == current }?.size ?? 0
        // Newest first, so the cap keeps the most recent history.
        for file in files.filter({ $0.name != current }).sorted(by: { $0.modified > $1.modified }) {
            if now.timeIntervalSince(file.modified) > maxAge || total + file.size > maxTotal {
                doomed.append(file.name)
            } else {
                total += file.size
            }
        }
        return doomed
    }
}
