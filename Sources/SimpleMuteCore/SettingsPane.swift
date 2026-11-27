/// The panes of the Settings window, in sidebar order.
public enum SettingsPane: String, CaseIterable, Codable, Sendable {
    case general, keys, sound, permissions, troubleshooting, about

    /// Panes with something the user has to act on: the shortcut is not registered or
    /// the single key cannot be watched (Keys), or the chosen single key is missing
    /// Input Monitoring (Permissions).
    public static func needingAttention(shortcutRegistered: Bool,
                                        singleKeyNeedsPermission: Bool,
                                        singleKeyUnavailable: Bool = false) -> [SettingsPane] {
        var panes: [SettingsPane] = []
        if !shortcutRegistered || singleKeyUnavailable { panes.append(.keys) }
        if singleKeyNeedsPermission { panes.append(.permissions) }
        return panes
    }

    /// The pane Settings opens on when nothing asked for a particular one: the first
    /// pane that needs attention, otherwise the one used last. `last` is the stored raw
    /// value; a missing or unknown one, from a later version, falls back to General.
    public static func initial(last: String?, shortcutRegistered: Bool,
                               singleKeyNeedsPermission: Bool,
                               singleKeyUnavailable: Bool = false) -> SettingsPane {
        if let urgent = needingAttention(shortcutRegistered: shortcutRegistered,
                                         singleKeyNeedsPermission: singleKeyNeedsPermission,
                                         singleKeyUnavailable: singleKeyUnavailable).first {
            return urgent
        }
        return last.flatMap(SettingsPane.init(rawValue:)) ?? .general
    }
}

/// Whether a launch shows the first-run welcome instead of Settings.
public enum WelcomeGate {
    /// Once, on a launch the user made: a launch at login is meant to be silent.
    public static func shouldShow(launchedAtLogin: Bool, welcomeSeen: Bool) -> Bool {
        !launchedAtLogin && !welcomeSeen
    }
}
