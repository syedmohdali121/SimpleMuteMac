import Foundation

/// WhatsApp's **Call › Mute Microphone** menu item, the one control SimpleMuteMac reads and
/// presses in WhatsApp for Mac.
///
/// Measured against WhatsApp 26.48.12 on macOS 27.2.1, in 1:1 voice and video calls:
/// - the item's title never changes; its **checkmark** shows the mute, and can be read
///   without the menu being opened;
/// - it is **enabled only during an answered call**: while ringing and after the call it
///   stays in the menu, disabled;
/// - every WhatsApp label starts with U+200E (left-to-right mark).
///
/// Chat › "Mute" sits in another menu and mutes a chat's notifications; it must never
/// match, which is why only the Call menu is searched and only the full title matches.
public enum WhatsAppMenu {
    /// The Call menu's identifier, which does not depend on the language.
    public static let callMenuIdentifier = "com.whatsapp.menu.call"
    static let callMenuTitle = "call"
    static let itemTitle = "mute microphone"
    static let checkedSuffix = " ✓"

    /// Text as matched: without WhatsApp's left-to-right marks, trimmed, lowercased.
    public static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{200E}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    public static func isCallMenu(identifier: String?, title: String?) -> Bool {
        if let identifier, normalized(identifier) == callMenuIdentifier { return true }
        return title.map { normalized($0) == callMenuTitle } ?? false
    }

    public static func isMuteItem(title: String?) -> Bool {
        title.map { normalized($0) == itemTitle } ?? false
    }

    /// What the item shows, as a label for the log and whether WhatsApp is muted; nil
    /// when it is not the item or is disabled, which is no answered call.
    public static func reading(title: String?, mark: String?, enabled: Bool) -> (label: String, muted: Bool)? {
        guard enabled, isMuteItem(title: title) else { return nil }
        let muted = !(mark.map(normalized) ?? "").isEmpty
        return (itemTitle + (muted ? checkedSuffix : ""), muted)
    }

    /// Whether `label`, as `reading` gives it, is still the item's.
    public static func accepts(_ label: String) -> Bool {
        label == itemTitle || label == itemTitle + checkedSuffix
    }
}
