import XCTest
@testable import SimpleMuteCore

final class BridgeProtocolTests: XCTestCase {
    private typealias In = BridgeProtocol.Incoming
    private typealias State = BridgeProtocol.TabState

    func testParsesEachMessage() {
        XCTAssertEqual(In.parse(["type": "hello", "v": 2, "ext": "0.6.0 (8)"]), .hello(version: 2, extensionVersion: "0.6.0 (8)"))
        XCTAssertEqual(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "inApp"]),
                       .state(State(tab: 7, muted: true), cause: .inApp))
        XCTAssertEqual(In.parse(["type": "state", "tab": 7, "muted": false, "cause": "seen", "serial": 3,
                                 "confirmed": false, "joined": 1_795_000_000_000.5]),
                       .state(State(tab: 7, muted: false, confirmed: false, joined: 1_795_000_000_000.5, serial: 3), cause: .seen))
        XCTAssertEqual(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "joined": NSNull()]),
                       .state(State(tab: 7, muted: true), cause: .first))
        XCTAssertEqual(In.parse(["type": "snapshot", "tabs": [["tab": 1, "muted": true, "joined": 5], ["tab": 2, "muted": false]]]),
                       .snapshot([State(tab: 1, muted: true, joined: 5), State(tab: 2, muted: false)]))
        XCTAssertEqual(In.parse(["type": "left", "tab": 7]), .left(tab: 7))
        XCTAssertEqual(In.parse(["type": "bye", "tab": 7]), .bye(tab: 7))
        XCTAssertEqual(In.parse(["type": "ack", "tab": 7, "request": 3, "result": "superseded"]),
                       .ack(tab: 7, request: 3, result: .superseded))
        XCTAssertEqual(In.parse(["type": "checked", "id": 2, "tab": 7, "reading": "unknown"]),
                       .checked(id: 2, tab: 7, reading: .unknown))
    }

    /// A field of the wrong type is a message dropped, never a guess: a JSON `true` is not
    /// a tab number, and a number is not a mute.
    func testMistypedOrMissingFieldsAreDropped() {
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": 1, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "state", "tab": true, "muted": true, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7.5, "muted": true, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "guess"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "command", "serial": "3"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "confirmed": 1]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "joined": "now"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "cause": "inApp"]))
        XCTAssertNil(In.parse(["type": "snapshot", "tabs": [["tab": 1, "muted": true], ["tab": "2", "muted": false]]]),
                     "one bad tab drops the snapshot rather than leaving it out")
        XCTAssertNil(In.parse(["type": "snapshot", "tabs": Array(repeating: ["tab": 1, "muted": true], count: 33)]))
        XCTAssertNil(In.parse(["type": "checked", "id": 2, "tab": "7", "reading": "live"]))
        XCTAssertNil(In.parse(["type": "checked", "id": 2, "reading": "maybe"]))
        XCTAssertNil(In.parse(["type": "setMute", "tab": 7]), "an app-to-extension message is no input")
        XCTAssertNil(In.parse(["tab": 7]))
        XCTAssertNil(In.parse(["type": "ack", "tab": 7, "serial": 3, "result": "shown"]), "version 1's ack has no request")
    }

    /// A site and whether it lets go of the microphone are optional, so an extension from
    /// before 1.1.0 still parses; present, they must be well formed.
    func testSiteFields() {
        XCTAssertEqual(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first",
                                 "site": "Scaler", "releasesMic": true]),
                       .state(State(tab: 7, muted: true, site: "Scaler", releasesMic: true), cause: .first))
        XCTAssertEqual(In.parse(["type": "snapshot", "tabs": [["tab": 1, "muted": false, "site": "Google Meet", "releasesMic": false]]]),
                       .snapshot([State(tab: 1, muted: false, site: "Google Meet")]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "releasesMic": 1]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "site": 3]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "site": ""]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first", "site": "Sc\naler"]))
        XCTAssertNil(In.parse(["type": "state", "tab": 7, "muted": true, "cause": "first",
                               "site": String(repeating: "x", count: 41)]))
    }

    func testOutgoingObjects() {
        XCTAssertEqual(BridgeProtocol.Outgoing.setMute(tab: 7, request: 12, serial: 3, muted: true).object as NSDictionary,
                       ["type": "setMute", "tab": 7, "request": 12, "serial": 3, "muted": true])
        XCTAssertEqual(BridgeProtocol.Outgoing.hello(appVersion: "x").object["v"] as? Int, BridgeProtocol.version)
        XCTAssertEqual(BridgeProtocol.Outgoing.hello(appVersion: "x").object["hold"] as? Bool, true,
                       "without it, the extension keeps tabs that release the microphone from the app")
    }

    /// A reading from a tab that has not yet seen the latest command sent to it keeps its
    /// old number, so the coordinator drops it; otherwise it is as current as the app.
    func testReadingsAreFiledUnderTheCommandTheyFollow() {
        XCTAssertEqual(BridgeProtocol.serial(reported: nil, lastSentToTab: 0, current: 9), 9)
        XCTAssertEqual(BridgeProtocol.serial(reported: 4, lastSentToTab: 4, current: 9), 9,
                       "commands after 4 were never sent to this tab")
        XCTAssertEqual(BridgeProtocol.serial(reported: 3, lastSentToTab: 4, current: 9), 3)
        XCTAssertEqual(BridgeProtocol.serial(reported: nil, lastSentToTab: 4, current: 9), 0)
    }

    func testOnlyTheExtensionsOwnOriginIsAllowed() {
        XCTAssertTrue(BridgeEndpoint.isAllowed(origin: "chrome-extension://geghhhjeichbmidiecodcecehlgndcbp/"))
        XCTAssertTrue(BridgeEndpoint.isAllowed(origin: "chrome-extension://dpmnjppcjnhkegcndjiokmhlefbkadel/"), "the Edge Add-ons copy")
        XCTAssertTrue(BridgeEndpoint.isAllowed(origin: "chrome-extension://neaeglbopppmapihgpgbmmjfhhekiake/"), "the Chrome Web Store copy")
        XCTAssertFalse(BridgeEndpoint.isAllowed(origin: "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"))
        XCTAssertFalse(BridgeEndpoint.isAllowed(origin: "chrome-extension://geghhhjeichbmidiecodcecehlgndcbp"))
        XCTAssertFalse(BridgeEndpoint.isAllowed(origin: ""))
    }

    func testAnOriginNamesItsCopy() {
        XCTAssertEqual(BridgeEndpoint.copy(origin: "chrome-extension://geghhhjeichbmidiecodcecehlgndcbp/")?.name, "from a folder")
        XCTAssertEqual(BridgeEndpoint.copy(origin: "chrome-extension://dpmnjppcjnhkegcndjiokmhlefbkadel/")?.name, "Edge Add-ons")
        XCTAssertEqual(BridgeEndpoint.copy(origin: "chrome-extension://neaeglbopppmapihgpgbmmjfhhekiake/")?.name, "Chrome Web Store")
        XCTAssertNil(BridgeEndpoint.copy(origin: "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa/"))
        XCTAssertEqual(BridgeEndpoint.edgeAddOns.store?.absoluteString,
                       "https://microsoftedge.microsoft.com/addons/detail/dpmnjppcjnhkegcndjiokmhlefbkadel",
                       "the store page names the ID the app accepts")
        XCTAssertEqual(BridgeEndpoint.chromeWebStore.store?.absoluteString,
                       "https://chromewebstore.google.com/detail/neaeglbopppmapihgpgbmmjfhhekiake",
                       "the store page names the ID the app accepts")
    }

    func testConnectionsAreLabelledByCopyAndTwoCopiesInABrowserAreNamed() {
        typealias C = ExtensionConnections.Connection
        let edgeStore = C(browser: "Microsoft Edge", copy: "Edge Add-ons")
        let edgeUnpacked = C(browser: "Microsoft Edge", copy: "from a folder")
        let chrome = C(browser: "Google Chrome", copy: "from a folder")

        XCTAssertEqual(ExtensionConnections.labels([edgeStore, chrome, edgeStore]),
                       ["Google Chrome (from a folder)", "Microsoft Edge (Edge Add-ons)"],
                       "one label per browser and copy, however many windows connect")
        XCTAssertEqual(ExtensionConnections.doubled([edgeStore, chrome, edgeStore]), [],
                       "the same copy twice (two profiles) is not two copies")
        XCTAssertEqual(ExtensionConnections.doubled([edgeStore, edgeUnpacked, chrome]), ["Microsoft Edge"])
        XCTAssertEqual(ExtensionConnections.labels([]), [])
    }

    func testTheBrowserIsNamedFromItsAppEvenWhenChromeRunsFromAClone() {
        XCTAssertEqual(ExtensionConnections.browserName(
            executable: "/Applications/Microsoft Edge.app/Contents/MacOS/Microsoft Edge"), "Microsoft Edge")
        XCTAssertEqual(ExtensionConnections.browserName(
            executable: "/private/var/folders/5p/zs88/X/com.google.Chrome.code_sign_clone/code_sign_clone.gSHZA7/"
                + "Google Chrome.app.bundle/Contents/MacOS/Google Chrome"), "Google Chrome",
            "Chrome's code-sign clone, as seen from a live Chrome")
        XCTAssertEqual(ExtensionConnections.browserName(executable: "/usr/local/bin/chromium"), "/usr/local/bin/chromium")
        XCTAssertEqual(ExtensionConnections.browserName(executable: ""), "unknown browser")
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
                       [.seen(muted: false), .changed(muted: false, first: true)])
        XCTAssertEqual(sessions.current, a)
    }

    /// After the app or the extension restarts, a tab may report a change before a first
    /// reading: one never heard from is still a tab joining.
    func testAnUnknownTabsChangeIsAFirstReading() {
        XCTAssertEqual(sessions.state(a, muted: true, cause: .inApp, confirmed: true),
                       [.seen(muted: true), .changed(muted: true, first: true)])
    }

    func testOnlyTheNewestTabsChangesAreFollowed() {
        _ = sessions.state(a, muted: false, cause: .first, confirmed: true)
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.current, b)
        XCTAssertEqual(sessions.state(a, muted: true, cause: .inApp, confirmed: true), [], "a keeps its own mute")
        XCTAssertEqual(sessions.state(b, muted: true, cause: .inApp, confirmed: true),
                       [.seen(muted: true), .changed(muted: true, first: false)])
    }

    /// Reported out of order, say as tabs reconnect: the one that joined later is still the
    /// one kept in step, and the older one moves nothing.
    func testJoinTimeDecidesWhichTabIsKeptInStep() {
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true, joined: 200)
        XCTAssertEqual(sessions.state(a, muted: true, cause: .first, confirmed: true, joined: 100), [])
        XCTAssertEqual(sessions.current, b)
    }

    func testACommandOrAPlainReadingIsSeenNotAChange() {
        _ = sessions.state(a, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.state(a, muted: true, cause: .command, confirmed: false), [.seen(muted: true)])
        XCTAssertEqual(sessions.state(a, muted: true, cause: .seen, confirmed: true), [.seen(muted: true)])
        XCTAssertEqual(sessions.currentState?.confirmed, true)
    }

    /// When the newest tab leaves, the next newest is kept in step from what it shows, as
    /// a first reading; with none left, nothing is in a meeting.
    func testLeavingHandsOverThenEnds() {
        _ = sessions.state(a, muted: true, cause: .first, confirmed: true)
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.remove(b), [.seen(muted: true), .changed(muted: true, first: true)])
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
        XCTAssertEqual(sessions.removeConnection(2), [.seen(muted: false), .changed(muted: false, first: true)])
        XCTAssertEqual(sessions.removeConnection(1), [.seen(muted: nil)])
    }

    /// A reconnecting browser's tabs arrive together: only the newest is reported, once.
    func testASnapshotReportsOnlyTheTabKeptInStep() {
        let tabs = [BridgeProtocol.TabState(tab: 10, muted: true, joined: 100),
                    BridgeProtocol.TabState(tab: 11, muted: false, joined: 200)]
        XCTAssertEqual(sessions.restore(1, tabs), [.seen(muted: false), .changed(muted: false, first: true)])
        XCTAssertEqual(sessions.current, b)
        XCTAssertEqual(sessions.restore(1, tabs), [], "the same again changes nothing")
        XCTAssertEqual(sessions.restore(1, []), [.seen(muted: nil)])
        XCTAssertEqual(sessions.restore(1, []), [])
    }

    /// A tab on a site that lets go of the microphone while muted holds the call for as long
    /// as it is in its meeting, whichever tab is kept in step.
    func testATabThatReleasesTheMicHoldsTheCall() {
        _ = sessions.state(a, muted: true, cause: .first, confirmed: true, site: "Scaler", releasesMic: true)
        XCTAssertTrue(sessions.holdsCall)
        XCTAssertEqual(sessions.currentSite, "Scaler")
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true, site: "Google Meet")
        XCTAssertTrue(sessions.holdsCall, "a newer Meet tab does not end the class")
        XCTAssertEqual(sessions.currentSite, "Google Meet")
        _ = sessions.remove(a)
        XCTAssertFalse(sessions.holdsCall)
        _ = sessions.restore(2, [BridgeProtocol.TabState(tab: 10, muted: true, site: "Scaler", releasesMic: true)])
        XCTAssertTrue(sessions.holdsCall)
        _ = sessions.removeConnection(2)
        XCTAssertFalse(sessions.holdsCall)
    }

    func testTabsAreCountedPerConnection() {
        _ = sessions.state(a, muted: false, cause: .first, confirmed: true)
        _ = sessions.state(b, muted: false, cause: .first, confirmed: true)
        _ = sessions.state(c, muted: false, cause: .first, confirmed: true)
        XCTAssertEqual(sessions.count(on: 1), 2)
    }
}
