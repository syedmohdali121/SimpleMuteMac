import XCTest
@testable import SimpleMuteCore

final class WhatsNewTests: XCTestCase {

    /// Out of order on purpose; 1.10.0 is after 1.9.0, not before it.
    private func notes() throws -> WhatsNew {
        func release(_ version: String, _ titles: [String]) -> String {
            let points = titles.map { #"{"kind":"new","title":"\#($0)","detail":"d"}"# }
            return #"{"version":"\#(version)","points":[\#(points.joined(separator: ","))]}"#
        }
        let releases = [release("1.9.0", ["c", "d", "e", "f"]), release("1.10.1", []),
                        release("1.10.0", ["a", "b"]), release("1.8.0", ["g"])]
        return try WhatsNew(json: Data(#"{"releases":[\#(releases.joined(separator: ","))]}"#.utf8))
    }

    private func titles(_ opening: WhatsNew.Opening) -> [String]? {
        guard case .show(let points) = opening else { return nil }
        return points.map(\.title)
    }

    func testAnUpdateShowsOnlyWhatIsNewerThanTheVersionSeen() throws {
        XCTAssertEqual(titles(try notes().opening(seen: "1.9.0", current: "1.10.0", welcomeSeen: true)), ["a", "b"])
    }

    func testSkippedVersionsAreCombinedNewestFirstUpToTheLimit() throws {
        XCTAssertEqual(titles(try notes().opening(seen: "1.7.0", current: "1.10.1", welcomeSeen: true)),
                       ["a", "b", "c", "d", "e", "f"])
    }

    func testAReleaseWithNothingToShowIsOnlyRecorded() throws {
        XCTAssertEqual(try notes().opening(seen: "1.10.0", current: "1.10.1", welcomeSeen: true), .settle)
    }

    func testNothingOnTheSameVersionADowngradeOrWithNoRecord() throws {
        let notes = try notes()
        XCTAssertEqual(notes.opening(seen: "1.10.0", current: "1.10.0", welcomeSeen: true), .none)
        XCTAssertEqual(notes.opening(seen: "1.10.0", current: "1.9.0", welcomeSeen: true), .none)
        XCTAssertEqual(notes.opening(seen: nil, current: "1.10.0", welcomeSeen: true), .none)
        XCTAssertEqual(notes.opening(seen: "1.9.0", current: "dev", welcomeSeen: true), .none)
    }

    func testLoginFirstRunAndSomethingNeedingAttentionLeaveTheNotesForLater() throws {
        let notes = try notes()
        XCTAssertEqual(notes.opening(seen: "1.9.0", current: "1.10.0", launchedAtLogin: true, welcomeSeen: true), .none)
        XCTAssertEqual(notes.opening(seen: "1.9.0", current: "1.10.0", welcomeSeen: false), .none)
        XCTAssertEqual(notes.opening(seen: "1.9.0", current: "1.10.0", welcomeSeen: true, needsAttention: true), .none)
    }

    func testAboutFallsBackToTheNewestReleaseWithNotes() throws {
        let notes = try notes()
        XCTAssertEqual(notes.latest(upTo: "1.10.1")?.version, "1.10.0")
        XCTAssertEqual(notes.latest(upTo: "1.9.5")?.version, "1.9.0")
        XCTAssertNil(notes.latest(upTo: "1.7.0"))
    }

    func testReadingFromAboutSettlesOnlyWhenNothingElseIsWaiting() throws {
        let notes = try notes()
        let latest = try XCTUnwrap(notes.latest(upTo: "1.10.1"))
        XCTAssertTrue(notes.settles(latest, seen: "1.9.0", current: "1.10.1"))
        XCTAssertFalse(notes.settles(latest, seen: "1.8.0", current: "1.10.1"), "1.9.0's notes were not shown")
        XCTAssertFalse(notes.settles(latest, seen: "1.10.1", current: "1.10.0"), "a downgrade keeps its record")
    }

    /// The file that ships: read, and with an entry for this version, even an empty one, so
    /// a release with nothing to show is a decision rather than an oversight.
    func testTheShippedNotesCoverThisVersionAndFitTheirCards() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let shipped = try WhatsNew(json: Data(contentsOf: root.appendingPathComponent("Resources/WhatsNew.json")))
        let version = try String(contentsOf: root.appendingPathComponent("VERSION"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let versions = shipped.releases.map(\.version)
        XCTAssertTrue(versions.contains(version),
                      "Resources/WhatsNew.json has no entry for \(version): add one, with \"points\": [] if there is nothing to show")
        XCTAssertEqual(Set(versions).count, versions.count, "a version is listed twice")
        for release in shipped.releases {
            XCTAssertNotNil(AppVersion.numbers(release.version), release.version)
            for point in release.points {
                XCTAssertTrue((1...40).contains(point.title.count), "\(release.version): title length, \(point.title)")
                XCTAssertTrue((1...110).contains(point.detail.count), "\(release.version): detail length, \(point.detail)")
            }
        }
    }
}
