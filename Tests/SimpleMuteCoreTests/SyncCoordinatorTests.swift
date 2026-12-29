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

    /// WhatsApp joining live says nothing about a headset that muted the microphone, so
    /// that is left alone; Teams joining live still opens it, and so does an unmute made
    /// inside WhatsApp, which is asking to be heard.
    func testAFirstLiveWhatsAppReadingDoesNotOpenASilencedDevice() {
        sync.callStarted()
        XCTAssertEqual(change(.whatsapp, muted: false, first: true, mic: false), .nothing)
        XCTAssertEqual(change(.whatsapp, muted: true, mic: true), .nothing)
        XCTAssertEqual(change(.whatsapp, muted: false, mic: false), .openSilenced)

        sync = SyncCoordinator()
        sync.callStarted()
        XCTAssertEqual(change(.teams, muted: false, first: true, mic: false), .confirmSilenced,
                       "its label may be yet to show a mute (issue #55)")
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

    // MARK: - Two apps: only the most recent is kept in step

    private func bothInMeeting(muted: Bool) {
        sync.callStarted()
        sync.seen(.teams, muted: muted, call: sync.call)
        sync.seen(.zoom, muted: muted, call: sync.call)
    }

    func testReopenedWhileMutedFollowsOnlyASeenUnmute() {
        sync.callStarted()
        mutedByShortcut([.teams])
        sync.seen(.teams, muted: false, call: sync.call)
        XCTAssertEqual(decide(.reopenedWhileMuted, [.teams: .live], mic: true),
                       .follow(muted: false, reason: "microphone opened from outside while Teams shows live",
                               from: .teams))
    }

    func testReopenedWhileMutedNeverFollowsAnAppWhoseLiveSaysNothingOfTheDevice() {
        for app in [MeetingApp.meet, .whatsapp] {
            sync = SyncCoordinator()
            sync.callStarted()
            mutedByShortcut([app])
            sync.seen(app, muted: false, call: sync.call)
            guard case .unmuteRefused(_, apps: [app]) = decide(.reopenedWhileMuted, [app: .live], mic: true) else {
                return XCTFail("\(app)'s live must not open a microphone the device reset unmuted")
            }
        }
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

    /// WhatsApp shows live whatever the device does, so its live is no reason to undo a
    /// mute made by something else; its muted is still followed.
    func testWhatsAppsLiveDoesNotReopenAnOutsideMute() {
        sync.callStarted()
        sync.seen(.whatsapp, muted: false, call: sync.call)
        XCTAssertEqual(decide(.silencedWhileLive, [.whatsapp: .live], mic: false), .nothing)
        XCTAssertEqual(decide(.silencedWhileLive, [.whatsapp: .muted], mic: false),
                       .follow(muted: true, reason: "microphone muted from outside while WhatsApp shows muted",
                               from: .whatsapp))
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


    func testWithTwoAppsOnlyTheMostRecentIsFollowed() {
        bothInMeeting(muted: false)
        XCTAssertEqual(sync.synced, .zoom)
        XCTAssertTrue(isIgnored(change(.teams, muted: true, mic: false)),
                      "Teams joined first: it keeps its own mute")
        XCTAssertEqual(change(.zoom, muted: true, mic: false),
                       .follow(muted: true, reason: "Zoom went muted inside Zoom", from: .zoom))
    }

    func testTheMostRecentAppsUnmuteIsFollowedLikeASingleApp() {
        bothInMeeting(muted: true)
        XCTAssertEqual(change(.zoom, muted: false, mic: true),
                       .follow(muted: false, reason: "Zoom went live inside Zoom", from: .zoom))
    }

    func testWhenTheMostRecentLeavesTheOtherIsKeptInStep() {
        bothInMeeting(muted: true)
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertEqual(sync.synced, .teams)
        XCTAssertEqual(sync.tookOver(.teams, micMuted: true, holding: false), .nothing)
        // Asked to match the muted microphone, under a new number, and seen muted under it.
        _ = sync.command(.meetingSync(.teams))
        sync.seen(.teams, muted: true, call: sync.call)
        XCTAssertEqual(change(.teams, muted: false, mic: true),
                       .follow(muted: false, reason: "Teams went live inside Teams", from: .teams))
    }

    /// Teams went live while Zoom was kept in step, so that was not followed. When Zoom
    /// leaves, the microphone stays muted (Teams is asked to match it), and Teams' old
    /// mute is no evidence for a microphone reopened from outside.
    func testAnAppKeptInStepAgainDoesNotOpenTheMicrophone() {
        bothInMeeting(muted: true)
        XCTAssertTrue(isIgnored(change(.teams, muted: false, mic: true)))
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertEqual(sync.tookOver(.teams, micMuted: true, holding: false), .nothing)
        XCTAssertNil(sync.mutedAt[.teams])
        XCTAssertTrue(isRefused(decide(.reopenedWhileMuted, [.teams: .live], mic: true)))
    }

    func testAnAppKeptInStepAgainWhileAKeyIsDownIsMatchedOnRelease() {
        bothInMeeting(muted: true)
        _ = change(.teams, muted: false, mic: true)
        sync.seen(.zoom, muted: nil, call: sync.call)
        XCTAssertTrue(isIgnored(sync.tookOver(.teams, micMuted: false, holding: true)))
        XCTAssertEqual(sync.awaitingMatch, .teams)
        XCTAssertEqual(sync.keysReleased(), .teams, "matched once the key is up")
        XCTAssertNil(sync.keysReleased())
    }

    func testAnAppKeptInStepAgainThatShowsMutedMutesTheMicrophone() {
        bothInMeeting(muted: false)
        sync.seen(.teams, muted: true, call: sync.call)
        sync.seen(.zoom, muted: nil, call: sync.call)
        guard case .follow(muted: true, _, from: .teams) = sync.tookOver(.teams, micMuted: false, holding: false) else {
            return XCTFail("Teams shows muted over a live microphone: the mute is followed")
        }
    }

    /// With three apps the rule is the same: only the newest is kept in step, and when it
    /// leaves the next newest takes over, not the oldest.
    func testWithThreeAppsTheNewestIsFollowedAndTheNextNewestTakesOver() {
        bothInMeeting(muted: false)
        sync.seen(.whatsapp, muted: false, call: sync.call)
        XCTAssertEqual(sync.synced, .whatsapp)
        XCTAssertTrue(isIgnored(change(.zoom, muted: true, mic: false)))
        XCTAssertEqual(change(.whatsapp, muted: true, mic: false),
                       .follow(muted: true, reason: "WhatsApp went muted inside WhatsApp", from: .whatsapp))
        sync.seen(.whatsapp, muted: nil, call: sync.call)
        XCTAssertEqual(sync.synced, .zoom)
    }

    func testOnlyTheMostRecentAppsAnswerCounts() {
        bothInMeeting(muted: false)
        // Teams, not kept in step, says muted; Zoom says live.
        XCTAssertEqual(decide(.silencedWhileLive, [.teams: .muted, .zoom: .live], mic: false), .openSilenced)
        XCTAssertTrue(sync.isReady(asked: [.teams, .zoom], answered: [.zoom]))
        XCTAssertFalse(sync.isReady(asked: [.teams, .zoom], answered: [.teams]))
    }

    // MARK: - Muted in the app while a key is down

    /// With Hold to Talk on, every press may be a hold until the key is up. A mute made in
    /// Teams before that was ignored as if one were, and never looked at again.
    func testAMuteMadeWhileAKeyIsDownIsFollowedIfItWasATap() {
        sync.callStarted()
        change(muted: true, first: true, mic: true)
        _ = sync.command(.pressed(.shortcut), target: false)
        change(muted: false, mic: false, holding: true)
        XCTAssertTrue(isIgnored(change(muted: true, mic: false, holding: true)))
        guard case .follow(muted: true, _, from: .teams) = sync.settled(.tap(.shortcut), micMuted: false) else {
            return XCTFail("the mute was dropped")
        }
        XCTAssertEqual(sync.settled(.tap(.shortcut), micMuted: false), .nothing, "once")
    }

    func testAMuteTakenBackOrOverruledWhileTheKeyIsDownIsNotFollowed() {
        sync.callStarted()
        change(muted: true, first: true, mic: true)
        _ = sync.command(.pressed(.shortcut), target: false)
        change(muted: true, mic: false, holding: true)
        change(muted: false, mic: false, holding: true)
        XCTAssertEqual(sync.settled(.tap(.shortcut), micMuted: false), .nothing, "live again in Teams")

        change(muted: true, mic: false, holding: true)
        _ = sync.command(.holdEnded(.shortcut), target: false)
        XCTAssertEqual(sync.settled(.tap(.shortcut), micMuted: false), .nothing, "a newer command")
    }

    /// A meeting handed over while a key is down: letting go already tells the app that took
    /// over where the microphone is. Told again, it could be pressed over a mute made since.
    func testAnAppToldByTheReleaseIsNotMatchedAgain() {
        sync.callStarted()
        change(.teams, muted: false, first: true, mic: false)
        change(.zoom, muted: false, first: true, mic: false)
        _ = sync.command(.pressed(.shortcut), target: true)
        sync.meetingEnded(.zoom)
        _ = sync.tookOver(.teams, micMuted: true, holding: true)
        XCTAssertEqual(sync.awaitingMatch, .teams)
        _ = sync.command(.holdEnded(.shortcut), target: false)
        XCTAssertNil(sync.keysReleased())
    }
}
