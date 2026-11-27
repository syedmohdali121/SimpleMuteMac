import XCTest
@testable import SimpleMuteCore

final class SyncCoordinatorTests: XCTestCase {

    private var sync = SyncCoordinator()

    override func setUp() {
        sync = SyncCoordinator()
    }

    @discardableResult
    private func change(_ app: MeetingApp = .teams, muted: Bool, first: Bool = false,
                        serial: Int? = nil, call: Int? = nil, mic: Bool, holding: Bool = false)
        -> SyncCoordinator.Decision {
        sync.changed(app, muted: muted, first: first, serial: serial ?? sync.serial,
                     call: call ?? sync.call, micMuted: mic, holding: holding)
    }

    private func decide(_ question: SyncCoordinator.Question, _ readings: [MeetingApp: MeetingReading],
                        seen: [MeetingApp: Bool]? = nil, serial: Int? = nil, call: Int? = nil,
                        mic: Bool, holding: Bool = false) -> SyncCoordinator.Decision {
        sync.decide(question, readings: readings, seenWhenAsked: seen ?? sync.seen,
                    serial: serial ?? sync.serial, call: call ?? sync.call,
                    micMuted: mic, holding: holding)
    }

    private func isIgnored(_ decision: SyncCoordinator.Decision) -> Bool {
        if case .ignore = decision { return true }
        return false
    }

    private func isRefused(_ decision: SyncCoordinator.Decision) -> Bool {
        if case .unmuteRefused = decision { return true }
        return false
    }

    // MARK: - One app

    func testMuteInsideTheAppIsFollowed() {
        sync.callStarted()
        change(muted: false, first: true, mic: false)
        XCTAssertEqual(change(muted: true, mic: false),
                       .follow(muted: true, reason: "Teams went muted inside Teams", from: .teams))
    }

    func testUnmuteInsideTheOnlyAppIsFollowed() {
        sync.callStarted()
        change(muted: true, first: true, mic: true)
        XCTAssertEqual(change(muted: false, mic: true),
                       .follow(muted: false, reason: "Teams went live inside Teams", from: .teams))
    }

    func testJoiningMutedIsFollowed() {
        sync.callStarted()
        XCTAssertEqual(change(muted: true, first: true, mic: false),
                       .follow(muted: true, reason: "call started with Teams muted", from: .teams))
    }

    func testJoiningLiveWhileTheMicrophoneIsMutedMutesTheAppInstead() {
        sync.callStarted()
        guard case .tell(.teams, muted: true, _) = change(muted: false, first: true, mic: true) else {
            return XCTFail("how a meeting starts is not an unmute: the app is muted to match")
        }
    }

    func testAgreementNeedsNothingButBothLiveOpensASilencedDevice() {
        sync.callStarted()
        XCTAssertEqual(change(muted: true, first: true, mic: true), .nothing)
        XCTAssertEqual(change(muted: false, mic: false), .openSilenced)
    }

    func testReadingTakenBeforeTheLatestCommandIsDroppedButStillCounts() {
        sync.callStarted()
        let before = sync.serial
        _ = sync.command(.tap(.shortcut))
        XCTAssertTrue(isIgnored(change(muted: true, first: true, serial: before, mic: false)))
        // It is still what the app shows, and that it is in a meeting.
        XCTAssertEqual(sync.inMeeting, [.teams])
        XCTAssertEqual(sync.seen[.teams], true)
    }

    func testCommandsAreNumberedAndRemembered() {
        let first = sync.command(.tap(.shortcut))
        let second = sync.command(.holdBegan(.singleKey))
        XCTAssertEqual(second, first + 1)
        XCTAssertEqual(sync.lastCommand, .holdBegan(.singleKey))
        XCTAssertEqual(sync.lastCommand?.source, .singleKey)
        XCTAssertEqual(UserCommand.meetingSync(.zoom).source, .meetingSync)
    }

    func testAPressThatTurnsOutATapIsRecordedWithoutANewCommand() {
        let serial = sync.command(.pressed(.shortcut))
        sync.settled(.tap(.shortcut))
        XCTAssertEqual(sync.serial, serial)
        XCTAssertEqual(sync.lastCommand, .tap(.shortcut))
    }

    func testNothingIsFollowedOutsideACall() {
        XCTAssertTrue(isIgnored(change(muted: true, mic: false)))
    }

    func testAHeldKeyIsNotOverruled() {
        sync.callStarted()
        XCTAssertTrue(isIgnored(change(muted: true, mic: false, holding: true)))
    }

