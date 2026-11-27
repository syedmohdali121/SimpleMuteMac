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

    /// As in the app, where a check's read is reported as what the app shows before its
    /// answer arrives; `observe: false` for an answer the app has moved on from since.
    private func decide(_ question: SyncCoordinator.Question, _ readings: [MeetingApp: MeetingReading],
                        asked: Set<MeetingApp>? = nil, serial: Int? = nil, call: Int? = nil,
                        mic: Bool, holding: Bool = false, observe: Bool = true) -> SyncCoordinator.Decision {
        if observe {
            for (app, reading) in readings where reading == .muted || reading == .live {
                sync.seen(app, muted: reading == .muted, call: sync.call)
            }
        }
        return sync.decide(question, readings: readings, asked: asked ?? Set(readings.keys),
                    serial: serial ?? sync.serial, call: call ?? sync.call,
                    micMuted: mic, holding: holding)
    }

    /// The shortcut muted the microphone and every app in a meeting showed it.
    private func mutedByShortcut(_ apps: [MeetingApp]) {
        _ = sync.command(.tap(.shortcut), target: true)
        for app in apps { sync.seen(app, muted: true, call: sync.call) }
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

    func testUnmuteInOneOfTwoAppsIsRefusedAndThatAppIsMutedAgain() {
        bothInMeeting(muted: true)
        guard case .unmuteRefused(_, apps: [.zoom]) = change(.zoom, muted: false, mic: true) else {
            return XCTFail("the unmute must be refused, and Zoom muted again")
        }
        XCTAssertEqual(sync.seen[.zoom], false, "what Zoom shows is still recorded")
    }

    func testAMuteInOneAppReachesAnAppStillLiveEvenWithTheMicrophoneMuted() {
        bothInMeeting(muted: true)
        sync.seen(.zoom, muted: false, call: sync.call)
        guard case .inStep(muted: true, _, from: .teams) = change(.teams, muted: true, mic: true) else {
            return XCTFail("Zoom, still live, must be muted to match")
        }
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
        mutedByShortcut([.teams])
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .live], mic: true),
                       .follow(muted: false, reason: "microphone opened from outside while Teams shows live",
                               from: .teams))
    }

    func testReopenedWhileMutedWithALoneLiveKeepsTheMuteAndMutesTheApp() {
        sync.callStarted()
        sync.seen(.teams, muted: false, call: sync.call)
        // The shortcut's mute never reached Teams: it was never seen muted under it.
        _ = sync.command(.tap(.shortcut), target: true)
        guard case .unmuteRefused(_, apps: [.teams]) = decide(.reopenedWhileMuted, [.teams: .live], mic: true) else {
            return XCTFail("a live that was never preceded by the mute must not open the microphone")
        }
    }

    func testAMuteSeenBeforeTheLatestCommandIsNotEvidenceOfAnUnmute() {
        sync.callStarted()
        mutedByShortcut([.teams])
        sync.seen(.teams, muted: false, call: sync.call)
        // Live, then the shortcut muted again, and Teams has not shown it yet.
        _ = sync.command(.tap(.shortcut), target: true)
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], mic: true)))
    }

    func testReopenedWhileMutedNoAppToAskSaysSo() {
        sync.callStarted()
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .unknown, .zoom: .unknown], mic: true),
                       .noticeMuteKept)
        // Already unmuted by the time the answers came.
        mutedByShortcut([.teams])
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .muted], mic: false), .nothing)
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .muted], mic: true), .nothing)
    }

    func testAPressOnItsWayIsNotNoOpinion() {
        sync.callStarted()
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .pressing, .zoom: .unknown], mic: true), .nothing)
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .pressing], mic: false), .nothing)
    }

    func testAnAppThatDidNotAnswerIsNotTakenAsNoOpinion() {
        sync.callStarted()
        // Asked of both, only Zoom answered: Teams may have been about to say live.
        XCTAssertEqual(decide(.reopenedWhileMuted, [.zoom: .unknown], asked: [.teams, .zoom], mic: true),
                       .nothing)
    }

    func testReopenedWhileMutedWithTwoAppsKeepsTheMuteAndMutesTheLiveApp() {
        bothInMeeting(muted: true)
        sync.seen(.zoom, muted: false, call: sync.call)
        guard case .unmuteRefused(_, apps: [.zoom]) =
            decide(.reopenedWhileMuted, [.teams: .muted, .zoom: .live], mic: true) else {
            return XCTFail("Zoom unmuted while Teams is in a meeting: refused, Zoom muted again")
        }
    }

    func testAnAnswerIsReplacedByWhatTheAppShowedSince() {
        sync.callStarted()
        mutedByShortcut([.teams])
        // Teams answered live, then went back to muted before the decision.
        sync.seen(.teams, muted: false, call: sync.call)
        sync.seen(.teams, muted: true, call: sync.call)
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .live], mic: true, observe: false), .nothing)
    }

    func testAnAnswerFromAnAppThatHasLeftIsDropped() {
        bothInMeeting(muted: false)
        // Zoom answered muted, then left before the decision.
        sync.seen(.zoom, muted: true, call: sync.call)
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .live, .zoom: .muted], mic: false, observe: false),
                       .openSilenced)
    }

    func testReadyOnceEveryAppInAMeetingHasAnswered() {
        sync.callStarted()
        sync.seen(.teams, muted: true, call: sync.call)
        // Zoom is open but not in a meeting: Teams' answer is enough.
        XCTAssertTrue(sync.isReady(asked: [.teams, .zoom], answered: [.teams]))
        XCTAssertFalse(sync.isReady(asked: [.teams, .zoom], answered: [.zoom]))
        // Nobody in a meeting yet: everyone asked must answer.
        sync.seen(.teams, muted: nil, call: sync.call)
        XCTAssertFalse(sync.isReady(asked: [.teams, .zoom], answered: [.teams]))
        XCTAssertTrue(sync.isReady(asked: [.teams, .zoom], answered: [.teams, .zoom]))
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
        mutedByShortcut([.teams])
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertTrue(isIgnored(decide(.reopenedWhileMuted, [.teams: .live], mic: true, holding: true)))
    }

    func testAMeetingLeftIsForgotten() {
        sync.callStarted()
        mutedByShortcut([.zoom])
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertNil(sync.mutedAt[.zoom])
        XCTAssertNil(sync.seen[.zoom])
    }

    // MARK: - Round 2

    func testAMuteReadUnderAnOlderCommandIsNoEvidence() {
        sync.callStarted()
        sync.seen(.teams, muted: false, call: sync.call)
        let before = sync.serial
        _ = sync.command(.tap(.shortcut), target: true)
        // Read before the command, arriving after it.
        sync.seen(.teams, muted: true, call: sync.call, serial: before)
        XCTAssertNil(sync.mutedAt[.teams])
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], mic: true)))
        // The same label, read again under the new command, counts.
        sync.seen(.teams, muted: true, call: sync.call, serial: sync.serial)
        XCTAssertEqual(sync.mutedAt[.teams], sync.serial)
    }

    func testARefusedUnmuteCannotBeFollowedLaterByAPendingQuestion() {
        bothInMeeting(muted: true)
        mutedByShortcut([.teams, .zoom])
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertTrue(isRefused(change(.teams, muted: false, mic: true)))
        // Zoom leaves before the question waiting on it is decided.
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], mic: true, observe: false)),
                      "the refused unmute must not be followed once Zoom has gone")
    }

    func testAnUnmuteRefusedByAQuestionIsNotFollowedByTheWatchLater() {
        bothInMeeting(muted: true)
        mutedByShortcut([.teams, .zoom])
        // The question reads Teams live first and refuses it.
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], asked: [.teams], mic: true)))
        if case .unmuteRefused(_, let apps) = decide(.reopenedWhileMuted, [.teams: .live], asked: [.teams], mic: true) {
            sync.refused(apps)
        }
        // Zoom leaves; the watch's report of the same change arrives after.
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertTrue(isRefused(change(.teams, muted: false, mic: true)))
    }
}
