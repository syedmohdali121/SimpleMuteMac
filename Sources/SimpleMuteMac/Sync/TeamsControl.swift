import AppKit
import ApplicationServices
import SimpleMuteCore

/// Teams' Mute button, found in its meeting window.
///
/// Measured against Teams 26213: locating the button costs about 35 ms, the press
/// itself 0.1 ms, and the label still reads "mute mic" immediately afterwards, turning
/// into "unmute mic" only around 100 ms later. Reading it back straight after the press
/// — which an earlier version did — therefore always returned the previous value, and
/// that is what used to leave the icon showing the opposite of reality.
final class TeamsControl: MuteControl {
    let app = MeetingApp.teams
    let logName = "teams"
    let settle = TeamsSync.settle
    let backgroundSettle = TeamsSync.backgroundSettle
    let followsDevice = true

    let process = AXApp(bundleIDs: ["com.microsoft.teams2", "com.microsoft.teams"]) { element in
        // Chromium-backed views only build a full AX tree once a client asks, and
        // Teams needs both switches: with AXManualAccessibility alone, build 26213
        // exposes 20 nodes per window and no mute button at all. With
        // AXEnhancedUserInterface as well it exposes about 380 and the button
        // appears as an AXButton described "Mute mic".
        AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        // Without this a busy Teams can hang each call for the six second default.
        AXUIElementSetMessagingTimeout(element, 0.25)
    }

    private static let strongLabels: Set<String> = ["mute mic", "unmute mic"]
    private static let rejectWords = ["all", "everyone", "others", "participant",
                                      "chat", "conversation", "notification"]

    /// The real control is described "Mute mic". The Settings window carries checkboxes
    /// like "Keyboard shortcut to unmute — Press and hold Option + Spacebar…", which
    /// contain the word and would otherwise be a plausible fallback. Nothing that long
    /// is a toolbar button.
    private static let maxFallbackLabel = 30

    /// Walks every window rather than guessing from the title. The previous version
    /// ranked windows by English title prefixes, so a Teams running in any other
    /// language fell through to the wrong window and the press silently did nothing.
    ///
    /// Two passes, because a weaker match in one window must never win over the real
    /// control in another: the Settings window contains checkboxes mentioning mute, and
    /// window order is not guaranteed to put the meeting first.
    func accepts(_ label: String) -> Bool { label.contains("mute") }

    func find(in app: AXUIElement) -> AXUIElement? {
        guard let windows = AX.windows(of: app) else { return nil }
        var fallback: AXUIElement?
        for window in windows {
            var budget = 3000
            if let button = search(window, &budget, 0, strongOnly: true) { return button }
            if fallback == nil {
                var budget = 3000
                fallback = search(window, &budget, 0, strongOnly: false)
            }
        }
        return fallback
    }

    private func search(_ element: AXUIElement, _ budget: inout Int, _ depth: Int,
                        strongOnly: Bool) -> AXUIElement? {
        if budget <= 0 || depth > 45 { return nil }
        budget -= 1

        var fallback: AXUIElement?
        let role = AX.string(element, kAXRoleAttribute as String) ?? ""
        if role == "AXButton" || role == "AXCheckBox" || role == "AXToggle" {
            if let text = AX.label(of: element) {
                if Self.strongLabels.contains(text) { return element }
                // Only a button, and only a short label. Checkboxes describing a
                // preference are neither.
                if !strongOnly, role == "AXButton", text.count <= Self.maxFallbackLabel,
                   text.contains("mute"),
                   !Self.rejectWords.contains(where: { text.contains($0) }) {
                    fallback = element
                }
            }
        }

        for child in AX.children(of: element) {
            if let hit = search(child, &budget, depth + 1, strongOnly: strongOnly) { return hit }
        }
        return fallback
    }
}
