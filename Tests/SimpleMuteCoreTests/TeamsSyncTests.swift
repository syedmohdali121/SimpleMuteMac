import XCTest
@testable import SimpleMuteCore

/// Every case here is a sequence of readings over time, which is what the logs could
/// only show after the fact: a press that had not landed, a change made inside Teams,
/// and a reading taken too soon to tell the two apart.
final class TeamsSyncTests: XCTestCase {

    private let settle = TeamsSync.settle

    // MARK: - Teams moving on its own

    func testFirstReadingOfACallIsReported() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        XCTAssertEqual(sync.read(true, at: 0.4), .changed(muted: true, first: true))
        XCTAssertEqual(sync.read(true, at: 0.9), .nothing, "the same again says nothing new")
    }

    /// The report this exists for: unmuted inside Teams, and the app never heard of it.
    func testChangeMadeInsideTeamsIsReported() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        XCTAssertEqual(sync.read(false, at: 30), .changed(muted: false, first: false))
        XCTAssertEqual(sync.read(true, at: 45), .changed(muted: true, first: false))
    }

    // MARK: - The user's own presses

    func testPressThatLandsIsNotMistakenForAChangeInTeams() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)

        sync.ask(true, serial: 1, at: 2)
        XCTAssertEqual(sync.read(false, at: 2), .press)
        sync.pressed(at: 2)
        XCTAssertEqual(sync.read(false, at: 2.05), .nothing, "the label has not flipped yet")
        XCTAssertEqual(sync.read(true, at: 2 + settle), .settled(pressed: true))
        XCTAssertNil(sync.request)
        XCTAssertEqual(sync.read(true, at: 3), .nothing, "its own press is not news")
    }

    func testTeamsAlreadyThereIsNotPressed() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 1)
        XCTAssertEqual(sync.read(true, at: 1), .settled(pressed: false))
    }

    func testAMuteThatDoesNotLandIsPressedAgainThenGivenUp() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 1)
        var now: TimeInterval = 1
        for _ in 0..<TeamsSync.maxPresses {
            XCTAssertEqual(sync.read(false, at: now), .press)
            sync.pressed(at: now)
            now += settle
        }
        XCTAssertEqual(sync.read(false, at: now), .gaveUp(target: true))
        XCTAssertNil(sync.request)
        XCTAssertEqual(sync.seen, false, "Teams' state is what it is, and later changes count from it")
        XCTAssertEqual(sync.read(false, at: now + 1), .nothing)
    }

    // MARK: - Towards live, once

    /// Issue #23: unmuted with the shortcut, muted inside Teams 0.1 s later. The check found
    /// Teams muted, took that for a press that was lost, and pressed the user back to live.
    func testAMuteMadeInTeamsRightAfterAnUnmuteIsFollowedNotUndone() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)

        sync.ask(false, serial: 1, at: 10)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(true, at: 10 + settle), .mutedSince)
        XCTAssertNil(sync.request, "nothing left that could press again")
        XCTAssertEqual(sync.read(true, at: 11), .nothing)
        XCTAssertEqual(sync.read(false, at: 12), .changed(muted: false, first: false), "an unmute there still counts")
    }

    func testBehindAnotherAppAnUnmuteIsStillGivenItsTimeAndThenBelieved() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 1, at: 1, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 1), .press)
        sync.pressed(at: 1, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 1 + settle), .nothing)
        XCTAssertEqual(sync.read(true, at: 1 + TeamsSync.backgroundSettle), .mutedSince)
    }

    /// Nothing moved, so there is no mute of the user's to undo.
    func testAnUnmuteWhosePressFailedIsPressedAgain() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 1, at: 1)
        XCTAssertEqual(sync.read(true, at: 1), .press)
        sync.pressed(at: 1, outcome: .failed)
        XCTAssertEqual(sync.read(true, at: 1 + settle), .press)
        sync.pressed(at: 1 + settle)
        XCTAssertEqual(sync.read(true, at: 1 + 2 * settle), .mutedSince, "that one landed")
    }

    /// The last press allowed is no different: it landed, so a mute since is the user's.
    func testAnUnmuteThatLandsOnTheLastPressIsBelievedToo() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 1, at: 1)
        for attempt in 0..<TeamsSync.maxPresses {
            let now = 1 + Double(attempt) * settle
            XCTAssertEqual(sync.read(true, at: now), .press)
            sync.pressed(at: now, outcome: attempt == TeamsSync.maxPresses - 1 ? .landed : .failed)
        }
        XCTAssertEqual(sync.read(true, at: 1 + Double(TeamsSync.maxPresses) * settle), .mutedSince)
    }

    /// A busy app that does not answer in time may still carry the press out.
    func testAnUnmuteWhosePressTimedOutIsNotPressedAgain() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 1, at: 1)
        XCTAssertEqual(sync.read(true, at: 1), .press)
        sync.pressed(at: 1, outcome: .unknown)
        XCTAssertNil(sync.inFlight(at: 1.1), "but nothing is built on it")
        XCTAssertEqual(sync.read(true, at: 1 + settle), .mutedSince)
    }

    /// A key let go as a meeting is handed over: its unmute, then one to match the meeting.
    func testTheSameUnmuteAskedTwiceIsPressedOnce() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10)
        sync.ask(false, serial: 2, at: 10.01)
        XCTAssertEqual(sync.read(true, at: 10 + settle), .mutedSince, "muted there since the one press")
    }

    /// Talking with the key down: asking to be heard, and letting go mutes again.
    func testAnUnmuteHeldToTalkIsPressedAgain() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 1, at: 1, held: true)
        XCTAssertEqual(sync.read(true, at: 1), .press)
        sync.pressed(at: 1)
        XCTAssertEqual(sync.read(true, at: 1 + settle), .press)
    }

    /// With Hold to Talk on, every press starts as one that may be held.
    func testAPressThatTurnsOutATapIsNotPressedAgain() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 7, at: 1, held: true)
        XCTAssertEqual(sync.read(true, at: 1), .press)
        sync.pressed(at: 1)
        sync.keyReleased(serial: 6)
        XCTAssertEqual(sync.request?.held, true, "another command's key")
        sync.keyReleased(serial: 7)
        XCTAssertEqual(sync.read(true, at: 1 + settle), .mutedSince)
    }

    /// A remapped mouse button sends the shortcut twice, 8 ms apart. The second press
    /// used to read the label before the first had flipped it, find Teams "already"
    /// where it was going, and leave it the opposite of the microphone. It is not read
    /// at all now: the first press is known to be taking Teams to muted, so the second,
    /// which wants it live, is one more press.
    func testSecondPressInsideTheSettleWindowReversesTheFirst() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)

        sync.ask(true, serial: 1, at: 10)
        XCTAssertEqual(sync.read(false, at: 10), .press)
        sync.pressed(at: 10.001)
        sync.ask(false, serial: 2, at: 10.008)
        XCTAssertEqual(sync.wait(at: 10.009), 0)
        XCTAssertEqual(sync.read(false, at: 10.009), .press,
                       "the label still says live, which is the state before the first press")
        sync.pressed(at: 10.009)

        // Both presses have had their time, and Teams is where the newer one sent it.
        XCTAssertEqual(sync.read(false, at: 10.009 + settle), .settled(pressed: true))
    }

    /// A newer press for what the last one is already bringing about has nothing to
    /// press: it waits for the label like any other.
    func testSecondPressForTheSameStateWaitsForTheFirst() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)

        sync.ask(true, serial: 1, at: 10)
        XCTAssertEqual(sync.read(false, at: 10), .press)
        sync.pressed(at: 10)
        sync.ask(true, serial: 2, at: 10.2)
        XCTAssertGreaterThan(sync.wait(at: 10.2), 0)
        XCTAssertEqual(sync.read(false, at: 10.2), .nothing, "stale: the first press has not shown yet")
        XCTAssertEqual(sync.read(true, at: 10 + settle), .settled(pressed: false))
    }

    /// A press that never reached the button moved nothing, so the next request is not
    /// built on it.
    func testPressThatFailedLeavesNothingToReverse() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)

        sync.ask(true, serial: 1, at: 10)
        XCTAssertEqual(sync.read(false, at: 10), .press)
        sync.pressed(at: 10, outcome: .failed)
        XCTAssertNil(sync.inFlight(at: 10.1))
        sync.ask(false, serial: 2, at: 10.2)
        XCTAssertGreaterThan(sync.wait(at: 10.2), 0)
        XCTAssertEqual(sync.read(false, at: 10 + settle), .settled(pressed: false),
                       "Teams never moved, and is already where it was asked to be")
    }

    // MARK: - Teams behind another app

    /// The Omnissa morning: behind a full-screen remote desktop the label turned up as
    /// much as 1.2 s after the press. Read at half a second, a press that had worked
    /// looked like one that had not, and pressing again took Teams straight back.
    func testPressWithTeamsInTheBackgroundIsGivenLongerToShow() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)

        sync.ask(true, serial: 1, at: 10, inBackground: true)
        XCTAssertEqual(sync.read(false, at: 10), .press)
        sync.pressed(at: 10, inBackground: true)
        XCTAssertEqual(sync.wait(at: 10), TeamsSync.backgroundSettle)
        XCTAssertEqual(sync.read(false, at: 10 + settle), .nothing,
                       "not shown yet is not the same as not landed")
        XCTAssertEqual(sync.read(true, at: 11.2), .nothing)
        XCTAssertEqual(sync.read(true, at: 10 + TeamsSync.backgroundSettle), .settled(pressed: true))
        XCTAssertFalse(sync.followsDevice, "a late label is not Teams following the microphone")
    }

    /// Only the wait grows: a mute that really did not land is still pressed again.
    func testAMuteInTheBackgroundThatDoesNotLandIsStillPressedAgain() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 1, inBackground: true)
        XCTAssertEqual(sync.read(false, at: 1), .press)
        sync.pressed(at: 1, inBackground: true)
        XCTAssertEqual(sync.read(false, at: 1 + TeamsSync.backgroundSettle), .press)
    }

    /// Two keypresses under a second apart behind Omnissa. The second is decided on what
    /// the first did, not on the label from before both.
    func testNewerPressIsDecidedOnWhatABackgroundPressDid() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)

        sync.ask(false, serial: 1, at: 10, inBackground: true)
        _ = sync.read(true, at: 10)
        sync.pressed(at: 10, inBackground: true)
        sync.ask(true, serial: 2, at: 10.8, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 10.8), .press,
                       "the old label would say Teams is already muted, and leave it live")
    }

    /// 16 November, Teams behind another app, unmute / mute / unmute under a second
    /// apart. The mute waited out what was left of the two seconds, the unmute replaced
    /// it, and Teams was never pressed for the mute: it was left live over a microphone
    /// that had been muted at once, and the user ended up muting it inside Teams.
    func testMuteRightAfterAnUnmuteBehindAnotherAppIsNotHeldBack() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)

        sync.ask(false, serial: 1, at: 10, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10.008, inBackground: true)

        sync.ask(true, serial: 2, at: 10.6, inBackground: true)
        XCTAssertEqual(sync.wait(at: 10.6), 0)
        XCTAssertEqual(sync.read(true, at: 10.6), .press, "label still says muted: the unmute has not shown")
        sync.pressed(at: 10.61, inBackground: true)

        sync.ask(false, serial: 3, at: 11.4, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 11.4), .press, "and the next one reverses that in turn")
        sync.pressed(at: 11.41, inBackground: true)

        XCTAssertGreaterThan(sync.wait(at: 11.5), 0, "now it is waited on, to be sure it landed")
        XCTAssertEqual(sync.read(false, at: 11.41 + TeamsSync.backgroundSettle), .settled(pressed: true))
    }

    /// Teams that moves its own mute to the microphone's is left to it, as before: the
    /// press would be the second toggle.
    func testReversingIsLeftToTeamsThatFollowsTheDevice() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        XCTAssertTrue(sync.followsDevice)
        sync.pressed(at: 10.5)
        _ = sync.read(true, at: 10.5 + settle)

        sync.ask(false, serial: 2, at: 20)
        sync.pressed(at: 20.1)   // an earlier request's press, still showing
        sync.ask(true, serial: 3, at: 20.3)
        XCTAssertGreaterThan(sync.wait(at: 20.3), 0)
        XCTAssertEqual(sync.read(true, at: 20.3), .nothing)
    }

    /// Back in front, Teams answers in a tenth of a second again, and is read at the
    /// usual pace.
    func testPressWithTeamsInFrontKeepsTheShortSettle() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10, inBackground: true)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10, inBackground: true)
        _ = sync.read(true, at: 10 + TeamsSync.backgroundSettle)

        sync.ask(false, serial: 2, at: 20)
        XCTAssertEqual(sync.read(true, at: 20), .press)
        sync.pressed(at: 20)
        XCTAssertEqual(sync.wait(at: 20), settle)
        XCTAssertEqual(sync.read(false, at: 20 + settle), .settled(pressed: true))
    }

    /// Teams following the microphone by itself shows as late as a press does.
    func testWaitingForTeamsToFollowTheDeviceIsLongerInTheBackground() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        XCTAssertTrue(sync.followsDevice)
        sync.pressed(at: 10.5)
        _ = sync.read(true, at: 10.5 + settle)

        sync.ask(false, serial: 2, at: 20, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 20 + settle), .nothing)
        XCTAssertEqual(sync.read(false, at: 20 + TeamsSync.backgroundSettle), .settled(pressed: false))
    }

    // MARK: - Teams following the microphone by itself

    /// The K30 call: Teams matched the device mute before the press arrived, and the
    /// press toggled it back. Seen once, the next keypress leaves Teams to it.
    func testFirstPressUndoneMeansTeamsFollowsTheDevice() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)

        sync.ask(true, serial: 1, at: 10)
        XCTAssertEqual(sync.read(false, at: 10), .press)
        sync.pressed(at: 10)
        XCTAssertFalse(sync.followsDevice)
        XCTAssertEqual(sync.read(false, at: 10 + settle), .press, "back where it started")
        XCTAssertTrue(sync.followsDevice)
        sync.pressed(at: 10.5)
        XCTAssertEqual(sync.read(true, at: 10.5 + settle), .settled(pressed: true))

        sync.ask(false, serial: 2, at: 20)
        XCTAssertGreaterThan(sync.wait(at: 20), 0)
        XCTAssertEqual(sync.read(true, at: 20), .nothing,
                       "pressing now is the toggle that undoes Teams following the device")
        XCTAssertEqual(sync.read(true, at: 20.2), .nothing)
        XCTAssertEqual(sync.read(false, at: 20 + settle), .settled(pressed: false))
        XCTAssertTrue(sync.followsDevice, "it did it again, so it is still left to")
    }

    /// An unmute pressed straight away, with nothing known, says nothing about following
    /// the device: a mute press undone later still teaches both directions.
    func testARequestThatNeverWaitedTeachesNothing() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(false, at: 10 + settle), .settled(pressed: true))

        sync.ask(true, serial: 2, at: 20)
        XCTAssertEqual(sync.read(false, at: 20), .press)
        sync.pressed(at: 20)
        XCTAssertEqual(sync.read(false, at: 20 + settle), .press, "undone: Teams followed the device")
        sync.pressed(at: 20.5)
        _ = sync.read(true, at: 20.5 + settle)
        XCTAssertTrue(sync.followsDevice(toward: false), "the unmute pressed at 10 never waited")

        sync.ask(false, serial: 3, at: 30)
        XCTAssertGreaterThan(sync.wait(at: 30), 0)
    }

    /// The same device, minutes later in the same call, stopped doing it. Waiting once
    /// costs half a second of the Teams indicator; waiting every time would cost it on
    /// every keypress.
    func testTeamsThatStopsFollowingTheDeviceIsPressedAgain() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        XCTAssertTrue(sync.followsDevice)
        sync.pressed(at: 10.5)
        _ = sync.read(true, at: 10.5 + settle)

        sync.ask(false, serial: 2, at: 20)
        XCTAssertEqual(sync.read(true, at: 20 + settle), .press)
        XCTAssertFalse(sync.followsDevice(toward: false))
        sync.pressed(at: 20.5)
        XCTAssertEqual(sync.read(false, at: 20.5 + settle), .settled(pressed: true))

        sync.ask(false, serial: 3, at: 30)
        XCTAssertEqual(sync.wait(at: 30), 0)
        XCTAssertEqual(sync.read(true, at: 30), .press, "an unmute straight away, as before")
    }

    /// Teams 26289 follows a device mute within 200 ms, but an unmute a second later or
    /// not at all. An unmute it does not follow must not stop the mutes being waited for:
    /// pressing on top of Teams following the device toggled it back to live.
    func testTeamsFollowingOnlyMutesKeepsMutesWaitedFor() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        // Learned on a mute: the press undid Teams following the device.
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        XCTAssertTrue(sync.followsDevice(toward: true))
        sync.pressed(at: 10.5)
        _ = sync.read(true, at: 10.5 + settle)

        // An unmute it does not follow: pressed, and only that direction is forgotten.
        sync.ask(false, serial: 2, at: 20)
        XCTAssertEqual(sync.read(true, at: 20 + settle), .press)
        sync.pressed(at: 20.5)
        _ = sync.read(false, at: 20.5 + settle)
        XCTAssertFalse(sync.followsDevice(toward: false))
        XCTAssertTrue(sync.followsDevice(toward: true))

        // The next mute still waits for Teams to follow the device, and is not pressed.
        sync.ask(true, serial: 3, at: 30)
        XCTAssertGreaterThan(sync.wait(at: 30), 0)
        XCTAssertEqual(sync.read(true, at: 30 + settle), .settled(pressed: false))
    }

    /// Several keypresses inside the wait are one request: Teams is read once the last
    /// of them has had time to reach it.
    func testWaitingForTeamsRestartsWithEveryPress() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        sync.pressed(at: 10.5)
        _ = sync.read(true, at: 10.5 + settle)

        sync.ask(false, serial: 2, at: 20)
        sync.ask(true, serial: 3, at: 20.3)
        XCTAssertEqual(sync.read(true, at: 20 + settle), .nothing)
        XCTAssertEqual(sync.read(true, at: 20.3 + settle), .settled(pressed: false))
    }

    /// A Teams known to follow the device: the mute that taught it has been and gone.
    private func following() -> TeamsSync {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        sync.pressed(at: 10.5)
        _ = sync.read(true, at: 10.5 + settle)
        return sync
    }

    /// The same mute as #23 with nothing pressed: Teams follows the unmute by itself, the
    /// user mutes it, and at the end of the wait it only looks as if it never followed.
    func testAMuteMadeInTeamsWhileItIsLeftToFollowIsNotUndone() {
        var sync = following()
        sync.ask(false, serial: 2, at: 20)
        XCTAssertTrue(sync.isLeftToFollow(at: 20.1))
        XCTAssertEqual(sync.read(true, at: 20.1), .nothing)
        XCTAssertEqual(sync.read(false, at: 20.2), .settled(pressed: false), "seen to follow, no need to wait on")
        XCTAssertEqual(sync.read(true, at: 20.3), .mutedSince)
    }

    /// Teams can follow within milliseconds, before it is first looked at.
    func testTeamsThatFollowedBeforeTheFirstLookIsSeenToHave() {
        var sync = following()
        sync.ask(false, serial: 2, at: 20)
        XCTAssertEqual(sync.read(false, at: 20.01), .settled(pressed: false))
        XCTAssertEqual(sync.read(true, at: 20.3), .mutedSince, "the user's mute, not pressed away")
    }

    /// Asked for what Teams was already seen to follow to: done, not a wait that ends in a press.
    func testAskedAgainForWhatTeamsShowsIsSettledAtOnce() {
        var sync = following()
        sync.ask(false, serial: 2, at: 20)
        XCTAssertEqual(sync.read(false, at: 20.01), .settled(pressed: false))
        sync.ask(false, serial: 3, at: 20.02)
        XCTAssertEqual(sync.read(false, at: 20.03), .settled(pressed: false))
        XCTAssertEqual(sync.read(true, at: 20.3), .mutedSince)
    }

    /// Unmute, mute, unmute, a mute in between that Teams followed by itself: the last unmute
    /// has not been pressed at all, so muted is not the user's doing.
    func testAnUnmuteAfterAMuteIsNotTakenForTheOneBeforeIt() {
        var sync = following()
        sync.ask(false, serial: 2, at: 20)
        XCTAssertEqual(sync.read(true, at: 20 + settle), .press, "does not follow unmutes")
        sync.pressed(at: 20.5)
        _ = sync.read(false, at: 20.5 + settle)

        sync.ask(false, serial: 3, at: 40, inBackground: true)
        _ = sync.read(false, at: 40)
        sync.ask(true, serial: 4, at: 40.6, inBackground: true)
        sync.ask(false, serial: 5, at: 41.4, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 43), .press)
    }

    /// Unmute right after a mute Teams has not shown yet: still showing live is the old
    /// label, not Teams having followed the unmute.
    func testAnOldLabelIsNotTakenForTeamsHavingFollowed() {
        var sync = following()
        sync.ask(false, serial: 2, at: 20)
        _ = sync.read(false, at: 20.2)
        sync.ask(true, serial: 3, at: 30)
        sync.ask(false, serial: 4, at: 30.1)
        XCTAssertEqual(sync.read(false, at: 30.15), .nothing)
        XCTAssertEqual(sync.read(true, at: 30.2), .nothing, "now it shows the mute")
        XCTAssertEqual(sync.read(true, at: 30.1 + settle), .press)
    }

    /// Zoom and WhatsApp: a mute made there must not teach that they follow the device, or
    /// the next unmute would wait for it, and a short hold to talk would never be sent.
    func testAnAppThatCannotFollowTheDeviceIsNeverLeftToIt() {
        var sync = TeamsSync(settle: 1.5, backgroundSettle: 1.5, canFollowDevice: false)
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(true, at: 11.5), .mutedSince)
        XCTAssertFalse(sync.followsDevice)
        sync.ask(false, serial: 2, at: 20, held: true)
        XCTAssertEqual(sync.read(true, at: 20), .press, "at once")
    }

    func testANewCallForgetsThatTeamsFollowedTheDevice() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 10)
        _ = sync.read(false, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10 + settle)
        XCTAssertTrue(sync.followsDevice)
        sync.end()
        sync.begin(at: 100)
        XCTAssertFalse(sync.followsDevice)
        sync.ask(false, serial: 2, at: 101)
        XCTAssertEqual(sync.read(true, at: 101), .press)
    }

    /// A press waiting on a button that is not on screen yet is never read as Teams
    /// changing its mind once the button turns up.
    func testPressWaitingOnTheButtonIsDeliveredWhenItAppears() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 2)     // still in the lobby: no button to press
        XCTAssertEqual(sync.read(false, at: 30), .press,
                       "the shortcut is the newer word on how this call should be")
    }

    func testPressOverACallInProgressIsDeliveredNotFollowed() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)
        sync.ask(true, serial: 1, at: 20)
        XCTAssertEqual(sync.read(false, at: 24), .press, "not .changed: nothing moved inside Teams")
    }

    // MARK: - Calls starting and ending

    func testACallStartingDropsAPressMadeBeforeIt() {
        var sync = TeamsSync()
        sync.ask(true, serial: 1, at: 0)    // between calls, nothing to press
        sync.begin(at: 5)
        XCTAssertNil(sync.request)
        XCTAssertEqual(sync.read(false, at: 5.4), .changed(muted: false, first: true))
    }

    /// Teams stops one device and starts another when it switches. That is not a new
    /// call, and must not reset what has been seen.
    func testBeginningAgainMidCallChangesNothing() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 3)
        sync.begin(at: 4)
        XCTAssertEqual(sync.seen, true)
        XCTAssertNotNil(sync.request)
    }

    func testEndForgetsTheCall() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 3)
        sync.end()
        XCTAssertFalse(sync.isWatching)
        XCTAssertNil(sync.seen)
        XCTAssertNil(sync.request)
    }

    // MARK: - Scanning for the button

    func testScanningSlowsDownOnceThisIsPlainlyNotACall() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        XCTAssertEqual(sync.scanGap(at: 5), 1.5)
        XCTAssertEqual(sync.scanGap(at: 30), 5)
        XCTAssertEqual(sync.scanGap(at: 600), 15)
    }

    func testAPressWaitingOnTheButtonScansQuicklyForAWhile() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 600)
        XCTAssertEqual(sync.scanGap(at: 601), 1)
        XCTAssertEqual(sync.scanGap(at: 606), 15, "the press has had its chance; back to the slow pace")
    }

    func testPressBetweenCallsScansAtItsOwnPace() {
        var sync = TeamsSync()
        XCTAssertEqual(sync.scanGap(at: 0), 1)
        sync.ask(true, serial: 1, at: 0)
        XCTAssertEqual(sync.scanGap(at: 0.5), 1)
    }

    // MARK: - Meetings coming and going (Phase 3b)

    func testARequestNoMeetingShowedUpForExpires() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(false, serial: 1, at: 1)
        XCTAssertFalse(sync.expire(at: 5, after: 10))
        XCTAssertNotNil(sync.request)
        XCTAssertTrue(sync.expire(at: 12, after: 10))
        XCTAssertNil(sync.request)
        // A meeting joining long after is read for what it is, not pressed.
        XCTAssertEqual(sync.read(true, at: 120), .changed(muted: true, first: true))
    }

    func testARequestAlreadyPressedDoesNotExpire() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 1)
        XCTAssertEqual(sync.read(false, at: 1), .press)
        sync.pressed(at: 1)
        XCTAssertFalse(sync.expire(at: 30, after: 10))
    }

    func testRestartMakesTheNextMeetingAFirstReading() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        XCTAssertEqual(sync.read(true, at: 1), .changed(muted: true, first: true))
        sync.ask(false, serial: 2, at: 2)
        sync.restart(at: 3)
        XCTAssertNil(sync.request)
        XCTAssertEqual(sync.read(false, at: 4), .changed(muted: false, first: true),
                       "a new meeting joining live is a first reading, not an unmute")
    }

    func testCancelUnpressedKeepsAPressInFlight() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        sync.ask(true, serial: 1, at: 1)
        sync.cancelUnpressed()
        XCTAssertNil(sync.request)
        sync.ask(true, serial: 2, at: 2)
        XCTAssertEqual(sync.read(false, at: 2), .press)
        sync.pressed(at: 2)
        sync.cancelUnpressed()
        XCTAssertNotNil(sync.request)
    }

    func testSettleTimesArePerInstance() {
        let zoom = TeamsSync(settle: 1.5, backgroundSettle: 1.5)
        XCTAssertEqual(zoom.settleTime, 1.5)
        XCTAssertEqual(TeamsSync().settleTime, TeamsSync.settle)
    }

    // MARK: - Holding a mute made in Teams (issue #54)

    /// Unmuted at 10 with the shortcut, seen live, and muted inside Teams at 10.35.
    private func mutedInside() -> TeamsSync {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(false, at: 10.04), .nothing, "our own press landing")
        XCTAssertEqual(sync.read(true, at: 10.35), .mutedSince, "at once, not at the check")
        XCTAssertTrue(sync.isHoldingMute(at: 10.36))
        return sync
    }

    func testTeamsGoingLiveOverAMuteIsPressedBackAndNotFollowed() {
        var sync = mutedInside()
        XCTAssertEqual(sync.read(true, at: 10.37), .nothing)
        XCTAssertEqual(sync.read(false, at: 10.42), .takeBack)
        sync.pressed(at: 10.42)
        XCTAssertEqual(sync.read(false, at: 10.44), .nothing, "its label yet to flip")
        XCTAssertEqual(sync.read(true, at: 10.5), .settled(pressed: true), "done as soon as it shows")
        XCTAssertFalse(sync.followsDevice, "putting it back teaches nothing")
        XCTAssertEqual(sync.read(false, at: 11), .takeBack, "and again, while it is held")
    }

    func testACorrectionThatDoesNotLandIsPressedAgain() {
        var sync = mutedInside()
        _ = sync.read(false, at: 10.42)
        sync.pressed(at: 10.42)
        XCTAssertEqual(sync.read(false, at: 10.42 + settle), .press)
        sync.pressed(at: 10.92)
        XCTAssertEqual(sync.read(true, at: 11.5), .settled(pressed: true), "past the hold as well")
    }

    func testAnUnmuteInTeamsAfterTheHoldIsFollowed() {
        var sync = mutedInside()
        let over = 10.35 + TeamsSync.holdTime
        XCTAssertTrue(sync.isHolding(at: over - 0.01))
        XCTAssertFalse(sync.isHoldingMute(at: over))
        XCTAssertEqual(sync.read(false, at: over), .changed(muted: false, first: false))
    }

    /// Kept in step again over a live microphone (issue #56). Unmuted at 10 with the shortcut,
    /// told to the app that then left.
    private func tookOver(_ sync: TeamsSync = TeamsSync(), lastRead muted: Bool = false) -> TeamsSync {
        var sync = sync
        sync.begin(at: 0)
        _ = sync.read(muted, at: 9.8)
        sync.cancelUnpressed()
        sync.takeOver(at: 10.2)
        return sync
    }

    func testTakingOverNeverPressesTowardsLiveAndHoldsAMuteMadeSince() {
        var sync = tookOver()
        XCTAssertEqual(sync.read(false, at: 10.22), .nothing)
        XCTAssertEqual(sync.read(true, at: 10.3), .mutedSince)
        XCTAssertEqual(sync.read(false, at: 10.54), .takeBack, "Teams following the unmute late, over the mute")
        var before = tookOver()
        XCTAssertEqual(before.read(true, at: 10.22), .mutedSince, "made before it took over, and not read until now")
    }

    /// Muted by us at 9 behind another app, then unmuted through the app that left: the label
    /// of that press comes first, and is neither a mute of the user's nor held against live.
    func testTakingOverWaitsForAPressStillToShow() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)
        sync.ask(true, serial: 1, at: 9, inBackground: true)
        XCTAssertEqual(sync.read(false, at: 9), .press)
        sync.pressed(at: 9, inBackground: true)
        sync.cancel()
        sync.takeOver(at: 9.8, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 10.1), .nothing)
        XCTAssertEqual(sync.read(false, at: 10.6), .nothing)
        XCTAssertEqual(sync.read(false, at: 9 + TeamsSync.backgroundSettle), .nothing)
        XCTAssertEqual(sync.read(true, at: 11.3), .mutedSince, "made since, and held")
    }

    /// Unmuted by us at 9 behind another app and seen live since: that press is not waited for,
    /// or a mute Teams then takes back would never be noticed.
    func testTakingOverHoldsAMuteWhileAnEarlierUnmuteSettles() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 9, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 9), .press)
        sync.pressed(at: 9, inBackground: true)
        XCTAssertEqual(sync.read(false, at: 9.6), .nothing)
        sync.cancel()
        sync.takeOver(at: 10)
        XCTAssertEqual(sync.read(true, at: 10.2), .mutedSince)
        XCTAssertEqual(sync.read(false, at: 10.5), .takeBack)
    }

    /// A mute read, but dropped as older than a command, is still what the app remembers.
    func testTakingOverReportsAMuteReadBefore() {
        var sync = tookOver(lastRead: true)
        XCTAssertEqual(sync.read(true, at: 10.22), .mutedSince)
        var zoom = tookOver(TeamsSync(settle: 1.5, backgroundSettle: 1.5, canFollowDevice: false), lastRead: true)
        XCTAssertEqual(zoom.read(true, at: 10.5), .changed(muted: true, first: false))
    }

    func testAfterTakingOverAnUnmuteIsFollowedOnceTheHoldIsOver() {
        var sync = tookOver()
        XCTAssertEqual(sync.read(true, at: 10.3), .mutedSince)
        XCTAssertEqual(sync.read(false, at: 10.3 + TeamsSync.holdTime), .changed(muted: false, first: false))
        var idle = tookOver()
        XCTAssertEqual(idle.read(false, at: 30), .nothing)
        XCTAssertEqual(idle.read(true, at: 31), .changed(muted: true, first: false))
    }

    /// The shortcut again is the user's word, whatever was held.
    func testANewCommandEndsTheHold() {
        var sync = mutedInside()
        sync.ask(false, serial: 2, at: 11)
        XCTAssertFalse(sync.isHoldingMute(at: 11))
        XCTAssertEqual(sync.read(true, at: 11), .press)
        sync.pressed(at: 11)
        XCTAssertEqual(sync.read(false, at: 11.04), .nothing)
        XCTAssertEqual(sync.read(false, at: 11 + settle), .settled(pressed: true))

        var muting = mutedInside()
        muting.ask(true, serial: 2, at: 11)
        XCTAssertFalse(muting.isHolding(at: 11))
        var elsewhere = mutedInside()
        elsewhere.cancelUnpressed()
        XCTAssertFalse(elsewhere.isHolding(at: 10.4), "another app was told")
    }

    /// A mute only seen at the check is held like one seen at once.
    func testAMuteBelievedAtTheCheckIsHeldToo() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10)
        _ = sync.read(true, at: 10)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(true, at: 10 + settle), .mutedSince)
        XCTAssertEqual(sync.read(false, at: 10.6), .takeBack)
    }

    /// Mute, unmute 0.4 s later, and a mute in Teams 0.3 s after that. Ours has shown by then.
    func testAMuteInTeamsAfterQuickShortcutsIsHeld() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(false, at: 0.4)
        sync.ask(true, serial: 1, at: 10)
        XCTAssertEqual(sync.read(false, at: 10), .press)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(true, at: 10.1), .nothing)
        sync.ask(false, serial: 2, at: 10.4)
        XCTAssertEqual(sync.read(true, at: 10.4), .press)
        sync.pressed(at: 10.4)
        XCTAssertEqual(sync.read(false, at: 10.45), .nothing)
        XCTAssertEqual(sync.read(true, at: 10.7), .mutedSince)
    }

    /// A mouse button that fires twice, 8 ms apart: our own mute may show for a moment, or be
    /// missed altogether, and the user's after it is held either way.
    func testAMuteInTeamsAfterADoubleFiringButtonIsHeld() {
        for shown in [true, false] {
            var sync = TeamsSync()
            sync.begin(at: 0)
            _ = sync.read(false, at: 0.4)
            sync.ask(true, serial: 1, at: 10)
            XCTAssertEqual(sync.read(false, at: 10), .press)
            sync.pressed(at: 10)
            sync.ask(false, serial: 2, at: 10.008)
            XCTAssertEqual(sync.read(false, at: 10.008), .press, "reverses it")
            sync.pressed(at: 10.008)
            if shown { XCTAssertEqual(sync.read(true, at: 10.1), .nothing, "ours") }
            XCTAssertEqual(sync.read(false, at: 10.27), .nothing)
            XCTAssertEqual(sync.read(true, at: 10.31), .mutedSince, "the user's")
        }
    }

    /// Unmute, mute, unmute within a tenth of a second, all landing: live is what was asked.
    func testThreeQuickShortcutsEndWhereTheLastOneSaid() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        for (serial, at, mute) in [(1, 10.0, false), (2, 10.04, true), (3, 10.08, false)] {
            sync.ask(mute, serial: serial, at: at)
            XCTAssertEqual(sync.read(true, at: at), .press)
            sync.pressed(at: at)
        }
        XCTAssertEqual(sync.read(false, at: 10.11), .nothing)
        XCTAssertEqual(sync.read(true, at: 10.15), .nothing)
        XCTAssertEqual(sync.read(false, at: 10.19), .nothing)
        XCTAssertEqual(sync.read(false, at: 10.08 + settle), .settled(pressed: true))
    }

    /// Behind another app labels are over a second late, so nothing is made of them until every
    /// command has had its time; the hold then still has all of its own.
    func testBehindAnotherAppTheHoldWaitsForEarlierCommandsAndIsNotCutShort() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        for (serial, at, mute) in [(1, 10.0, false), (2, 10.6, true), (3, 11.4, false)] {
            sync.ask(mute, serial: serial, at: at, inBackground: true)
            XCTAssertEqual(sync.read(true, at: at), .press)
            sync.pressed(at: at, inBackground: true)
        }
        XCTAssertEqual(sync.read(false, at: 11.5), .nothing)
        XCTAssertEqual(sync.read(true, at: 11.8), .nothing, "the mute at 10.6")
        let shown = 11.4 + TeamsSync.backgroundSettle
        XCTAssertEqual(sync.read(false, at: shown), .settled(pressed: true))
        XCTAssertTrue(sync.isHolding(at: shown + 0.9))
        XCTAssertEqual(sync.read(true, at: shown + 0.3), .mutedSince)
    }

    /// One unmute behind another app, showing late, then a mute there that Teams takes back
    /// before the check at two seconds: looked out for all that time, and held for its second.
    func testBehindAnotherAppALateUnmuteIsStillWatchedForAMute() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10, inBackground: true)
        XCTAssertEqual(sync.read(true, at: 10), .press)
        sync.pressed(at: 10, inBackground: true)
        XCTAssertEqual(sync.read(false, at: 11.2), .nothing)
        XCTAssertTrue(sync.isHolding(at: 11.5))
        XCTAssertEqual(sync.read(true, at: 11.5), .mutedSince)
        XCTAssertEqual(sync.read(false, at: 11.6), .takeBack)
        XCTAssertFalse(sync.isHoldingMute(at: 11.5 + TeamsSync.holdTime), "the hold itself is no longer")
    }

    /// With Hold to Talk on, muted in Teams before a quick tap's key is up, and taken back.
    func testAMuteUnderAKeyThatWasOnlyTappedIsHeld() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10, held: true)
        _ = sync.read(true, at: 10)
        sync.pressed(at: 10)
        XCTAssertEqual(sync.read(false, at: 10.04), .nothing)
        XCTAssertEqual(sync.read(true, at: 10.28), .nothing, "may yet be a hold")
        var held = sync
        sync.keyReleased(serial: 1)
        XCTAssertEqual(sync.read(false, at: 10.34), .mutedSince, "taken back already")
        XCTAssertEqual(sync.read(false, at: 10.36), .takeBack)

        held.ask(true, serial: 2, at: 10.9)
        XCTAssertFalse(held.isHolding(at: 10.9), "a real hold: letting go mutes anyway")
    }

    /// Talking for longer than the check takes: the key is still down, and nothing is muted.
    func testATalkKeyStillDownAfterTheCheckIsNotMuted() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10, held: true)
        _ = sync.read(true, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10.1)
        _ = sync.read(true, at: 10.3)
        _ = sync.read(false, at: 10.42)
        XCTAssertEqual(sync.read(false, at: 10 + settle), .settled(pressed: true))
        XCTAssertEqual(sync.read(false, at: 10.52), .nothing)
        XCTAssertEqual(sync.read(false, at: 10.9), .nothing)
    }

    /// Judged by when Teams showed it, not by when the key came up.
    func testASlowTapStillTeachesThatTeamsFollows() {
        var sync = TeamsSync()
        sync.begin(at: 0)
        _ = sync.read(true, at: 0.4)
        sync.ask(false, serial: 1, at: 10, held: true)
        _ = sync.read(true, at: 10)
        sync.pressed(at: 10)
        _ = sync.read(false, at: 10.04)
        XCTAssertEqual(sync.read(true, at: 10.1), .nothing)
        sync.keyReleased(serial: 1)
        XCTAssertEqual(sync.read(true, at: 10.32), .mutedSince)
        XCTAssertTrue(sync.followsDevice(toward: false))
    }

    /// With a microphone Teams follows by itself, our press takes it back within a moment.
    /// Still learned, or every unmute would be undone; the user's own mute teaches nothing.
    func testOnlyAMuteTooFastForAPersonTeachesThatTeamsFollows() {
        XCTAssertFalse(mutedInside().followsDevice)
        for (behind, shows, mutes) in [(false, 10.02, 10.1), (true, 10.6, 10.66)] {
            var sync = TeamsSync()
            sync.begin(at: 0)
            _ = sync.read(true, at: 0.4)
            sync.ask(false, serial: 1, at: 10, inBackground: behind)
            _ = sync.read(true, at: 10)
            sync.pressed(at: 10, inBackground: behind)
            _ = sync.read(false, at: shows)
            XCTAssertEqual(sync.read(true, at: mutes), .mutedSince)
            XCTAssertTrue(sync.followsDevice(toward: false), behind ? "behind, as late as its label" : "in front")
        }
    }

    func testOnlyTeamsIsHeld() {
        var zoom = TeamsSync(settle: 1.5, backgroundSettle: 1.5, canFollowDevice: false)
        zoom.begin(at: 0)
        zoom.ask(false, serial: 1, at: 10)
        _ = zoom.read(true, at: 10)
        zoom.pressed(at: 10)
        XCTAssertFalse(zoom.isHolding(at: 10.1))
        XCTAssertEqual(zoom.read(true, at: 11.5), .mutedSince)
        XCTAssertEqual(zoom.read(false, at: 11.6), .changed(muted: false, first: false))
    }
}
