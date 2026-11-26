import XCTest
@testable import SimpleMuteCore

final class ModifierTapDetectorTests: XCTestCase {

    private let threshold = HoldGesture.holdThreshold

    func testQuickPressAloneIsATap() {
        var detector = ModifierTapDetector()
        XCTAssertNil(detector.keyDown(at: 10))
        XCTAssertEqual(detector.keyUp(at: 10.12), .tap(pressedAt: 10))
        XCTAssertFalse(detector.isPressed)
    }

    func testThresholdBoundary() {
        var detector = ModifierTapDetector()
        _ = detector.keyDown(at: 0)
        XCTAssertEqual(detector.keyUp(at: threshold - 0.001), .tap(pressedAt: 0))
        _ = detector.keyDown(at: 10)
        XCTAssertNil(detector.keyUp(at: 10 + threshold), "at the threshold it is a hold, not a tap")
    }

    func testAnotherKeyMakesItAChord() {
        var detector = ModifierTapDetector()
        _ = detector.keyDown(at: 0)
        _ = detector.otherInput(at: 0.05)   // ⌥E
        XCTAssertNil(detector.keyUp(at: 0.1))
    }

    func testChordDoesNotBecomeAHold() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 0)
        _ = detector.otherInput(at: 0.1)
        XCTAssertNil(detector.tick(at: threshold + 0.1))
        XCTAssertNil(detector.keyUp(at: 2))
    }

    func testRepeatedDownDoesNotRestartTheClock() {
        var detector = ModifierTapDetector()
        _ = detector.keyDown(at: 0)
        _ = detector.keyDown(at: 0.3)
        XCTAssertNil(detector.keyUp(at: 0.5), "measured from the first down")
    }

    func testReleaseDatedBeforeItsPressIsNotATap() {
        var detector = ModifierTapDetector()
        _ = detector.keyDown(at: 10)
        XCTAssertNil(detector.keyUp(at: 5.5))
    }

    func testUpWithoutDownDoesNothing() {
        var detector = ModifierTapDetector()
        XCTAssertNil(detector.keyUp(at: 1))
    }

    func testLongPressWithoutHoldToTalkDoesNothing() {
        var detector = ModifierTapDetector()
        _ = detector.keyDown(at: 0)
        XCTAssertNil(detector.deadline)
        XCTAssertNil(detector.tick(at: 1))
        XCTAssertNil(detector.keyUp(at: 2))
    }

    func testHoldBeginsAtTheThresholdAndEndsOnRelease() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 5)
        XCTAssertEqual(detector.deadline, 5 + threshold)
        XCTAssertNil(detector.tick(at: 5 + threshold - 0.01))
        XCTAssertEqual(detector.tick(at: 5 + threshold), .holdBegan(pressedAt: 5))
        XCTAssertNil(detector.deadline)
        XCTAssertEqual(detector.keyUp(at: 8), .holdEnded)
    }

    func testChordAfterHoldBeganKeepsHolding() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 0)
        _ = detector.tick(at: threshold)
        _ = detector.otherInput(at: 1)
        XCTAssertEqual(detector.keyUp(at: 2), .holdEnded)
    }

    func testLateTimerMakesALongPressANoOp() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 0)
        XCTAssertNil(detector.keyUp(at: threshold + 0.2), "never a tap, and no hold began")
    }

    func testResetMidHoldEndsIt() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 0)
        _ = detector.tick(at: threshold)
        XCTAssertEqual(detector.reset(), .holdEnded)
        XCTAssertNil(detector.keyUp(at: 2), "the release of an abandoned press is ignored")
    }

    func testResetBeforeHoldIsSilent() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 0)
        XCTAssertNil(detector.reset())
        XCTAssertFalse(detector.isPressed)
    }

    func testTapStillWorksWithHoldToTalkOn() {
        var detector = ModifierTapDetector(holdToTalk: true)
        _ = detector.keyDown(at: 0)
        XCTAssertEqual(detector.keyUp(at: 0.1), .tap(pressedAt: 0))
    }
}

final class SingleKeyTests: XCTestCase {

    func testStoredValueRoundTrips() throws {
        for key in SingleKey.allCases {
            XCTAssertEqual(SingleKey(rawValue: key.rawValue), key)
            let data = try JSONEncoder().encode(key)
            XCTAssertEqual(try JSONDecoder().decode(SingleKey.self, from: data), key)
        }
    }

    func testUnknownStoredValueIsNotAKey() {
        XCTAssertNil(SingleKey(rawValue: "leftOption"))
        XCTAssertNil(try? JSONDecoder().decode(SingleKey.self, from: Data("\"capsLock\"".utf8)))
    }

    func testOwnBitIsNotAnOtherModifier() {
        for key in SingleKey.allCases {
            XCTAssertEqual(key.otherModifierBits & key.deviceMask, 0)
            XCTAssertNotEqual(SingleKey.modifierBits & key.deviceMask, 0)
        }
    }
}

final class ShortcutRulesTests: XCTestCase {

    func testFunctionKeysNeedNoModifier() {
        for code in ShortcutRules.functionKeyCodes {
            XCTAssertTrue(ShortcutRules.isBindable(keyCode: code, hasModifiers: false))
        }
        XCTAssertEqual(ShortcutRules.functionKeyCodes.count, 20)
    }

    func testOtherKeysNeedAModifier() {
        XCTAssertFalse(ShortcutRules.isBindable(keyCode: 46, hasModifiers: false))  // M
        XCTAssertTrue(ShortcutRules.isBindable(keyCode: 46, hasModifiers: true))
    }

    func testNeverBindable() {
        XCTAssertFalse(ShortcutRules.isBindable(keyCode: 53, hasModifiers: true))   // Escape
        XCTAssertFalse(ShortcutRules.isBindable(keyCode: 57, hasModifiers: true))   // Caps Lock
        XCTAssertFalse(ShortcutRules.isBindable(keyCode: 63, hasModifiers: false))  // Fn
        XCTAssertFalse(ShortcutRules.isBindable(keyCode: 61, hasModifiers: false))  // Right Option
    }
}
