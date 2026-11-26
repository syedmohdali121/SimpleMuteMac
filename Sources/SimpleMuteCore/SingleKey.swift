/// A modifier key that mutes on its own when tapped, alongside the key combination.
///
/// Only right-side keys: the left ones carry most everyday shortcuts, and a press of
/// one on its own is common enough to mute by accident. Caps Lock and Fn are left out
/// because macOS acts on them before an event tap sees anything.
public enum SingleKey: String, Codable, CaseIterable, Sendable {
    case rightOption
    case rightCommand

    /// The virtual key code a `flagsChanged` event carries for this key.
    public var keyCode: UInt16 {
        switch self {
        case .rightOption: return 61   // kVK_RightOption
        case .rightCommand: return 54  // kVK_RightCommand
        }
    }

    /// The device-dependent flag bit that is set while this key is down
    /// (NX_DEVICERALTKEYMASK, NX_DEVICERCMDKEYMASK).
    public var deviceMask: UInt64 {
        switch self {
        case .rightOption: return 0x40
        case .rightCommand: return 0x10
        }
    }

    /// The side-independent flag that is set while either key of this kind is down
    /// (maskAlternate, maskCommand). Clear means this key is certainly up.
    public var genericMask: UInt64 {
        switch self {
        case .rightOption: return 0x80000
        case .rightCommand: return 0x100000
        }
    }

    public var displayName: String {
        switch self {
        case .rightOption: return "Right Option ⌥"
        case .rightCommand: return "Right Command ⌘"
        }
    }

    /// The device bits of every modifier key on either side, and Fn. Any of them other
    /// than this key's own means the press is part of a chord.
    public static let modifierBits: UInt64 = 0x207F | 0x800000

    public var otherModifierBits: UInt64 { Self.modifierBits & ~deviceMask }
}
