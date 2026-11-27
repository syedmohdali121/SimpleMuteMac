import XCTest
@testable import SimpleMuteCore

final class SyncCoordinatorTests: XCTestCase {

    private var sync = SyncCoordinator()

    override func setUp() {
        sync = SyncCoordinator()
    }

    @discardableResult
    private func change(_ app: MeetingApp = .teams, muted: Bool, first: Bool = false,
                        serial: Int? = nil, mic: Bool, holding: Bool = false)
        -> SyncCoordinator.Decision {
        sync.changed(app, muted: muted, first: first, serial: serial ?? sync.serial,
                     micMuted: mic, holding: holding)
    }

    // MARK: - One app: today's Teams behaviour

    func testMuteInsideTheAppIsFollowed() {
        sync.callStarted()
        XCTAssertEqual(change(muted: true, mic: false),
                       .follow(muted: true, reason: "Teams went muted inside Teams"))
    }

    func testUnmuteInsideTheOnlyAppIsFollowed() {
        sync.callStarted()
        XCTAssertEqual(change(muted: false, mic: true),
                       .follow(muted: false, reason: "Teams went live inside Teams"))
    }

    func testFirstReadingIsNamedAsTheCallStarting() {
        sync.callStarted()
        XCTAssertEqual(change(muted: true, first: true, mic: false),
                       .follow(muted: true, reason: "call started with Teams muted"))
    }

    func testAgreementNeedsNothingButBothLiveOpensASilencedDevice() {
        sync.callStarted()
        XCTAssertEqual(change(muted: true, mic: true), .nothing)
        XCTAssertEqual(change(muted: false, mic: false), .openSilenced)
    }

    func testReadingTakenBeforeTheLatestCommandIsDropped() {
        sync.callStarted()
        let before = sync.serial
        _ = sync.command(.tap(.shortcut))
        guard case .ignore = change(muted: true, serial: before, mic: false) else {
            return XCTFail("a stale reading must not move the microphone")
        }
    }

    func testCommandsAreNumberedAndRemembered() {
        let first = sync.command(.tap(.shortcut))
        let second = sync.command(.holdBegan(.singleKey))
        XCTAssertEqual(second, first + 1)
        XCTAssertEqual(sync.lastCommand, .holdBegan(.singleKey))
        XCTAssertEqual(sync.lastCommand?.source, .singleKey)
    }

    func testNothingIsFollowedOutsideACall() {
        guard case .ignore = change(muted: true, mic: false) else {
            return XCTFail("a reading with no call going on must not move the microphone")
        }
    }

    func testReadingAfterTheCallEndedIsIgnored() {
        sync.callStarted()
        sync.callEnded()
        guard case .ignore = change(muted: true, mic: false) else {
            return XCTFail("a call that is over must not move the microphone")
        }
    }

    func testAHeldKeyIsNotOverruled() {
        sync.callStarted()
        guard case .ignore = change(muted: true, mic: false, holding: true) else {
            return XCTFail("the app must not move a microphone the user is holding")
        }
    }

    func testCallStartAndEndReportOnlyRealChanges() {
        XCTAssertTrue(sync.callStarted())
        XCTAssertFalse(sync.callStarted())
        XCTAssertEqual(sync.call, 1)
        XCTAssertTrue(sync.callEnded())
        XCTAssertFalse(sync.callEnded())
        XCTAssertTrue(sync.callStarted())
        XCTAssertEqual(sync.call, 2)
    }

    // MARK: - Questions

    func testReopenedWhileMuted() {
        sync.callStarted()
        let serial = sync.serial
        XCTAssertEqual(sync.answered(.reopenedWhileMuted, by: .teams, .live, serial: serial,
                                     micMuted: true, holding: false),
                       .follow(muted: false, reason: "microphone opened from outside while Teams shows live"))
        XCTAssertEqual(sync.answered(.reopenedWhileMuted, by: .teams, .muted, serial: serial,
                                     micMuted: true, holding: false), .nothing)
        XCTAssertEqual(sync.answered(.reopenedWhileMuted, by: .teams, .unknown, serial: serial,
                                     micMuted: true, holding: false), .noticeMuteKept)
        // Already unmuted by something else by the time the answer came.
        XCTAssertEqual(sync.answered(.reopenedWhileMuted, by: .teams, .live, serial: serial,
                                     micMuted: false, holding: false), .nothing)
    }

