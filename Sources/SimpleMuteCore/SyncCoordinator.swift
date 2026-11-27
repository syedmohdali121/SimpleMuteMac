/// A meeting app whose own mute is kept in step with the microphone. An app listed here
/// is only synced once an adapter for it is installed.
public enum MeetingApp: String, CaseIterable, Codable, Sendable {
    case teams, zoom

    public var displayName: String {
        switch self {
        case .teams: return "Teams"
        case .zoom: return "Zoom"
        }
    }
}

/// One look at a meeting app's mute, asked for rather than watched.
public enum MeetingReading: Equatable, Sendable {
    case muted, live
    /// No answer: the app is not running, not in a meeting, or not readable.
    case unknown
}

/// What made the user's command, for the log and for telling them apart later.
public enum TriggerSource: String, Sendable {
    case shortcut, singleKey, menu, forceUnmute, leftoverClear
    /// Not the user directly: keeping meeting apps in step with each other and with the
    /// microphone, after one of them moved.
    case meetingSync
}

/// Something the user asked for. Meeting apps carry intent and state, never keys: a
/// hold is two commands, its start and its end, each tagged with what made it.
public enum UserCommand: Equatable, Sendable {
    /// A tap, a menu choice, or one of the app's own repairs.
    case tap(TriggerSource)
    /// A key that can be held went down. Acted on at once; whether it was a tap or a
    /// hold is only known on release, and recorded then with `settled(_:)`.
    case pressed(TriggerSource)
    /// A key held past the threshold: the microphone changes while it is down.
    case holdBegan(TriggerSource)
    /// That key let go: the microphone goes back.
    case holdEnded(TriggerSource)
    /// Meeting apps put in step after `MeetingApp` moved, or joined out of step.
    case meetingSync(MeetingApp)

    public var source: TriggerSource {
        switch self {
        case .tap(let source), .pressed(let source), .holdBegan(let source), .holdEnded(let source):
            return source
        case .meetingSync: return .meetingSync
        }
    }

    public var label: String {
        switch self {
        case .tap(let source): return "tap from \(source.rawValue)"
        case .pressed(let source): return "press from \(source.rawValue), tap or hold decided on release"
        case .holdBegan(let source): return "hold from \(source.rawValue)"
        case .holdEnded(let source): return "hold released from \(source.rawValue)"
        case .meetingSync(let app): return "keeping meeting apps in step with \(app.displayName)"
        }
    }
}

/// Decides how the microphone and the meeting apps' own mutes follow each other. Free of
/// Accessibility and of the audio device, so every rule can be tested.
///
/// The microphone is the authority: the user's commands move it first, and the meeting
/// apps are told. A meeting app is followed only when that cannot be a stale reading, a
/// call that is over, or a key the user is holding at that moment, and:
///
/// - **a mute** shown by any app in a meeting is always followed, and the other apps in a
///   meeting are muted to match;
/// - **an unmute** is followed only when it is a change seen in that app — muted, then
///   live — and no other app is in a meeting. Being live in one meeting is no authority
///   to open a microphone another meeting, or the user, has muted. A lone "live", with
///   the app never seen muted, is not an unmute: it may be a press that never landed;
/// - **how a meeting starts** is an observation, not a command: an app that joins live
///   while the microphone is muted is muted to match, rather than opening it.
///
/// Presence comes from the adapters: an app is in a meeting while its mute control can
/// be read, and leaves when it cannot any more or quits.
public struct SyncCoordinator {

    public enum Decision: Equatable {
        /// Nothing to do, and nothing worth logging.
        case nothing
        /// Nothing to do, for a reason worth a line in the log.
        case ignore(String)
        /// Move the microphone to `muted`. `from` already shows it; any other app in a
        /// meeting is to be told.
        case follow(muted: Bool, reason: String, from: MeetingApp)
        /// Tell `app` to show `muted`, to match the microphone; the microphone stays.
        case tell(MeetingApp, muted: Bool, reason: String)
        /// The apps and the microphone all say live, so the device the call is using
        /// must be open.
        case openSilenced
        /// The mute was kept against something opening the microphone; say so.
        case noticeMuteKept
        /// An unmute in an app was not followed; the mute stands and the user is told.
        case unmuteRefused(String)
    }

    /// Why the meeting apps are being asked rather than watched.
    public enum Question: Sendable {
        /// A microphone lost the mute put on it, and the mute is already back on.
        case reopenedWhileMuted
        /// A microphone went quiet while the app says live.
        case silencedWhileLive
    }

    /// Numbers every command. A reading carries the number current when it was taken,
    /// and one taken before a newer command is about a state the user has moved on from.
    public private(set) var serial = 0
    /// Something has a microphone open: a call, as far as this can tell.
    public private(set) var inCall = false
    /// Numbers every call, so a reading from one cannot act on the next.
    public private(set) var call = 0
    /// Meeting apps in a meeting this call, in the order they joined.
    public private(set) var inMeeting: [MeetingApp] = []
    /// What each app last showed this call: true for muted. Absent until read.
    public private(set) var seen: [MeetingApp: Bool] = [:]
    public private(set) var lastCommand: UserCommand?

    public init() {}

    /// Something opened a microphone. False when a call was already under way.
    @discardableResult
    public mutating func callStarted() -> Bool {
        guard !inCall else { return false }
        inCall = true
        call += 1
        inMeeting = []
        seen = [:]
        return true
    }

    /// Nothing has captured for a while: the call is over. False when none was going on.
    @discardableResult
    public mutating func callEnded() -> Bool {
        guard inCall else { return false }
        inCall = false
        inMeeting = []
        seen = [:]
        return true
    }

