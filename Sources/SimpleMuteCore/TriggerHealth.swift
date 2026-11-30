/// Whether the ways to mute still work: the shortcut, and the single key if one is chosen.
/// The icon is hidden while nothing listens, so a trigger that stopped working would only
/// be noticed at the worst moment, pressing it in a call.
public struct TriggerHealth: Equatable, Sendable {
    public enum SingleKeyProblem: Equatable, Sendable {
        /// Chosen, but Input Monitoring is not granted (never, or revoked since).
        case needsPermission
        /// Granted, but macOS would not let the key be watched, or stopped it.
        case unavailable
    }

    public var shortcut: String
    public var shortcutRegistered: Bool
    public var singleKey: String?
    public var singleKeyProblem: SingleKeyProblem?

    public init(shortcut: String, shortcutRegistered: Bool, singleKey: String? = nil,
                singleKeyProblem: SingleKeyProblem? = nil) {
        self.shortcut = shortcut
        self.shortcutRegistered = shortcutRegistered
        self.singleKey = singleKey
        self.singleKeyProblem = singleKey == nil ? nil : singleKeyProblem
    }

    /// One line per trigger that does not work, for the menu.
    public var problems: [String] {
        var lines: [String] = []
        if !shortcutRegistered { lines.append("Shortcut \(shortcut) isn't working: another app may be using it") }
        if let singleKey, let singleKeyProblem {
            switch singleKeyProblem {
            case .needsPermission: lines.append("\(singleKey) isn't working: Input Monitoring is off")
            case .unavailable: lines.append("\(singleKey) isn't working: macOS stopped watching the key")
            }
        }
        return lines
    }

    /// Where in Settings it is fixed.
    public var pane: SettingsPane {
        shortcutRegistered && singleKeyProblem == .needsPermission ? .permissions : .general
    }
}

/// Says each problem once: the badge stays until a menu showing it has been seen, and
/// comes back for a problem not seen yet. One that is fixed is forgotten, so it is said
/// again if it comes back.
public struct TriggerAlert: Equatable, Sendable {
    public private(set) var health: TriggerHealth?
    private var seen: Set<String> = []

    public init() {}

    public var badge: Bool { (health?.problems ?? []).contains { !seen.contains($0) } }

    /// Returns whether anything shown changed.
    @discardableResult
    public mutating func update(_ next: TriggerHealth) -> Bool {
        let before = (health?.problems ?? [], badge)
        health = next
        seen.formIntersection(next.problems)
        return before != (next.problems, badge)
    }

    /// A menu showing `shown` was opened and closed: those have been seen, and only those
    /// still current (one that appeared while it was open was not in it).
    public mutating func acknowledge(_ shown: [String]) {
        seen.formUnion(Set(shown).intersection(health?.problems ?? []))
    }
}
