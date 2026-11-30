import XCTest
@testable import SimpleMuteCore

final class LoggingTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!
    private func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = utc
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f.date(from: s)!
    }

    // MARK: Retention

    func testRetentionDropsOldThenOldestOverTheCapButNeverTheCurrentFile() {
        let now = date("2026-11-30 12:00:00.000")
        let day: TimeInterval = 24 * 3600
        let files = [
            LogRetention.File(name: "current.log", size: 15, modified: now),
            LogRetention.File(name: "a.log", size: 4, modified: now - 1 * day),
            LogRetention.File(name: "b.log", size: 4, modified: now - 2 * day),
            LogRetention.File(name: "old.log", size: 1, modified: now - 8 * day),
        ]
        let doomed = LogRetention.toDelete(files, current: "current.log", now: now, maxTotal: 20)
        XCTAssertEqual(Set(doomed), ["b.log", "old.log"], "15 + 4 fits, a further 4 does not; 8 days is too old")
    }

    func testRetentionKeepsTheCurrentFileEvenWhenItAloneIsOverTheCap() {
        let now = Date()
        let files = [LogRetention.File(name: "current.log", size: 50, modified: now),
                     LogRetention.File(name: "a.log", size: 1, modified: now)]
        XCTAssertEqual(LogRetention.toDelete(files, current: "current.log", now: now, maxTotal: 20), ["a.log"])
    }

    // MARK: Window

    func testEntriesKeepTheirIndentedLinesAndDropAHeadlessStart() {
        let text = """
                orphan from a previous entry
            2026-11-30 10:00:00.000 snapshot (launch): app muted=false
                [89] Mic uid=a
                [68] Teams uid=b
            2026-11-30 10:00:01.500 press
            """
        let entries = LogWindow.entries(text, timeZone: utc)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].text.split(separator: "\n").count, 3)
        XCTAssertEqual(entries[1].time, date("2026-11-30 10:00:01.500"))
    }

    func testCutKeepsWholeEntriesInTheWindowInTimeOrderAcrossFiles() {
        let first = """
            2026-11-29 23:59:59.900 before midnight
            2026-11-30 00:00:00.100 after midnight
                [1] continuation
            2026-11-30 09:00:00.000 late
            """
        let second = "2026-11-30 00:00:00.050 other launch\n2026-11-30 00:00:00.100 same time, second file"
        let cut = LogWindow.cut([first, second], from: date("2026-11-30 00:00:00.000"),
                                to: date("2026-11-30 08:00:00.000"), timeZone: utc)
        XCTAssertEqual(cut.map(\.text), ["2026-11-30 00:00:00.050 other launch",
                                         "2026-11-30 00:00:00.100 after midnight\n    [1] continuation",
                                         "2026-11-30 00:00:00.100 same time, second file"])
    }

    func testWindowStarts() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let now = date("2026-11-30 10:30:00.000")
        XCTAssertEqual(DiagnosticsWindow.lastHour.start(now: now, calendar: calendar), date("2026-11-30 09:30:00.000"))
        XCTAssertEqual(DiagnosticsWindow.today.start(now: now, calendar: calendar), date("2026-11-30 00:00:00.000"))
        XCTAssertEqual(DiagnosticsWindow.lastThreeDays.start(now: now, calendar: calendar), date("2026-11-27 10:30:00.000"))
    }

    // MARK: Redaction

    func testRedactsTheHomeFolderOnlyAsAWholeFolder() {
        let r = LogRedactor(home: "/Users/sam/")
        XCTAssertEqual(r.redact("bridge: /Users/sam/Library/x"), "bridge: ~/Library/x")
        XCTAssertEqual(r.redact("at /Users/sam"), "at ~")
        XCTAssertEqual(r.redact("other /Users/samuel/x"), "other /Users/…/x")
    }

    func testRedactsTheOwnersNameInDeviceNames() {
        let r = LogRedactor(home: "/Users/sam")
        XCTAssertEqual(r.redact("[90] Syed's AirPods uid=AC-3C"), "[90] …'s AirPods uid=AC-3C")
        XCTAssertEqual(r.redact("device list: [\"Syed Ali’s iPhone Microphone\", \"MacBook Pro Microphone\"]"),
                       "device list: [\"…'s iPhone Microphone\", \"MacBook Pro Microphone\"]")
        XCTAssertEqual(r.redact("mute lost on Anne-Marie's AirPods Max"), "mute lost on …'s AirPods Max")
        XCTAssertEqual(r.redact("zoom: follows the microphone's own mute"), "zoom: follows the microphone's own mute")
    }

    // MARK: Snapshots

    private func device(_ id: UInt32, capturing: Bool, mute: Bool?) -> SnapshotFormat.Device {
        .init(id: id, name: "Mic \(id)", uid: "uid\(id)", mute: mute, volume: 1, muteSettable: true,
              volumeWritable: true, capturing: capturing, ignoresWrites: false, hasBaseline: id == 1)
    }

    func testCompactSnapshotIsOneLineAboutTheMicrophonesInUse() {
        let devices = [device(1, capturing: true, mute: true), device(2, capturing: false, mute: false)]
        let line = SnapshotFormat.render(reason: "after mute", appMuted: true, devices: devices, full: false)
        XCTAssertEqual(line, "snapshot (after mute): app muted=true, capturing=true; in use: [1] Mic 1 mute=true volume=1.000 has-baseline")
        let idle = SnapshotFormat.render(reason: "after mute", appMuted: true, devices: [devices[1]], full: false)
        XCTAssertEqual(idle, "snapshot (after mute): app muted=true, capturing=false; no microphone in use")
    }

    func testFullSnapshotListsEveryDevice() {
        let devices = [device(1, capturing: true, mute: false), device(2, capturing: false, mute: nil)]
        let lines = SnapshotFormat.render(reason: "launch", appMuted: true, devices: devices, full: true)
            .split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[1], "    [1] Mic 1 uid=uid1 mute=false volume=1.000 muteSettable=true volumeWritable=true CAPTURING ⚠︎ LIVE WHILE MUTED has-baseline")
        XCTAssertEqual(lines[2], "    [2] Mic 2 uid=uid2 mute=n/a volume=1.000 muteSettable=true volumeWritable=true")
    }

    func testWarningsAndSignatures() {
        let live = device(1, capturing: true, mute: false)
        XCTAssertTrue(SnapshotFormat.hasWarning([live], appMuted: true))
        XCTAssertFalse(SnapshotFormat.hasWarning([live], appMuted: false))
        XCTAssertTrue(SnapshotFormat.hasWarning([device(1, capturing: true, mute: true)], appMuted: false), "silent while live")
        let a = device(1, capturing: true, mute: true), b = device(2, capturing: false, mute: true)
        XCTAssertEqual(SnapshotFormat.signature([a, b]), SnapshotFormat.signature([b, a]))
        XCTAssertNotEqual(SnapshotFormat.signature([a]), SnapshotFormat.signature([a, b]))
        XCTAssertEqual(SnapshotFormat.signature([a]), SnapshotFormat.signature([device(1, capturing: false, mute: false)]),
                       "mute and capture changes are not a new set of devices")
    }
}
