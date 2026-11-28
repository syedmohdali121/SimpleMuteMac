import XCTest
@testable import SimpleMuteCore

final class WhatsAppMenuTests: XCTestCase {
    private let lrm = "\u{200E}"

    func testCallMenuByIdentifierOrTitle() {
        XCTAssertTrue(WhatsAppMenu.isCallMenu(identifier: "com.whatsapp.menu.call", title: nil))
        XCTAssertTrue(WhatsAppMenu.isCallMenu(identifier: nil, title: lrm + "Call"))
        XCTAssertFalse(WhatsAppMenu.isCallMenu(identifier: "UIMenuChatListIdentifier", title: lrm + "Chat"))
        XCTAssertFalse(WhatsAppMenu.isCallMenu(identifier: nil, title: nil))
    }

    func testCheckmarkIsTheMute() {
        let checked = WhatsAppMenu.reading(title: lrm + "Mute Microphone", mark: .value("✓"), enabled: true)
        XCTAssertEqual(checked?.muted, true)
        XCTAssertEqual(checked?.label, "mute microphone ✓")

        let unchecked = WhatsAppMenu.reading(title: lrm + "Mute Microphone", mark: .noValue, enabled: true)
        XCTAssertEqual(unchecked?.muted, false)
        XCTAssertEqual(unchecked?.label, "mute microphone")
        XCTAssertEqual(WhatsAppMenu.reading(title: "Mute Microphone", mark: .value(""), enabled: true)?.muted, false)
    }

    /// A failed read is no reading: taken for "unchecked", it would look like an unmute
    /// made inside WhatsApp and open the microphone.
    func testAnUnreadableCheckmarkIsNoReading() {
        XCTAssertNil(WhatsAppMenu.reading(title: "Mute Microphone", mark: .unreadable, enabled: true))
        XCTAssertNil(WhatsAppMenu.reading(title: "Mute Microphone", mark: .value("•"), enabled: true),
                     "a mark never seen is not a guess either way")
    }

    /// Ringing and after a call the item is there but disabled: no call to read.
    func testDisabledItemIsNoCall() {
        XCTAssertNil(WhatsAppMenu.reading(title: "Mute Microphone", mark: .value("✓"), enabled: false))
    }

    /// Chat › "Mute" mutes a chat's notifications, and nothing else with "mute" in it is
    /// the microphone.
    func testLookAlikesNeverMatch() {
        for title in ["Mute", lrm + "Mute", "Unmute", "Mute notifications", "Turn Off Camera",
                      "Microphone", "Mute Microphone for everyone"] {
            XCTAssertNil(WhatsAppMenu.reading(title: title, mark: .noValue, enabled: true), title)
        }
    }

    func testAcceptsOnlyItsOwnLabels() {
        XCTAssertTrue(WhatsAppMenu.accepts("mute microphone"))
        XCTAssertTrue(WhatsAppMenu.accepts("mute microphone ✓"))
        XCTAssertFalse(WhatsAppMenu.accepts("mute"))
        XCTAssertFalse(WhatsAppMenu.accepts("mute off"))
    }
}