    /// Numbers a command, which makes any reading taken before it stale.
    public mutating func command(_ command: UserCommand) -> Int {
        serial += 1
        lastCommand = command
        return serial
    }

    /// A press turned out to be a tap, which stands as it was applied: recorded for what
    /// it was, without telling the meeting apps anything new.
    public mutating func settled(_ command: UserCommand) {
        lastCommand = command
    }

    /// An adapter read its app during call `call`: `muted` is what it shows, or nil when
    /// its mute control is gone — the meeting is over, or the app quit.
    public mutating func seen(_ app: MeetingApp, muted: Bool?, call: Int) {
        guard call == self.call, inCall else { return }
        guard let muted else {
            meetingEnded(app)
            return
        }
        if !inMeeting.contains(app) { inMeeting.append(app) }
        seen[app] = muted
    }

    /// `app` is no longer in a meeting, or is no longer synced.
    public mutating func meetingEnded(_ app: MeetingApp) {
        inMeeting.removeAll { $0 == app }
        seen[app] = nil
    }

    /// An app showed something it was not asked to: the first reading of its meeting, or
    /// a mute changed inside it. `serial` and `call` are the command and call its reading
    /// was taken under; `micMuted` and `holding` are the microphone and the keys right now.
    public mutating func changed(_ app: MeetingApp, muted: Bool, first: Bool, serial: Int,
                                 call: Int, micMuted: Bool, holding: Bool) -> Decision {
        let name = app.displayName
        guard call == self.call else { return .ignore("\(name) reading from an earlier call, dropped") }
        // Recorded before anything else is decided: whatever happens to the microphone,
        // this is what the app shows, and it is in a meeting.
        if inCall {
            if !inMeeting.contains(app) { inMeeting.append(app) }
            seen[app] = muted
        }
        guard serial == self.serial else {
            return .ignore("\(name) reading taken before the latest command, dropped")
        }
        guard inCall else { return .ignore("\(name) reading arrived after the call ended") }
        guard !holding else { return .ignore("\(name) changed while a key is held, not followed") }
        let state = muted ? "muted" : "live"
        let reason = first ? "call started with \(name) \(state)" : "\(name) went \(state) inside \(name)"

        guard muted != micMuted else {
            // Both say live, so the microphone the call is using had better be live too —
            // unless another meeting may want it muted.
            if muted { return .nothing }
            return othersLive(than: app) ? .openSilenced : .nothing
        }
        if muted { return .follow(muted: true, reason: reason, from: app) }
        if first {
            return .tell(app, muted: true, reason: "\(reason) while the microphone is muted; "
                         + "muting \(name) to match")
        }
        // Not the first reading, so the adapter saw this app muted just before: an unmute
        // made inside it.
        if othersInMeeting(than: app) {
            return .unmuteRefused("\(name) went live, but another meeting app is in a meeting; "
                                  + "an unmute in one app does not open the microphone")
        }
        return .follow(muted: false, reason: reason, from: app)
    }

    /// The apps' answers to `question`, asked under command `serial` during call `call`.
    /// `seenWhenAsked` is what each app showed when the question was asked, since the
    /// answers themselves are readings. Apps that never answered are not in `readings`:
    /// no answer is no opinion, and on its own says nothing.
    public func decide(_ question: Question, readings: [MeetingApp: MeetingReading],
                       seenWhenAsked: [MeetingApp: Bool], serial: Int, call: Int,
                       micMuted: Bool, holding: Bool) -> Decision {
        guard serial == self.serial, call == self.call, !readings.isEmpty else { return .nothing }
        let live = MeetingApp.allCases.filter { readings[$0] == .live }
        let muted = MeetingApp.allCases.filter { readings[$0] == .muted }
        switch question {
        case .reopenedWhileMuted:
            guard micMuted else { return .nothing }
            // A mute anywhere agrees with the one that went back.
            guard muted.isEmpty else { return .nothing }
            guard let app = live.first else { return .noticeMuteKept }
            let name = app.displayName
            guard live.count == 1, seenWhenAsked[app] == true else {
                return .unmuteRefused("microphone opened from outside; \(name) shows live "
                                      + "but was not seen unmuting, the mute stands")
            }
            guard !othersInMeeting(than: app) else {
                return .unmuteRefused("microphone opened from outside while \(name) shows live, "
                                      + "but another meeting app is in a meeting; the mute stands")
            }
            guard inCall else { return .ignore("answer arrived after the call ended") }
            guard !holding else { return .ignore("\(name) answered while a key is held, not followed") }
            return .follow(muted: false, reason: "microphone opened from outside while \(name) shows live",
                           from: app)
        case .silencedWhileLive:
            guard !micMuted else { return .nothing }
            if let app = muted.first {
                guard inCall else { return .ignore("answer arrived after the call ended") }
                guard !holding else { return .ignore("\(app.displayName) answered while a key is held, not followed") }
                return .follow(muted: true,
                               reason: "microphone muted from outside while \(app.displayName) shows muted",
                               from: app)
            }
            // Opening the device is an unmute too: only when every app in a meeting says live.
            guard !live.isEmpty, inMeeting.allSatisfy({ live.contains($0) }) else { return .nothing }
            return .openSilenced
        }
    }

    private func othersInMeeting(than app: MeetingApp) -> Bool {
        inMeeting.contains { $0 != app }
    }

    /// Every other app in a meeting was last seen live.
    private func othersLive(than app: MeetingApp) -> Bool {
        inMeeting.allSatisfy { $0 == app || seen[$0] == false }
    }
}
