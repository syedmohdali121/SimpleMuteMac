/// Which key presses may become the global mute shortcut.
public enum ShortcutRules {
    /// F1–F20, which are usable on their own (kVK_F1 … kVK_F20).
    public static let functionKeyCodes: Set<UInt32> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109,
        103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]

    static let escape: UInt32 = 53
    /// Modifier keys themselves, Caps Lock and Fn: never a key of their own here.
    static let modifierKeyCodes: Set<UInt32> = Set(54...63)

    /// Whether a key, with or without modifiers, can be bound. Anything other than a
    /// function key needs a modifier, so plain typing is never taken over.
    public static func isBindable(keyCode: UInt32, hasModifiers: Bool) -> Bool {
        if keyCode == escape || modifierKeyCodes.contains(keyCode) { return false }
        return hasModifiers || functionKeyCodes.contains(keyCode)
    }
}
