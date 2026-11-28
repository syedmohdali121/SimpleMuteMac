import XCTest
@testable import SimpleMuteCore

final class WhatsAppMenuTests: XCTestCase {
    private let lrm = "\u{200E}"
    private typealias Reading = WhatsAppMenu.Reading

    func testCallMenuByIdentifierOrTitle() {
        XCTAssertTrue(WhatsAppMenu.isCallMenu(identifier: "com.whatsapp.menu.call", title: nil))
        XCTAssertTrue(WhatsAppMenu.isCallMenu(identifier: nil, title: lrm + "Call"))
        XCTAssertFalse(WhatsAppMenu.isCallMenu(identifier: "UIMenuChatListIdentifier", title: lrm + "Chat"))
        XCTAssertFalse(WhatsAppMenu.isCallMenu(identifier: nil, title: nil))
    }

    func testCheckmarkIsTheMute() {
        XCTAssertEqual(WhatsAppMenu.reading(title: lrm + "Mute Microphone", mark: .value("✓"), enabled: true),
                       .shows(label: "mute microphone ✓", muted: true))
        XCTAssertEqual(WhatsAppMenu.reading(title: "Mute Microphone", mark: .value(lrm + "✓"), enabled: true),
                       .shows(label: "mute microphone ✓", muted: true))
        XCTAssertEqual(WhatsAppMenu.reading(title: lrm + "Mute Microphone", mark: .noValue, enabled: true),
                       .shows(label: "mute microphone", muted: false))
        XCTAssertEqual(WhatsAppMenu.reading(title: "Mute Microphone", mark: .value(""), enabled: true),
                       .shows(label: "mute microphone", muted: false))
    }

    /// A failed read is neither muted nor live, nor a call ended: taken for "unchecked" it
    /// would look like an unmute made inside WhatsApp and open the microphone; taken for
    /// "gone", two in a row would end the call.
    func testAnUnreadableItemIsNeitherAStateNorALeave() {
        for mark: WhatsAppMenu.Mark in [.unreadable, .value("•"), .value(" "), .value(lrm)] {
            XCTAssertEqual(WhatsAppMenu.reading(title: "Mute Microphone", mark: mark, enabled: true),
                           .unreadable, "\(mark)")
        }
        XCTAssertEqual(WhatsAppMenu.reading(title: "Mute Microphone", mark: .noValue, enabled: nil), .unreadable)
    }

    /// Ringing and after a call the item is there but disabled: no call to read.
    func testDisabledItemIsNoCall() {
        XCTAssertEqual(WhatsAppMenu.reading(title: "Mute Microphone", mark: .value("✓"), enabled: false), .absent)
    }

    /// Chat › "Mute" mutes a chat's notifications, and nothing else with "mute" in it is
    /// the microphone.
    func testLookAlikesNeverMatch() {
        for title in ["Mute", lrm + "Mute", "Unmute", "Mute notifications", "Turn Off Camera",
                      "Microphone", "Mute Microphone for everyone"] {
            XCTAssertEqual(WhatsAppMenu.reading(title: title, mark: .noValue, enabled: true), .absent, title)
        }
        XCTAssertEqual(WhatsAppMenu.reading(title: nil, mark: .noValue, enabled: true), .absent)
    }

    func testAcceptsOnlyItsOwnLabels() {
        XCTAssertTrue(WhatsAppMenu.accepts("mute microphone"))
        XCTAssertTrue(WhatsAppMenu.accepts("mute microphone ✓"))
        XCTAssertFalse(WhatsAppMenu.accepts("mute"))
        XCTAssertFalse(WhatsAppMenu.accepts("mute off"))
    }
}
