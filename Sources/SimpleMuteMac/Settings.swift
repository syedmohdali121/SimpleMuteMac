import Foundation
import SimpleMuteCore

enum Settings {
    private static let shortcutKey = "shortcut"
    private static let soundKey = "soundEnabled"
    private static let askedKey = "askedForAccessibility"
    private static let soundPackKey = "soundPack"
    private static let holdKey = "holdToTalk"
    private static let singleKeyKey = "singleKey"
    private static let singleKeyHoldKey = "singleKeyHold"
    private static let welcomeSeenKey = "welcomeSeen"
    private static let lastPaneKey = "lastSettingsPane"

    static var shortcut: Shortcut {
        get {
            guard let data = UserDefaults.standard.data(forKey: shortcutKey),
                  let value = try? JSONDecoder().decode(Shortcut.self, from: data)
            else { return .standard }
            return value
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: shortcutKey)
        }
    }

    /// On by default: the confirmation tone is the whole point of the feedback work.
    static var soundEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: soundKey) as? Bool ?? true
        }
        set { UserDefaults.standard.set(newValue, forKey: soundKey) }
    }

    static var soundPack: Feedback.Pack {
        get {
            guard let raw = UserDefaults.standard.string(forKey: soundPackKey),
                  let value = Feedback.Pack(rawValue: raw) else { return .click }
            return value
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: soundPackKey) }
    }

    /// Off by default: it changes what an existing muscle-memory press does when it
    /// runs long, and nobody should discover that during a meeting.
    static var holdToTalk: Bool {
        get {
            #if E2E
            if TestHook.isActive, let on = e2eHoldToTalk { return on }
            #endif
            return UserDefaults.standard.bool(forKey: holdKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: holdKey) }
    }

    /// A modifier key that mutes when tapped alone, as well as the shortcut. nil by
    /// default; an unknown stored value, from a later version, reads as none.
    static var singleKey: SingleKey? {
        get { UserDefaults.standard.string(forKey: singleKeyKey).flatMap(SingleKey.init(rawValue:)) }
        set { UserDefaults.standard.set(newValue?.rawValue, forKey: singleKeyKey) }
    }

    /// Holding the single key alone is push-to-talk. Separate from `holdToTalk` and off
    /// by default: a modifier is held all the time while a shortcut is being decided on,
    /// and with this on that opens a muted microphone after 0.4 s.
    static var singleKeyHold: Bool {
        get { UserDefaults.standard.bool(forKey: singleKeyHoldKey) }
        set { UserDefaults.standard.set(newValue, forKey: singleKeyHoldKey) }
    }

    /// Whether `app`'s own mute is kept in step with the microphone. On by default.
    static func syncs(_ app: MeetingApp) -> Bool {
        UserDefaults.standard.object(forKey: "sync." + app.rawValue) as? Bool ?? true
    }

    static func setSyncs(_ app: MeetingApp, _ on: Bool) {
        UserDefaults.standard.set(on, forKey: "sync." + app.rawValue)
    }

    static var syncedApps: Set<MeetingApp> { Set(MeetingApp.allCases.filter(syncs)) }

    /// The first-run welcome has been shown, so it is not shown again on its own.
    static var welcomeSeen: Bool {
        get { UserDefaults.standard.bool(forKey: welcomeSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: welcomeSeenKey) }
    }

    /// The last version whose What's New notes were shown, or had none to show.
    static var whatsNewSeen: String? {
        get { UserDefaults.standard.string(forKey: "whatsNewSeen") }
        set { UserDefaults.standard.set(newValue, forKey: "whatsNewSeen") }
    }

    /// The Settings pane last looked at, as a raw `SettingsPane` value.
    static var lastSettingsPane: String? {
        get { UserDefaults.standard.string(forKey: lastPaneKey) }
        set { UserDefaults.standard.set(newValue, forKey: lastPaneKey) }
    }

    /// On by default: a request to GitHub at most once a day. Off, Check Now still works.
    static var autoCheckUpdates: Bool {
        get { UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoCheckUpdates") }
    }

    /// How long verbose logging stays on once switched on: long enough to catch a problem
    /// again, short enough that nobody is left logging every device for good.
    static let verboseLoggingSpan: TimeInterval = 24 * 3600

    /// When verbose logging switches itself off; nil when it is off.
    static var verboseLoggingUntil: Date? {
        get {
            #if E2E
            // Under the harness, held only in memory: the copy under test shares your settings,
            // and a run cut short must not leave yours changed.
            if TestHook.isActive { return e2eVerboseUntil.flatMap { $0 > Date() ? $0 : nil } }
            #endif
            return (UserDefaults.standard.object(forKey: "verboseLoggingUntil") as? Date).flatMap { $0 > Date() ? $0 : nil }
        }
        set {
            #if E2E
            if TestHook.isActive { e2eVerboseUntil = newValue; return }
            #endif
            UserDefaults.standard.set(newValue, forKey: "verboseLoggingUntil")
        }
    }
    #if E2E
    private static var e2eVerboseUntil: Date?
    /// Set by the harness, in memory only: your own setting is shared with the copy under test.
    static var e2eHoldToTalk: Bool?
    #endif

    /// When a check last found nothing newer.
    static var lastUpdateCheck: Date? {
        get { UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lastUpdateCheck") }
    }

    /// An update just installed, so the version it relaunches as can say so, and notice a
    /// permission macOS no longer grants.
    struct PendingUpdate: Codable {
        var version: String
        var build: Int
        var from: String
        var hadAccessibility: Bool
        var hadInputMonitoring: Bool
        /// Where the version that installed it waits, until this one has started.
        var previous: String?
        /// The file this version creates once it has started, which the relaunch helper
        /// waits for before it lets go of `previous`.
        var ack: String?
        /// Where the update was installed. Only a copy running from there settles it:
        /// another copy elsewhere leaves the record and the backup to the helper.
        var target: String?
        /// When it was installed. The helper is done within about two minutes; a record
        /// much older than that was abandoned.
        var at: Date?
    }

    /// Hidden copies of the app the updater created beside it, so a launch removes only
    /// those, whatever else sits in that folder.
    static var updateJournal: [String] {
        get { UserDefaults.standard.stringArray(forKey: "updateJournal") ?? [] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : newValue, forKey: "updateJournal") }
    }

    static var pendingUpdate: PendingUpdate? {
        get {
            UserDefaults.standard.data(forKey: "pendingUpdate")
                .flatMap { try? JSONDecoder().decode(PendingUpdate.self, from: $0) }
        }
        set {
            UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "pendingUpdate")
        }
    }

    /// So the system prompt is shown once, when the user asks for Teams sync; after
    /// that the button opens System Settings instead.
    static var hasAskedForAccessibility: Bool {
        get { UserDefaults.standard.bool(forKey: askedKey) }
        set { UserDefaults.standard.set(newValue, forKey: askedKey) }
    }
}
