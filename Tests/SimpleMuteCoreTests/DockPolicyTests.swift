import XCTest
@testable import SimpleMuteCore

final class DockPolicyTests: XCTestCase {
    func testInTheDockWhileAWindowIsOpenOrWhenAskedFor() {
        XCTAssertEqual(DockPolicy.wanted(showInDock: false, windowOpen: false), .accessory)
        XCTAssertEqual(DockPolicy.wanted(showInDock: false, windowOpen: true), .regular)
        XCTAssertEqual(DockPolicy.wanted(showInDock: true, windowOpen: false), .regular,
                       "Show in Dock keeps it there with no window open")
        XCTAssertEqual(DockPolicy.wanted(showInDock: true, windowOpen: true), .regular)
    }
}
