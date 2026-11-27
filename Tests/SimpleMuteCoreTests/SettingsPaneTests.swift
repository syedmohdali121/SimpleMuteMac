import XCTest
@testable import SimpleMuteCore

final class SettingsPaneTests: XCTestCase {

    func testOpensOnTheLastPaneWhenNothingNeedsAttention() {
        let pane = SettingsPane.initial(last: "sound", shortcutRegistered: true,
                                        singleKeyNeedsPermission: false)
        XCTAssertEqual(pane, .sound)
    }

    func testMissingOrUnknownLastPaneFallsBackToGeneral() {
        XCTAssertEqual(SettingsPane.initial(last: nil, shortcutRegistered: true,
                                            singleKeyNeedsPermission: false), .general)
        XCTAssertEqual(SettingsPane.initial(last: "fromAFutureVersion", shortcutRegistered: true,
                                            singleKeyNeedsPermission: false), .general)
    }

    func testUnregisteredShortcutWinsOverTheLastPane() {
        let pane = SettingsPane.initial(last: "about", shortcutRegistered: false,
                                        singleKeyNeedsPermission: false)
        XCTAssertEqual(pane, .general)
    }

    func testMissingPermissionOpensPermissions() {
        let pane = SettingsPane.initial(last: "about", shortcutRegistered: true,
                                        singleKeyNeedsPermission: true)
        XCTAssertEqual(pane, .permissions)
    }

    func testGeneralComesBeforePermissionsWhenBothNeedAttention() {
        let pane = SettingsPane.initial(last: "sound", shortcutRegistered: false,
                                        singleKeyNeedsPermission: true)
        XCTAssertEqual(pane, .general)
        XCTAssertEqual(SettingsPane.needingAttention(shortcutRegistered: false,
                                                     singleKeyNeedsPermission: true),
                       [.general, .permissions])
    }

    func testUnwatchableSingleKeyNeedsGeneral() {
        XCTAssertEqual(SettingsPane.needingAttention(shortcutRegistered: true,
                                                     singleKeyNeedsPermission: false,
                                                     singleKeyUnavailable: true), [.general])
    }

    func testWelcomeOnlyOnAManualLaunchUntilSeen() {
        XCTAssertTrue(WelcomeGate.shouldShow(launchedAtLogin: false, welcomeSeen: false))
        XCTAssertFalse(WelcomeGate.shouldShow(launchedAtLogin: true, welcomeSeen: false))
        XCTAssertFalse(WelcomeGate.shouldShow(launchedAtLogin: false, welcomeSeen: true))
    }

    func testReopenAfterASilentLoginLaunchStillShowsTheWelcome() {
        // Login launch: nothing shown, welcome not seen.
        XCTAssertFalse(WelcomeGate.shouldShow(launchedAtLogin: true, welcomeSeen: false))
        // Then opened from Spotlight.
        XCTAssertTrue(WelcomeGate.shouldShowOnReopen(windowOpen: false, welcomeSeen: false))
    }

    func testReopenBringsForwardAWindowAlreadyOpenOrGoesToSettings() {
        XCTAssertFalse(WelcomeGate.shouldShowOnReopen(windowOpen: true, welcomeSeen: false))
        XCTAssertFalse(WelcomeGate.shouldShowOnReopen(windowOpen: false, welcomeSeen: true))
    }
}
