import Foundation

/// Cuts log text down to a span of time.
///
/// An entry is a line that starts with a timestamp plus the indented lines under it, as a device snapshot writes. An entry is kept
/// or dropped whole, so a snapshot is never cut in half at the edge of the window.
///
/// Timestamps are `yyyy-MM-dd HH:mm:ss.SSS+hh:mm` since 0.9.0. The offset keeps the hour
/// clocks fall back through, and a Mac that changed time zone, in order. Older lines have
/// none and are read as local time in `timeZone`.
public enum LogWindow {
    public struct Entry: Equatable {
        public let time: Date
        public let text: String
    }

    /// The entries in `text`. Lines before the first timestamp belong to no entry and are
    /// left out.
    public static func entries(_ text: String, timeZone: TimeZone = .current) -> [Entry] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var out: [Entry] = []
        var time: Date?
        var lines: [Substring] = []
        func close() {
            if let time { out.append(Entry(time: time, text: lines.joined(separator: "\n"))) }
            lines.removeAll(keepingCapacity: true)
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if let stamp = timestamp(line, calendar) {
                close()
                time = stamp
                lines.append(line)
            } else if time != nil {
                lines.append(line)
            }
        }
        close()
        return out
    }

    /// The entries of every text that fall in `from...to`, in time order. Equal times
    /// keep the order they were given in.
    public static func cut(_ texts: [String], from: Date, to: Date, timeZone: TimeZone = .current) -> [Entry] {
        let all = texts.flatMap { entries($0, timeZone: timeZone) }.filter { $0.time >= from && $0.time <= to }
        return all.enumerated().sorted { ($0.element.time, $0.offset) < ($1.element.time, $1.offset) }.map(\.element)
    }

    /// The line every launch starts its log with.
    public static let launchMarker = "===== SimpleMuteMac"

    /// What of a launch's log, from before an export that starts at `from`, to keep with it:
    /// the launch line (version and settings) of the launch that was running when the
    /// window opened, and its last snapshot listing every device. A call that began before
    /// the window still has its starting point. `text` is everything kept of the launch, all
    /// its parts; an older file can hold several launches, and the last one before `from`
    /// is the one. A launch line no longer kept is said to be missing, never guessed.
    public static func context(_ text: String, before from: Date, timeZone: TimeZone = .current) -> [Entry] {
        // One run per launch line; what comes before the first one is a launch whose start is gone.
        var runs: [[Entry]] = []
        for entry in entries(text, timeZone: timeZone) {
            if entry.text.contains(launchMarker) || runs.isEmpty { runs.append([entry]) } else { runs[runs.count - 1].append(entry) }
        }
        return runs.flatMap { run -> [Entry] in
            // Only a launch running when the span began, and still logging in it.
            guard let first = run.first, first.time < from, run.contains(where: { $0.time >= from }) else { return [] }
            let before = run.filter { $0.time < from }
            let full = before.last { $0.text.contains("snapshot (") && $0.text.contains("\n") }
            let start = first.text.contains(launchMarker)
                ? first : Entry(time: first.time, text: "(the start of this launch is no longer kept)")
            return [start] + (full.map { $0 == first ? [] : [$0] } ?? [])
        }
    }

    /// The time a line starts with, read by hand: this runs over megabytes of text.
    static func timestamp(_ line: Substring, _ calendar: Calendar) -> Date? {
        let bytes = Array(line.utf8.prefix(29))
        guard bytes.count >= 23 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for i in range {
                let byte = bytes[i]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        let separators: [(Int, UInt8)] = [(4, 45), (7, 45), (10, 32), (13, 58), (16, 58), (19, 46)]
        guard separators.allSatisfy({ bytes[$0.0] == $0.1 }),
              let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19),
              let milli = number(20..<23) else { return nil }
        let parts = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute,
                                   second: second, nanosecond: milli * 1_000_000)
        if bytes.count == 29, bytes[23] == 43 || bytes[23] == 45, bytes[26] == 58,
           let hours = number(24..<26), let minutes = number(27..<29) {
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            let offset = TimeInterval((hours * 60 + minutes) * 60) * (bytes[23] == 45 ? -1 : 1)
            return utc.date(from: parts).map { $0.addingTimeInterval(-offset) }
        }
        return calendar.date(from: parts)
    }
}

/// The spans of time a diagnostics export can cover.
public enum DiagnosticsWindow: String, CaseIterable {
    case lastHour, today, lastThreeDays, everything

    public var title: String {
        switch self {
        case .lastHour: return "Last hour"
        case .today: return "Today"
        case .lastThreeDays: return "Last 3 days"
        case .everything: return "Everything kept"
        }
    }

    public func start(now: Date, calendar: Calendar = .current) -> Date {
        switch self {
        case .lastHour: return now.addingTimeInterval(-3600)
        case .today: return calendar.startOfDay(for: now)
        case .lastThreeDays: return now.addingTimeInterval(-3 * 24 * 3600)
        case .everything: return .distantPast
        }
    }
}
