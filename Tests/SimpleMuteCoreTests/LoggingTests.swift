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

    func testTheFileInUseCountsAsAFullPartSoTheCapHolds() {
        let now = Date()
        let files = [LogRetention.File(name: "current.log", size: 0, modified: now),
                     LogRetention.File(name: "a.log", size: 10, modified: now - 1),
                     LogRetention.File(name: "b.log", size: 6, modified: now - 2)]
        XCTAssertEqual(LogRetention.toDelete(files, current: "current.log", now: now, reserve: 5, maxTotal: 20), ["b.log"])
    }

    func testOnceAFileDoesNotFitEveryOlderOneGoesToo() {
        let now = Date()
        let sizes: [UInt64] = [5, 5, 4, 2, 1]
        let files = [LogRetention.File(name: "current.log", size: 0, modified: now)]
            + sizes.enumerated().map { LogRetention.File(name: "f\($0.offset).log", size: $0.element, modified: now - Double($0.offset + 1)) }
        XCTAssertEqual(LogRetention.toDelete(files, current: "current.log", now: now, reserve: 5, maxTotal: 20),
                       ["f3.log", "f4.log"], "the older 1 MB file is not kept after the newer 2 MB one went")
    }

    func testOnlyTheAppsOwnFileNamesAreLogs() {
        XCTAssertEqual(LogFiles.parse("SimpleMuteMac-2026-11-30_20-05-11-4242.log"),
                       LogFiles.Name(launch: "SimpleMuteMac-2026-11-30_20-05-11-4242", part: 1))
        XCTAssertEqual(LogFiles.parse("SimpleMuteMac-2026-11-30_20-05-11-4242-part3.log")?.part, 3)
        XCTAssertEqual(LogFiles.parse("SimpleMuteMac.1.log")?.part, 0)
        XCTAssertNotNil(LogFiles.parse("SimpleMuteMac.log"))
        XCTAssertNil(LogFiles.parse("headset.log"))
        XCTAssertNil(LogFiles.parse("SimpleMuteMac-notes.log"))
        XCTAssertNil(LogFiles.parse("SimpleMuteMac-2026-11-30_20-05-11-4242.log.zip"))
    }

    // MARK: Window

    func testTheOffsetKeepsTheHourClocksFallBackThroughInOrder() {
        let york = TimeZone(identifier: "America/New_York")!
        let text = """
            2026-11-01 01:30:00.000-04:00 first pass
            2026-11-01 01:10:00.000-05:00 second pass
            2026-11-01 01:20:00.000 legacy, read as local
            """
        let entries = LogWindow.entries(text, timeZone: york)
        XCTAssertEqual(entries[0].time, date("2026-11-01 05:30:00.000"))
        XCTAssertEqual(entries[1].time, date("2026-11-01 06:10:00.000"), "40 minutes after the first, not before it")
        XCTAssertEqual(LogWindow.cut([text], from: date("2026-11-01 05:45:00.000"), to: date("2026-11-01 06:20:00.000"),
                                     timeZone: york).map(\.text), ["2026-11-01 01:10:00.000-05:00 second pass"])
    }

    func testContextIsTheLaunchLineAndLastFullListingBeforeTheWindow() {
        let text = """
            2026-11-30 08:00:00.000 ===== SimpleMuteMac 0.8.0, an earlier launch in an old file
            2026-11-30 08:00:01.000 snapshot (launch): of the earlier launch
                [9] Old
            2026-11-30 09:00:00.000 ===== SimpleMuteMac 0.9.0
            2026-11-30 09:00:01.000 snapshot (launch): app muted=false
                [1] Mic
            2026-11-30 09:30:00.000 snapshot (after mute): app muted=true; in use: [1] Mic
            2026-11-30 10:30:00.000 press
            """
        let context = LogWindow.context(text, before: date("2026-11-30 10:00:00.000"), timeZone: utc)
        XCTAssertEqual(context.map(\.time), [date("2026-11-30 09:00:00.000"), date("2026-11-30 09:00:01.000")])
        XCTAssertEqual(LogWindow.context(text, before: date("2026-11-30 11:00:00.000"), timeZone: utc), [],
                       "a launch with nothing in the window adds no context")
    }

    func testContextIsOnlyFromTheLaunchRunningWhenTheSpanBegan() {
        let text = """
            2026-11-30 10:00:00.000 ===== SimpleMuteMac A
            2026-11-30 10:50:00.000 quit
            2026-11-30 11:10:00.000 ===== SimpleMuteMac B
            2026-11-30 11:30:00.000 press
            """
        XCTAssertEqual(LogWindow.context(text, before: date("2026-11-30 11:00:00.000"), timeZone: utc), [],
                       "A quit before the span; B began inside it")
    }

    func testAMissingLaunchLineIsSaidNotGuessed() {
        let text = "2026-11-30 09:30:00.000 press\n2026-11-30 10:30:00.000 press"
        let context = LogWindow.context(text, before: date("2026-11-30 10:00:00.000"), timeZone: utc)
        XCTAssertEqual(context.map(\.text), ["(the start of this launch is no longer kept)"])
    }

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
        XCTAssertEqual(DiagnosticsWindow.everything.start(now: now, calendar: calendar), .distantPast)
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

    func testRedactsTheAccountsNamesInAnyFormAndAliasesBluetoothAddresses() {
        let r = LogRedactor(home: "/Users/syedali", names: ["Syed Ali", "syedali", "Al"])
        XCTAssertEqual(r.redact("AirPods de Syed, syed's iPhone, SYEDALI, Alias"), "AirPods de …, …'s iPhone, …, Alias")
        let digits = LogRedactor(home: "/Users/alice21", names: ["Mike True", "alice21"])
        XCTAssertEqual(digits.redact("AirPods de alice21, Mike's Mic: app muted=true, capturing=true"),
                       "AirPods de …, …'s Mic: app muted=true, capturing=true",
                       "the whole short name with its digits; never a state word")
        let lab = LogRedactor(home: "/Users/x", names: ["Lab 2026", "李雷"])
        XCTAssertEqual(lab.redact("2026-11-30 10:00:00.000 李雷’s AirPods, Lab"), "2026-11-30 10:00:00.000 …’s AirPods, …",
                       "no word without a letter; two characters outside Latin")
        XCTAssertEqual(r.redact("uid=AC-3C-0B-12-34-56:input and ac:3c:0b:12:34:56, 11-22-33-44-55-66"),
                       "uid=BT-1:input and BT-1, BT-2")
        XCTAssertEqual(r.redact("again AC-3C-0B-12-34-56"), "again BT-1", "the same alias throughout")
        XCTAssertEqual(r.redact("CADefaultDeviceAggregate-61365-0 BuiltInMicrophoneDevice"),
                       "CADefaultDeviceAggregate-61365-0 BuiltInMicrophoneDevice")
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

    func testAReadingCarriesItsLabelsWhereverItIsWritten() {
        let reading = SnapshotFormat.Reading(reason: "diagnostics", appMuted: true,
                                             devices: [device(1, capturing: false, mute: true)],
                                             captureKnown: false, superseded: true)
        XCTAssertEqual(SnapshotFormat.render(reading, full: false).split(separator: "\n").first,
                       "snapshot (diagnostics, superseded by a later change): app muted=true, capturing=unknown")
    }

    func testUnknownCaptureListsEveryDeviceRatherThanClaimingNone() {
        let line = SnapshotFormat.render(reason: "after mute", appMuted: true,
                                         devices: [device(2, capturing: false, mute: true)], full: false, captureKnown: false)
        XCTAssertEqual(line, "snapshot (after mute): app muted=true, capturing=unknown\n    [2] Mic 2 uid=uid2 mute=true volume=1.000 muteSettable=true volumeWritable=true")
    }

    func testFullSnapshotListsEveryDevice() {
        let devices = [device(1, capturing: true, mute: false), device(2, capturing: false, mute: nil)]
        let lines = SnapshotFormat.render(reason: "launch", appMuted: true, devices: devices, full: true)
            .split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[1], "    [1] Mic 1 uid=uid1 mute=false volume=1.000 muteSettable=true volumeWritable=true CAPTURING ⚠︎ LIVE WHILE MUTED has-baseline")
        XCTAssertEqual(lines[2], "    [2] Mic 2 uid=uid2 mute=n/a volume=1.000 muteSettable=true volumeWritable=true")
    }

    func testWarningsFollowTheIconsSilenceCheckWhenGiven() {
        // The first readable level at zero, yet another channel live: not silent.
        let firstLevelZero = SnapshotFormat.Device(id: 3, name: "USB Mic", uid: "u3", mute: false, volume: 0,
                                                   muteSettable: true, volumeWritable: true, capturing: true,
                                                   ignoresWrites: false, hasBaseline: false, confirmedSilent: false)
        XCTAssertFalse(SnapshotFormat.hasWarning([firstLevelZero], appMuted: false), "no false SILENT WHILE LIVE")
        XCTAssertTrue(SnapshotFormat.flags(firstLevelZero, appMuted: true).contains(SnapshotFormat.liveWhileMuted))
        // An aggregate with no controls of its own, every device inside it silent: silent.
        let aggregate = SnapshotFormat.Device(id: 4, name: "Aggregate", uid: "agg", mute: nil, volume: nil,
                                              muteSettable: false, volumeWritable: false, capturing: true,
                                              ignoresWrites: false, hasBaseline: false, confirmedSilent: true)
        XCTAssertFalse(SnapshotFormat.hasWarning([aggregate], appMuted: true), "no false LIVE WHILE MUTED")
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
