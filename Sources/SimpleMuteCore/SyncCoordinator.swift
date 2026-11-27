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

    public var source: TriggerSource {
        switch self {
        case .tap(let source), .pressed(let source), .holdBegan(let source), .holdEnded(let source):
            return source
        }
    }

    public var label: String {
        switch self {
        case .tap(let source): return "tap from \(source.rawValue)"
        case .pressed(let source): return "press from \(source.rawValue), tap or hold decided on release"
        case .holdBegan(let source): return "hold from \(source.rawValue)"
        case .holdEnded(let source): return "hold released from \(source.rawValue)"
        }
    }
}

/// Decides how the microphone and the meeting apps' own mutes follow each other. Free of
/// Accessibility and of the audio device, so every rule can be tested.
///
/// The microphone is the authority: the user's commands move it first, and the meeting
/// apps are told. A meeting app moving on its own is followed only when that cannot be
/// a stale reading, a call that is over, or a key the user is holding at that moment.
///
/// With more than one meeting app in a meeting, a mute made in any of them is followed,
/// but an unmute made in one is not: being live in one meeting is no authority to open a
/// microphone another meeting, or the user, has muted.
public struct SyncCoordinator {

    public enum Decision: Equatable {
        /// Nothing to do, and nothing worth logging.
        case nothing
        /// Nothing to do, for a reason worth a line in the log.
        case ignore(String)
        /// Move the microphone to `muted`; the app is already there and is not told.
        case follow(muted: Bool, reason: String)
        /// App and microphone both say live, so the device the call uses must be open.
        case openSilenced
        /// The mute was kept against something opening the microphone; say so.
        case noticeMuteKept
    }

    /// Why a meeting app is being asked rather than watched.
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
    /// Meeting apps seen in a meeting this call, in the order they were first seen.
    public private(set) var inMeeting: [MeetingApp] = []
    public private(set) var lastCommand: UserCommand?

    public init() {}

    /// Something opened a microphone. False when a call was already under way.
    @discardableResult
    public mutating func callStarted() -> Bool {
        guard !inCall else { return false }
        inCall = true
        call += 1
        inMeeting = []
        return true
    }

    /// Nothing has captured for a while: the call is over. False when none was going on.
    @discardableResult
    public mutating func callEnded() -> Bool {
        guard inCall else { return false }
        inCall = false
        inMeeting = []
        return true
    }

    /// The user asked for something. Returns the number every meeting app is told it
    /// with, which makes any reading taken before it stale.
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

    /// An app reported it is no longer in a meeting.
    public mutating func meetingEnded(_ app: MeetingApp) {
        inMeeting.removeAll { $0 == app }
    }

    /// An app showed something it was not asked to: the first reading of its meeting, or
    /// a mute changed inside it. `serial` and `call` are the command and call its reading
    /// was taken under; `micMuted` and `holding` are the microphone and the keys right now.
    public mutating func changed(_ app: MeetingApp, muted: Bool, first: Bool, serial: Int,
                                 call: Int, micMuted: Bool, holding: Bool) -> Decision {
        guard call == self.call else {
            return .ignore("\(app.displayName) reading from an earlier call, dropped")
        }
        guard serial == self.serial else {
            return .ignore("\(app.displayName) reading taken before the latest command, dropped")
        }
        guard inCall else { return follow(app, muted, reason: "", micMuted: micMuted, holding: holding) }
        if !inMeeting.contains(app) { inMeeting.append(app) }
        let name = app.displayName
        let state = muted ? "muted" : "live"
        let reason = first ? "call started with \(name) \(state)" : "\(name) went \(state) inside \(name)"
        return follow(app, muted, reason: reason, micMuted: micMuted, holding: holding)
    }

    /// An app's answer to `question`, asked under command `serial` during call `call`.
    public func answered(_ question: Question, by app: MeetingApp, _ reading: MeetingReading,
                         serial: Int, call: Int, micMuted: Bool, holding: Bool) -> Decision {
        guard serial == self.serial, call == self.call else { return .nothing }
        let name = app.displayName
        switch question {
        case .reopenedWhileMuted:
            guard micMuted else { return .nothing }
            switch reading {
            case .live:
                // Not ours to open while another meeting is going on: keep the mute,
                // and say so, the way a look that found nothing does.
                if othersInMeeting(than: app) { return .noticeMuteKept }
                return follow(app, false, reason: "microphone opened from outside while \(name) shows live",
                              micMuted: micMuted, holding: holding)
            case .muted:
                return .nothing
            case .unknown:
                return .noticeMuteKept
            }
        case .silencedWhileLive:
            guard !micMuted else { return .nothing }
            switch reading {
            case .muted:
                return follow(app, true, reason: "microphone muted from outside while \(name) shows muted",
                              micMuted: micMuted, holding: holding)
            case .live:
                // Opening the device is an unmute too, and not one app's to make while
                // another is in a meeting.
                return othersInMeeting(than: app) ? .nothing : .openSilenced
            case .unknown:
                return .nothing
            }
        }
    }

    private func othersInMeeting(than app: MeetingApp) -> Bool {
        inMeeting.contains { $0 != app }
    }

    private func follow(_ app: MeetingApp, _ muted: Bool, reason: String,
                        micMuted: Bool, holding: Bool) -> Decision {
        // A reading still in flight when the call ended describes a call that is over,
        // and acting on it would mute the microphone after its mute was cleared.
        guard inCall else { return .ignore("\(app.displayName) reading arrived after the call ended") }
        // A key held down is the user steering the microphone this very moment.
        guard !holding else { return .ignore("\(app.displayName) changed while a key is held, not followed") }
        guard muted != micMuted else {
            // Both say live, so the microphone the call is using had better be live too —
            // unless another meeting is going on, for which a muted device may be right.
            if muted { return .nothing }
            return othersInMeeting(than: app) ? .nothing : .openSilenced
        }
        if !muted, othersInMeeting(than: app) {
            return .ignore("\(app.displayName) went live, but another meeting app is in a meeting; "
                           + "an unmute in one app does not open the microphone")
        }
        return .follow(muted: muted, reason: reason)
    }
}
