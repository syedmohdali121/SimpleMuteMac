import XCTest
@testable import SimpleMuteCore

final class BridgeProtocolTests: XCTestCase {
    private typealias In = BridgeProtocol.Incoming

    func testParsesEachMessage() {
        XCTAssertEqual(In.parse(["type": "hello", "v": 1, "ext": "0.6.0"]), .hello(version: 1, extensionVersion: "0.6.0"))
        XCTAssertEqual(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "inApp"]),
                       .state(tab: 7, muted: true, cause: .inApp, serial: nil, confirmed: true))
        XCTAssertEqual(In.parse(["type": "state", "tab": 7, "muted": false, "cause": "command", "serial": 3, "confirmed": false]),
                       .state(tab: 7, muted: false, cause: .command, serial: 3, confirmed: false))
        XCTAssertEqual(In.parse(["type": "left", "tab": 7]), .left(tab: 7))
        XCTAssertEqual(In.parse(["type": "bye", "tab": 7]), .bye(tab: 7))
        XCTAssertEqual(In.parse(["type": "ack", "tab": 7, "serial": 3, "result": "gaveUp"]),
                       .ack(tab: 7, serial: 3, result: .gaveUp))
        XCTAssertEqual(In.parse(["type": "checked", "id": 2, "reading": "unknown"]), .checked(id: 2, reading: .unknown))
    }

    /// A field of the wrong type is a message dropped, never a guess: a JSON `true` is not
    /// a tab number, and a number is not a mute.
    func testMistypedOrMissingFieldsAreDropped() {
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": 1, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "state", "tab": true, "muted": true, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7.5, "muted": true, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "guess"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "command", "serial": "3"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "checked", "id": 2, "reading": "maybe"]))
        XCTAssertNil(In.parse(["type": "setMute", "tab": 7]), "an app-to-extension message is no input")
        XCTAssertNil(In.parse(["tab": 7]))
    }

    func testOutgoingObjects() {
        XCTAssertEqual(BridgeProtocol.Outgoing.setMute(tab: 7, serial: 3, muted: true).object as NSDictionary,
                       ["type": "setMute", "tab": 7, "serial": 3, "muted": true])
        XCTAssertEqual(BridgeProtocol.Outgoing.hello(appVersion: "x").object["v"] as? Int, BridgeProtocol.version)
    }
}

final class BrowserSessionsTests: XCTestCase {
    private var sessions = BrowserSessions()
    private let a = BrowserSessions.Tab(connection: 1, tab: 10)
    private let b = BrowserSessions.Tab(connection: 1, tab: 11)
    private let c = BrowserSessions.Tab(connection: 2, tab: 10)

    override func setUp() { sessions = BrowserSessions() }

    func testATabJoiningIsAFirstReading() {
        XCTAssertEqual(sessions.state(a, muted: false, cause: .first, confirmed: true),
                       [.changed(muted: false, first: true), .seen(muted: false)])
        XCTAssertEqual(sessions.current, a)
    }

    /// After the app or the extension restarts, a tab may report a change before a first
    /// reading: one never heard from is still a tab joining.
    func testAnUnknownTabsChangeIsAFirstReading() {
        XCTAssertEqual(sessions.state(a, muted: true, cause: .inApp, confirmed: true),
                       [.changed(muted: true, first: true), .seen(muted: true)])
    }

    func testOnlyTheNewestTabsChangesAreFollowed() {
        _ = sessions.state(a, muted: false, cause: .first, confirmed: true)
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.current, b)
        XCTAssertEqual(sessions.state(a, muted: true, cause: .inApp, confirmed: true), [], "a keeps its own mute")
        XCTAssertEqual(sessions.state(b, muted: true, cause: .inApp, confirmed: true),
                       [.changed(muted: true, first: false), .seen(muted: true)])
    }

    func testACommandTakingEffectIsSeenNotAChange() {
        _ = sessions.state(a, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.state(a, muted: true, cause: .command, confirmed: false), [.seen(muted: true)])
        XCTAssertEqual(sessions.currentState?.confirmed, false)
    }

    /// When the newest tab leaves, the next newest is kept in step from what it shows, as
    /// a first reading; with none left, nothing is in a meeting.
    func testLeavingHandsOverThenEnds() {
        _ = sessions.state(a, muted: true, cause: .first, confirmed: true)
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.remove(b), [.changed(muted: true, first: true), .seen(muted: true)])
        XCTAssertEqual(sessions.remove(b), [], "gone already")
        XCTAssertEqual(sessions.remove(a), [.seen(muted: nil)])
        XCTAssertTrue(sessions.isEmpty)
    }

    func testAnOlderTabLeavingChangesNothing() {
        _ = sessions.state(a, muted: true, cause: .first, confirmed: true)
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.remove(a), [])
        XCTAssertEqual(sessions.current, b)
    }

    func testABrowserDisconnectingTakesItsTabs() {
        _ = sessions.state(a, muted: false, cause: .first, confirmed: true)
        _ = sessions.state(c, muted: true, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.removeConnection(2), [.changed(muted: false, first: true), .seen(muted: false)])
        XCTAssertEqual(sessions.removeConnection(1), [.seen(muted: nil)])
    }
}