    func testSilencedWhileLive() {
        sync.callStarted()
        let serial = sync.serial
        XCTAssertEqual(sync.answered(.silencedWhileLive, by: .teams, .muted, serial: serial,
                                     micMuted: false, holding: false),
                       .follow(muted: true, reason: "microphone muted from outside while Teams shows muted"))
        XCTAssertEqual(sync.answered(.silencedWhileLive, by: .teams, .live, serial: serial,
                                     micMuted: false, holding: false), .openSilenced)
        XCTAssertEqual(sync.answered(.silencedWhileLive, by: .teams, .unknown, serial: serial,
                                     micMuted: false, holding: false), .nothing)
    }

    func testAnAnswerToAQuestionOvertakenByACommandIsDropped() {
        sync.callStarted()
        let asked = sync.serial
        _ = sync.command(.tap(.menu))
        XCTAssertEqual(sync.answered(.silencedWhileLive, by: .teams, .muted, serial: asked,
                                     micMuted: false, holding: false), .nothing)
    }

    // MARK: - Two apps in a meeting

    func testMuteInEitherAppIsFollowed() {
        sync.callStarted()
        change(.teams, muted: false, first: true, mic: false)
        change(.zoom, muted: false, first: true, mic: false)
        XCTAssertEqual(change(.zoom, muted: true, mic: false),
                       .follow(muted: true, reason: "Zoom went muted inside Zoom"))
    }

    func testUnmuteInOneOfTwoAppsDoesNotOpenTheMicrophone() {
        sync.callStarted()
        change(.teams, muted: true, first: true, mic: true)
        change(.zoom, muted: true, first: true, mic: true)
        XCTAssertEqual(sync.inMeeting, [.teams, .zoom])
        guard case .ignore = change(.zoom, muted: false, mic: true) else {
            return XCTFail("live in one meeting must not open a microphone the other has muted")
        }
    }

    func testFirstReadingLiveFromASecondAppDoesNotUnmute() {
        sync.callStarted()
        change(.teams, muted: true, first: true, mic: true)
        guard case .ignore = change(.zoom, muted: false, first: true, mic: true) else {
            return XCTFail("a second meeting joining live must not open the microphone")
        }
    }

    func testOnceTheOtherAppLeavesItsUnmuteIsFollowedAgain() {
        sync.callStarted()
        change(.teams, muted: true, first: true, mic: true)
        change(.zoom, muted: true, first: true, mic: true)
        sync.meetingEnded(.teams)
        XCTAssertEqual(change(.zoom, muted: false, mic: true),
                       .follow(muted: false, reason: "Zoom went live inside Zoom"))
    }

    func testReopenedWhileMutedWithTwoAppsKeepsTheMuteAndSaysSo() {
        sync.callStarted()
        change(.teams, muted: true, first: true, mic: true)
        change(.zoom, muted: true, first: true, mic: true)
        XCTAssertEqual(sync.answered(.reopenedWhileMuted, by: .zoom, .live, serial: sync.serial,
                                     micMuted: true, holding: false), .noticeMuteKept)
    }

    func testANewCallForgetsWhichAppsWereInAMeeting() {
        sync.callStarted()
        change(.teams, muted: true, first: true, mic: true)
        change(.zoom, muted: true, first: true, mic: true)
        sync.callEnded()
        sync.callStarted()
        XCTAssertEqual(sync.inMeeting, [])
        change(.zoom, muted: true, first: true, mic: true)
        XCTAssertEqual(change(.zoom, muted: false, mic: true),
                       .follow(muted: false, reason: "Zoom went live inside Zoom"))
    }
}
