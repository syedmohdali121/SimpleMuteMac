import AppKit
import ApplicationServices
import SimpleMuteCore

/// Zoom's "Mute audio" / "Unmute audio" item in its Meeting menu.
///
/// Measured against Zoom 7.2.5 on macOS 27.2:
/// - outside a meeting there is no Meeting menu at all, so finding the item is finding
///   a meeting;
/// - the item's title follows a change about a second after it (1,011–1,026 ms over six
///   presses), in front or behind, without the menu ever being opened;
/// - an Accessibility press on the item works with Zoom behind another app, takes under
///   a millisecond, and neither shows the menu nor brings Zoom forward;
/// - Zoom does not write its mute into the microphone, unlike Teams, so a mute made
///   inside Zoom is only ever seen here.
///
/// The menu also holds the host's "Mute all" and "Ask all to unmute", which must never
/// match: only the exact item titles below do.
final class ZoomControl: MuteControl {
    let app = MeetingApp.zoom
    let logName = "zoom"
    /// Half a second past the measured one, front or back.
    let settle: TimeInterval = 1.5
    let backgroundSettle: TimeInterval = 1.5
    let followsDevice = false

    let process = AXApp(bundleIDs: ["us.zoom.xos"]) { element in
        AXUIElementSetMessagingTimeout(element, 0.25)
    }

    /// The item's titles, lowercased. English for now; another language adds its pair.
    private static let titles: Set<String> = ["mute audio", "unmute audio"]
    private static let menuTitles: Set<String> = ["meeting"]

    /// Only the exact titles: the same element turning into "Join audio" after a
    /// disconnect is no mute control.
    func accepts(_ label: String) -> Bool { Self.titles.contains(label) }

    func find(in app: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXMenuBarAttribute as CFString, &value) == .success,
              let bar = value, CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        for top in AX.children(of: bar as! AXUIElement) {
            guard let title = AX.string(top, kAXTitleAttribute as String)?.lowercased(),
                  Self.menuTitles.contains(title) else { continue }
            for menu in AX.children(of: top) {
                for item in AX.children(of: menu) {
                    if let text = AX.label(of: item), Self.titles.contains(text) { return item }
                }
            }
        }
        return nil
    }
}
