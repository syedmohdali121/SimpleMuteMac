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
        XCTAssertEqual(pane, .keys)
    }

    func testMissingPermissionOpensPermissions() {
        let pane = SettingsPane.initial(last: "about", shortcutRegistered: true,
                                        singleKeyNeedsPermission: true)
        XCTAssertEqual(pane, .permissions)
    }

    func testKeysComesBeforePermissionsWhenBothNeedAttention() {
        let pane = SettingsPane.initial(last: "general", shortcutRegistered: false,
                                        singleKeyNeedsPermission: true)
        XCTAssertEqual(pane, .keys)
        XCTAssertEqual(SettingsPane.needingAttention(shortcutRegistered: false,
                                                     singleKeyNeedsPermission: true),
                       [.keys, .permissions])
    }

    func testUnwatchableSingleKeyNeedsKeys() {
        XCTAssertEqual(SettingsPane.needingAttention(shortcutRegistered: true,
                                                     singleKeyNeedsPermission: false,
                                                     singleKeyUnavailable: true), [.keys])
    }

    func testWelcomeOnlyOnAManualLaunchUntilSeen() {
        XCTAssertTrue(WelcomeGate.shouldShow(launchedAtLogin: false, welcomeSeen: false))
        XCTAssertFalse(WelcomeGate.shouldShow(launchedAtLogin: true, welcomeSeen: false))
        XCTAssertFalse(WelcomeGate.shouldShow(launchedAtLogin: false, welcomeSeen: true))
    }
}
