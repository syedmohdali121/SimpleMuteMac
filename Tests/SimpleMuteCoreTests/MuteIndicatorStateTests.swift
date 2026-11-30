import XCTest
@testable import SimpleMuteCore

final class MuteIndicatorStateTests: XCTestCase {
    func testMutedWithAnUnconfirmedInputSaysWhichOne() {
        let state = MuteIndicatorState(isMicActive: true, isMuted: true, unconfirmedInputs: ["Microsoft Teams Audio"])
        XCTAssertTrue(state.isMutedUnconfirmed)
        XCTAssertEqual(state.summary, "Muted, 1 input not confirmed: Microsoft Teams Audio")
        let two = MuteIndicatorState(isMicActive: true, isMuted: true, unconfirmedInputs: ["A", "B"])
        XCTAssertEqual(two.summary, "Muted, 2 inputs not confirmed: A, B")
        XCTAssertFalse(MuteIndicatorState(isMicActive: true, isMuted: true).isMutedUnconfirmed)
        XCTAssertFalse(MuteIndicatorState(isMicActive: false, isMuted: true, unconfirmedInputs: ["A"]).isMutedUnconfirmed)
    }
}