    func testAReadingFromAnEarlierCallIsDroppedEvenWithNoCommandSince() {
        sync.callStarted()
        let earlier = sync.call
        sync.callEnded()
        sync.callStarted()
        XCTAssertTrue(isIgnored(change(muted: true, call: earlier, mic: false)))
        XCTAssertEqual(sync.inMeeting, [])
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

    // MARK: - Presence

    func testPresenceComesFromReadingsAndEndsWhenTheControlIsGone() {
        sync.callStarted()
        sync.seen(.zoom, muted: false, call: sync.call)
        XCTAssertEqual(sync.inMeeting, [.zoom])
        XCTAssertEqual(sync.seen[.zoom], false)
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertEqual(sync.inMeeting, [])
        XCTAssertNil(sync.seen[.zoom])
    }

    func testPresenceFromAnEarlierCallOrOutsideOneIsIgnored() {
        sync.seen(.teams, muted: true, call: sync.call)
        XCTAssertEqual(sync.inMeeting, [])
        sync.callStarted()
        sync.seen(.teams, muted: true, call: sync.call - 1)
        XCTAssertEqual(sync.inMeeting, [])
    }

    func testANewCallForgetsWhichAppsWereInAMeeting() {
        sync.callStarted()
        sync.seen(.teams, muted: true, call: sync.call)
        sync.seen(.zoom, muted: true, call: sync.call)
        sync.callEnded()
        sync.callStarted()
        XCTAssertEqual(sync.inMeeting, [])
        XCTAssertEqual(sync.seen, [:])
    }

    // MARK: - Two apps

    private func bothInMeeting(muted: Bool) {
        sync.callStarted()
        sync.seen(.teams, muted: muted, call: sync.call)
        sync.seen(.zoom, muted: muted, call: sync.call)
    }

    func testMuteInEitherAppIsFollowed() {
        bothInMeeting(muted: false)
        XCTAssertEqual(change(.zoom, muted: true, mic: false),
                       .follow(muted: true, reason: "Zoom went muted inside Zoom", from: .zoom))
    }

    func testUnmuteInOneOfTwoAppsIsRefused() {
        bothInMeeting(muted: true)
        XCTAssertTrue(isRefused(change(.zoom, muted: false, mic: true)))
        XCTAssertEqual(sync.seen[.zoom], false, "what Zoom shows is still recorded")
    }

    func testOnceTheOtherAppLeavesAnUnmuteIsFollowedAgain() {
        bothInMeeting(muted: true)
        sync.seen(.teams, muted: nil, call: sync.call)
        XCTAssertEqual(change(.zoom, muted: false, mic: true),
                       .follow(muted: false, reason: "Zoom went live inside Zoom", from: .zoom))
    }

    func testARefusedUnmuteIsNotReplayedWhenTheOtherAppLeaves() {
        bothInMeeting(muted: true)
        XCTAssertTrue(isRefused(change(.zoom, muted: false, mic: true)))
        sync.seen(.teams, muted: nil, call: sync.call)
        // Zoom stays live with nothing new to report: the microphone stays muted.
        XCTAssertEqual(sync.seen[.zoom], false)
        XCTAssertEqual(sync.inMeeting, [.zoom])
    }

    func testBothLiveOpensTheDeviceOnlyWhenTheOtherAppIsLiveToo() {
        sync.callStarted()
        sync.seen(.teams, muted: true, call: sync.call)
        sync.seen(.zoom, muted: false, call: sync.call)
        XCTAssertEqual(change(.zoom, muted: false, first: false, mic: false), .nothing)
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertEqual(change(.zoom, muted: false, mic: false), .openSilenced)
    }

    // MARK: - Questions

    func testReopenedWhileMutedFollowsOnlyASeenUnmute() {
        sync.callStarted()
        sync.seen(.teams, muted: true, call: sync.call)
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .live], mic: true),
                       .follow(muted: false, reason: "microphone opened from outside while Teams shows live",
                               from: .teams))
    }

    func testReopenedWhileMutedWithALoneLiveKeepsTheMute() {
        sync.callStarted()
        // Teams was last seen live: the shortcut's mute never reached it.
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], mic: true)))
        // Never seen at all this call.
        sync.callEnded()
        sync.callStarted()
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], mic: true)))
    }

    func testReopenedWhileMutedAnyMuteAgreesAndUnknownSaysSo() {
        sync.callStarted()
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .muted, .zoom: .live],
                              seen: [.teams: true, .zoom: true], mic: true), .nothing)
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .unknown, .zoom: .unknown], mic: true),
                       .noticeMuteKept)
        // Already unmuted by the time the answers came.
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .live], seen: [.teams: true], mic: false),
                       .nothing)
    }

    func testReopenedWhileMutedWithTwoAppsKeepsTheMute() {
        bothInMeeting(muted: true)
        // Teams still muted: that agrees with the mute that went back.
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .muted, .zoom: .live], mic: true), .nothing)
        // Zoom unmuted, Teams gave no answer: Teams is still in a meeting, so the mute stands.
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.zoom: .live], mic: true)))
    }

    func testSilencedWhileLive() {
        sync.callStarted()
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .muted], mic: false),
                       .follow(muted: true, reason: "microphone muted from outside while Teams shows muted",
                               from: .teams))
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .live], mic: false), .openSilenced)
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .unknown], mic: false), .nothing)
    }

    func testSilencedWhileLiveAMuteVetoesReopening() {
        bothInMeeting(muted: false)
        guard case .follow(muted: true, _, from: .zoom) =
            decide(.silencedWhileLive, [.teams: .live, .zoom: .muted], mic: false) else {
            return XCTFail("a mute in any app must win over another app's live")
        }
        // One app live, the other with no answer: not enough to open the device.
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .live, .zoom: .unknown], mic: false), .nothing)
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .live, .zoom: .live], mic: false), .openSilenced)
    }

    func testNoAnswersDecideNothingAndStaleAnswersAreDropped() {
        sync.callStarted()
        XCTAssertEqual(decide(.reopenedWhileMuted, [:], mic: true), .nothing)
        let asked = sync.serial
        let askedCall = sync.call
        _ = sync.command(.tap(.menu))
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .muted], serial: asked, mic: false), .nothing)
        sync.callEnded()
        sync.callStarted()
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .muted], call: askedCall, mic: false), .nothing)
    }

    func testAnswersUnderAHeldKeyAreNotFollowed() {
        sync.callStarted()
        sync.seen(.teams, muted: true, call: sync.call)
        XCTAssertTrue(isIgnored(decide(.reopenedWhileMuted, [.teams: .live], mic: true, holding: true)))
    }
}
