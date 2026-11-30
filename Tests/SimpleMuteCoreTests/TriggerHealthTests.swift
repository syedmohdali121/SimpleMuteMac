import XCTest
@testable import SimpleMuteCore

final class TriggerHealthTests: XCTestCase {
    private let fine = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: true, singleKey: "Right Option ⌥")

    func testProblemsNameTheTriggerAndWhereToFixIt() {
        XCTAssertEqual(fine.problems, [])
        let shortcut = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: false)
        XCTAssertEqual(shortcut.problems, ["Shortcut ⌃⌥⌘M isn't working: another app may be using it"])
        XCTAssertEqual(shortcut.pane, .general)
        let permission = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: true, singleKey: "Right Option ⌥",
                                       singleKeyProblem: .needsPermission)
        XCTAssertEqual(permission.problems, ["Right Option ⌥ isn't working: Input Monitoring is off"])
        XCTAssertEqual(permission.pane, .permissions)
        XCTAssertEqual(TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: true, singleKeyProblem: .unavailable).problems, [],
                       "no single key chosen: nothing to be broken")
    }

    func testTheBadgeStaysUntilSeenAndReturnsOnlyForSomethingNew() {
        var alert = TriggerAlert()
        XCTAssertFalse(alert.update(fine))
        XCTAssertFalse(alert.badge)

        let broken = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: true, singleKey: "Right Option ⌥",
                                   singleKeyProblem: .unavailable)
        XCTAssertTrue(alert.update(broken))
        XCTAssertTrue(alert.badge)
        XCTAssertFalse(alert.update(broken), "checked again: nothing new to say")
        alert.acknowledge(alert.current)
        XCTAssertFalse(alert.badge)
        XCTAssertFalse(alert.update(broken), "seen: no badge again for the same problem")

        var worse = broken
        worse.shortcutRegistered = false
        XCTAssertTrue(alert.update(worse))
        XCTAssertTrue(alert.badge, "a new problem is said again")

        alert.acknowledge(alert.current)
        XCTAssertTrue(alert.update(fine))
        XCTAssertTrue(alert.update(broken))
        XCTAssertTrue(alert.badge, "fixed, then broken again: said again")
    }

    /// Review, round 1: acknowledged one problem at a time, and only what the menu showed.
    func testEachProblemIsSaidOnceAndOnlyWhatTheMenuShowedIsSeen() {
        let both = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: false, singleKey: "Right Option ⌥",
                                 singleKeyProblem: .unavailable)
        let keyOnly = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: true, singleKey: "Right Option ⌥",
                                    singleKeyProblem: .unavailable)
        var alert = TriggerAlert()
        alert.update(both)
        alert.acknowledge(alert.current)
        alert.update(keyOnly)
        XCTAssertFalse(alert.badge, "one of two seen problems fixed: the other is no news")

        var late = TriggerAlert()
        late.update(keyOnly)
        let shown = late.current
        late.update(both) // the shortcut broke while the menu was open
        late.acknowledge(shown)
        XCTAssertTrue(late.badge, "a problem the menu never showed is not seen")
    }

    /// Review, round 2: fixed and back while the menu was open is a new occurrence.
    func testAProblemBackWhileTheMenuWasOpenIsNew() {
        let fine = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: true)
        let broken = TriggerHealth(shortcut: "⌃⌥⌘M", shortcutRegistered: false)
        var alert = TriggerAlert()
        alert.update(broken)
        let shown = alert.current
        alert.update(fine)
        alert.update(broken)
        alert.acknowledge(shown)
        XCTAssertTrue(alert.badge)
    }
}
