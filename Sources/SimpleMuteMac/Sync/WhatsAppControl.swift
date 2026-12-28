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
    let followsDevice = false

    let process = AXApp(bundleIDs: ["net.whatsapp.WhatsApp"]) { element in
        AXUIElementSetMessagingTimeout(element, 0.25)
    }

    func accepts(_ label: String) -> Bool { WhatsAppMenu.accepts(label) }

    /// Disabled outside an answered call, which reads as no control at all. A title that
    /// fails to read for a passing reason (a busy WhatsApp timing out) is unreadable, not
    /// gone; only an element that no longer exists, or has no title, is gone.
    func read(_ element: AXUIElement) -> ControlReading {
        var value: CFTypeRef?
        let titleRead = AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
        switch titleRead {
        case .success, .noValue, .invalidUIElement, .attributeUnsupported: break
        default: return .unreadable
        }
        let title = (value as? String)?.replacingOccurrences(of: "\u{200E}", with: "")
        switch WhatsAppMenu.reading(title: title,
                                    mark: Self.mark(of: element),
                                    enabled: AX.bool(element, kAXEnabledAttribute as String)) {
        case .shows(let label, let muted): return .shows(label: label, muted: muted)
        case .unreadable: return .unreadable
        case .absent: return .gone
        }
    }

    private static func mark(of element: AXUIElement) -> WhatsAppMenu.Mark {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, kAXMenuItemMarkCharAttribute as CFString, &value)
        switch result {
        case .success:
            if let text = value as? String { return .value(text) }
            Log.write("whatsapp: checkmark is not text (\(value.map { String(describing: type(of: $0)) } ?? "nil"))")
            return .unreadable
        case .noValue: return .noValue
        // WhatsApp rebuilds its menus every few seconds, so a cached item going stale is
        // routine: the adapter finds the new one at once.
        case .invalidUIElement: return .unreadable
        default:
            Log.write("whatsapp: checkmark unreadable (AXError \(result.rawValue))")
            return .unreadable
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
                    if case .gone = read(item) { return nil }
                    return item
                }
            }
        }
        return nil
    }
}
