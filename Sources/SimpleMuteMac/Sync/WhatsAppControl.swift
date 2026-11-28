import AppKit
import ApplicationServices
import SimpleMuteCore

/// WhatsApp's **Call › Mute Microphone** item, read by its checkmark (see `WhatsAppMenu`).
///
/// Measured against WhatsApp 26.48.12 on macOS 27.2.1, in 1:1 voice and video calls:
/// - an Accessibility press on the item works with WhatsApp behind another app, takes
///   under a millisecond, and neither shows the menu nor brings WhatsApp forward; it works
///   in the full call window and in the compact view the window's minimise turns into;
/// - the checkmark follows a change 0.1–0.9 s later, pressed here or made inside WhatsApp
///   (its button or ⌃⌘M), in front or behind, without the menu ever being opened;
/// - the call window's own button is not used: the compact view does not expose it;
/// - WhatsApp neither writes its mute into the microphone nor reacts to the device's,
///   so a mute made inside WhatsApp is only ever seen here.
final class WhatsAppControl: MuteControl {
    let app = MeetingApp.whatsapp
    let logName = "whatsapp"
    /// Half a second past the slowest checkmark seen (876 ms), front or back.
    let settle: TimeInterval = 1.5
    let backgroundSettle: TimeInterval = 1.5

    let process = AXApp(bundleIDs: ["net.whatsapp.WhatsApp"]) { element in
        AXUIElementSetMessagingTimeout(element, 0.25)
    }

    func accepts(_ label: String) -> Bool { WhatsAppMenu.accepts(label) }

    /// Disabled outside an answered call, which reads as no control at all; so does a
    /// checkmark that could not be read.
    func read(_ element: AXUIElement) -> (label: String, muted: Bool)? {
        WhatsAppMenu.reading(title: AX.string(element, kAXTitleAttribute as String),
                             mark: Self.mark(of: element),
                             enabled: AX.bool(element, kAXEnabledAttribute as String) ?? false)
    }

    private static func mark(of element: AXUIElement) -> WhatsAppMenu.Mark {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXMenuItemMarkCharAttribute as CFString, &value) {
        case .success: return (value as? String).map { .value($0) } ?? .unreadable
        case .noValue: return .noValue
        default: return .unreadable
        }
    }

    func find(in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &value) == .success,
              let bar = value, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in AX.children(of: bar as! AXUIElement)
        where WhatsAppMenu.isCallMenu(identifier: AX.string(top, "AXIdentifier"),
                                      title: AX.string(top, kAXTitleAttribute as String)) {
            for menu in AX.children(of: top) {
                for item in AX.children(of: menu)
                where WhatsAppMenu.isMuteItem(title: AX.string(item, kAXTitleAttribute as String)) {
                    return read(item) == nil ? nil : item
                }
            }
        }
        return nil
    }
}
