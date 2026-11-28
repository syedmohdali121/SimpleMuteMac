import Foundation

/// WhatsApp's **Call › Mute Microphone** menu item, the one control SimpleMuteMac reads and
/// presses in WhatsApp for Mac.
///
/// Measured against WhatsApp 26.48.12 on macOS 27.2.1, in 1:1 voice and video calls:
/// - the item's title never changes; its **checkmark** shows the mute, and can be read
///   without the menu being opened;
/// - it is **enabled only during an answered call**: while ringing and after the call it
///   stays in the menu, disabled;
/// - an unchecked item answers the checkmark with "no value", a checked one with "✓";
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
    static let checkmark = "✓"

    /// How the item's checkmark read went.
    public enum Mark: Equatable, Sendable {
        case value(String)
        /// The attribute has no value: how WhatsApp shows an unchecked item.
        case noValue
        /// The read failed (a busy WhatsApp timing out, say) or was not a string.
        case unreadable
    }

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

    /// What one look at a menu item found.
    public enum Reading: Equatable, Sendable {
        /// The item, enabled, and what it shows: a label for the log and whether muted.
        case shows(label: String, muted: Bool)
        /// The item, enabled, but its checkmark could not be read: neither muted nor live,
        /// and not a call ended either.
        case unreadable
        /// Not the item, or disabled: no answered call.
        case absent
    }

    /// Only the answers WhatsApp was seen to give count: no value or an empty mark for
    /// unchecked, "✓" for checked. A failed read taken for "unchecked" would look like an
    /// unmute made inside WhatsApp, and open the microphone; taken for "gone", two in a row
    /// would end the call. `enabled` is nil when it could not be read.
    public static func reading(title: String?, mark: Mark, enabled: Bool?) -> Reading {
        guard isMuteItem(title: title) else { return .absent }
        guard let enabled else { return .unreadable }
        guard enabled else { return .absent }
        switch mark {
        case .noValue: return .shows(label: itemTitle, muted: false)
        case .value(""): return .shows(label: itemTitle, muted: false)
        case .value(let text) where text.replacingOccurrences(of: "\u{200E}", with: "") == checkmark:
            return .shows(label: itemTitle + checkedSuffix, muted: true)
        case .value, .unreadable: return .unreadable
        }
    }

    /// Whether `label`, as `reading` gives it, is still the item's.
    public static func accepts(_ label: String) -> Bool {
        label == itemTitle || label == itemTitle + checkedSuffix
    }
}
