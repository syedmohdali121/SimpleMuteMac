/// A meeting app whose own mute is kept in step with the microphone. An app listed here
/// is only synced once an adapter for it is installed.
public enum MeetingApp: String, CaseIterable, Codable, Sendable {
    case teams, zoom, whatsapp, meet

    public var displayName: String {
        switch self {
        case .teams: return "Teams"
        case .zoom: return "Zoom"
        case .whatsapp: return "WhatsApp"
        case .meet: return "Web meetings"
        }
    }

    /// What the app's sessions are called where the user reads about them: WhatsApp is
    /// for casual calls, not meetings.
    public var sessionNoun: String { self == .whatsapp ? "call" : "meeting" }

    /// Whether the app showing live says anything about a microphone muted by something
    /// else. WhatsApp and web meetings (Google Meet, Scaler) neither write their mute into the device nor react to
    /// the device's, so they show live whatever happened to the device.
    public var vouchesForDevice: Bool {
        switch self {
        case .teams, .zoom: return true
        case .whatsapp, .meet: return false
        }
    }

    /// Kept in step through the browser extension rather than Accessibility.
    public var isBrowser: Bool { self == .meet }
}

/// One look at a meeting app's mute, asked for rather than watched.
public enum MeetingReading: Equatable, Sendable {
    case muted, live
    /// No answer: the app is not running, not in a meeting, or not readable.
    case unknown
    /// A press of ours is on its way to the app: whatever it shows this instant is about
    /// to change, and that press may be what moved the device. Not "no opinion".
    case pressing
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

    /// Made by a key that is still down.
    public var keyIsDown: Bool {
        switch self {
        case .pressed, .holdBegan: return true
        case .tap, .holdEnded, .meetingSync: return false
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
        /// The microphone is already there: only the other apps in a meeting are told.
        case inStep(muted: Bool, reason: String, from: MeetingApp)
        /// Tell `app` to show `muted`, to match the microphone; the microphone stays.
        case tell(MeetingApp, muted: Bool, reason: String)
        /// The apps and the microphone all say live, so the device the call is using
        /// must be open.
        case openSilenced
        /// The same by an app's first reading, which may be a label yet to show a mute: the
        /// apps are asked about the device first, if it is silent.
        case confirmSilenced
        /// The mute was kept against something opening the microphone; say so.
        case noticeMuteKept
        /// An unmute in `apps` was not followed: the mute stands, the user is told, and
        /// those apps are muted again to match the microphone.
        case unmuteRefused(String, apps: [MeetingApp])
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

    /// The one app kept in step: the one that joined a meeting most recently. With two in
    /// a meeting at once the other keeps its own mute for now — they share the device,
    /// each reacts to its mute, and kept in step with each other they fought over it.
    public var synced: MeetingApp? { inMeeting.last }
    /// What each app last showed this call: true for muted. Absent until read.
    public private(set) var seen: [MeetingApp: Bool] = [:]
    /// The command each app was last seen muted under. An app showing live is only
    /// trusted to have been unmuted by the user if it showed the mute since the latest
    /// command: otherwise the mute may simply never have reached it.
    public private(set) var mutedAt: [MeetingApp: Int] = [:]
    public private(set) var lastCommand: UserCommand?
    /// An app kept in step again while a key was down, to be matched once it is up.
    public private(set) var awaitingMatch: MeetingApp?
    /// An app muted inside while a key was down, not followed then. If the key turns out to
    /// have been a tap, it is.
    private var mutedWhileHeld: MeetingApp?

    public init() {}

    /// Something opened a microphone. False when a call was already under way.
    @discardableResult
    public mutating func callStarted() -> Bool {
        guard !inCall else { return false }
        inCall = true
        call += 1
        forgetMeetings()
        return true
    }

    /// Nothing has captured for a while: the call is over. False when none was going on.
    @discardableResult
    public mutating func callEnded() -> Bool {
        guard inCall else { return false }
        inCall = false
        forgetMeetings()
        return true
    }

    private mutating func forgetMeetings() {
        inMeeting = []
        seen = [:]
        mutedAt = [:]
        awaitingMatch = nil
        mutedWhileHeld = nil
    }

    /// Numbers a command, which makes any reading taken before it stale. `target` is
    /// where it sends the microphone: an app already showing a mute that is asked for
    /// again counts as seen muted under it.
    public mutating func command(_ command: UserCommand, target: Bool? = nil) -> Int {
        serial += 1
        lastCommand = command
        mutedWhileHeld = nil
        // The app kept in step is told this one, so it need not be matched again after: asked
        // twice, the second could press over a mute made in it since the first.
        if target != nil, awaitingMatch == synced { awaitingMatch = nil }
        if target == true {
            for (app, muted) in seen where muted { mutedAt[app] = serial }
        }
        return serial
    }

    /// A press turned out to be a tap, which stands as it was applied: recorded for what
    /// it was, without telling the meeting apps anything new. A mute made in the app kept
    /// in step while the key was down is followed now.
    @discardableResult
    public mutating func settled(_ command: UserCommand, micMuted: Bool = true) -> Decision {
        lastCommand = command
        guard let app = mutedWhileHeld else { return .nothing }
        mutedWhileHeld = nil
        guard inCall, !micMuted, synced == app, seen[app] == true else { return .nothing }
        return .follow(muted: true, reason: "\(app.displayName) was muted while the key was down", from: app)
    }

    /// An adapter read its app during call `call`, under command `serial`: `muted` is
    /// what it shows, or nil when its mute control is gone — the meeting is over, or the
    /// app quit. A mute read under an older command is what the app showed, but is no
    /// evidence that the latest command reached it.
    public mutating func seen(_ app: MeetingApp, muted: Bool?, call: Int, serial: Int? = nil) {
        guard call == self.call, inCall else { return }
        guard let muted else {
            meetingEnded(app)
            return
        }
        if !inMeeting.contains(app) { inMeeting.append(app) }
        seen[app] = muted
        if muted, (serial ?? self.serial) == self.serial { mutedAt[app] = self.serial }
    }

    /// An unmute in `apps` was refused: the change that showed it is used up, and a
    /// question still waiting on it cannot follow it later. Only a fresh mute, then
    /// unmute, counts again.
    public mutating func refused(_ apps: [MeetingApp]) {
        for app in apps { mutedAt[app] = nil }
    }

    /// `app` is no longer in a meeting, or is no longer synced.
    public mutating func meetingEnded(_ app: MeetingApp) {
        inMeeting.removeAll { $0 == app }
        seen[app] = nil
        mutedAt[app] = nil
        if awaitingMatch == app { awaitingMatch = nil }
    }

    /// `app` is kept in step again: the app that joined a meeting after it has left. What
    /// it did meanwhile was not followed, so it is no evidence of an unmute made inside
    /// it. The caller then asks it to match the microphone; only a mute it shows over a
    /// live microphone moves the microphone first. While a key is down, even for what
    /// turns out to be a tap, the key decides: it is matched once the key is up.
    public mutating func tookOver(_ app: MeetingApp, micMuted: Bool, holding: Bool) -> Decision {
        mutedAt[app] = nil
        guard !holding else {
            awaitingMatch = app
            return .ignore("\(app.displayName) is kept in step again while a key is down; "
                           + "matched to the microphone once it is up")
        }
        awaitingMatch = nil
        guard seen[app] == true, !micMuted else { return .nothing }
        return .follow(muted: true, reason: "\(app.displayName) is kept in step again and shows muted",
                       from: app)
    }

    /// The keys are up: an app kept in step again while they were down, to be matched to
    /// the microphone now, where the key left it.
    public mutating func keysReleased() -> MeetingApp? {
        guard let app = awaitingMatch else { return nil }
        awaitingMatch = nil
        return synced == app ? app : nil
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
            if muted, serial == self.serial { mutedAt[app] = serial }
        }
        guard serial == self.serial else {
            return .ignore("\(name) reading taken before the latest command, dropped")
        }
        guard inCall else { return .ignore("\(name) reading arrived after the call ended") }
        if let synced, synced != app {
            return .ignore("\(name) changed, but \(synced.displayName) joined a meeting more recently "
                           + "and is the one kept in step")
        }
        guard !holding else {
            mutedWhileHeld = muted ? app : nil
            return .ignore("\(name) changed while a key is held, not followed")
        }
        let state = muted ? "muted" : "live"
        let reason = first ? "call started with \(name) \(state)" : "\(name) went \(state) inside \(name)"

        guard muted != micMuted else {
            if muted {
                // The microphone is muted already; another app still showing live is not.
                let live = othersSeenLive(than: app)
                return live.isEmpty ? .nothing : .inStep(muted: true, reason: reason, from: app)
            }
            // Both say live, so the microphone the call is using had better be live too —
            // unless another meeting may want it muted. An app's first reading only says so
            // if its live is about the device: WhatsApp joining live says nothing about a
            // headset that muted the microphone. Unmuting inside it is asking to be heard.
            guard !first || app.vouchesForDevice else { return .nothing }
            guard othersLive(than: app) else { return .nothing }
            return first ? .confirmSilenced : .openSilenced
        }
        if muted { return .follow(muted: true, reason: reason, from: app) }
        if first {
            return .tell(app, muted: true, reason: "\(reason) while the microphone is muted; "
                         + "muting \(name) to match")
        }
        // Not the first reading, so the adapter saw this app muted just before: an unmute
        // made inside it — unless that change was already refused, by a question that
        // read it first.
        guard mutedAt[app] != nil else {
            return .unmuteRefused("\(name) went live, but that unmute was already refused", apps: [app])
        }
        if othersInMeeting(than: app) {
            mutedAt[app] = nil
            return .unmuteRefused("\(name) went live, but another meeting app is in a meeting; "
                                  + "an unmute in one app does not open the microphone", apps: [app])
        }
        return .follow(muted: false, reason: reason, from: app)
    }

    /// Whether a question asked of `asked` can be decided with answers from `answered`:
    /// once every app in a meeting has answered, or every app asked has. An app open but
    /// not in a meeting has nothing to say, and must not hold the decision up.
    public func isReady(asked: Set<MeetingApp>, answered: Set<MeetingApp>) -> Bool {
        answered.isSuperset(of: required(asked))
    }

    private func required(_ asked: Set<MeetingApp>) -> Set<MeetingApp> {
        let meeting = asked.intersection(synced.map { [$0] } ?? [])
        return meeting.isEmpty ? asked : meeting
    }

    /// The apps' answers to `question`, asked of `asked` under command `serial` during
    /// call `call`. An answer is replaced by what its app has shown since, and dropped if
    /// the app has left: only the latest reading of an app still in its meeting counts.
    public func decide(_ question: Question, readings: [MeetingApp: MeetingReading],
                       asked: Set<MeetingApp>, serial: Int, call: Int,
                       micMuted: Bool, holding: Bool) -> Decision {
        guard serial == self.serial, call == self.call else { return .nothing }
        var latest: [MeetingApp: MeetingReading] = [:]
        // Only the app kept in step has a say once one is in a meeting.
        for (app, reading) in readings where asked.contains(app) && (synced == nil || synced == app) {
            switch reading {
            case .pressing, .unknown:
                // Not a reading: nothing the app showed since replaces it.
                latest[app] = reading
            case .muted, .live:
                // Replaced by the latest it showed, or nothing if it has left since.
                latest[app] = seen[app].map { $0 ? .muted : .live } ?? .unknown
            }
        }
        // No answers decide nothing; a press of ours on its way explains the device moving.
        guard !latest.isEmpty, !latest.values.contains(.pressing) else { return .nothing }
        let complete = Set(latest.keys).isSuperset(of: required(asked))
        let live = MeetingApp.allCases.filter { latest[$0] == .live }
        let muted = MeetingApp.allCases.filter { latest[$0] == .muted }
        switch question {
        case .reopenedWhileMuted:
            guard micMuted else { return .nothing }
            guard let app = live.first else {
                // No app says live: a mute anywhere agrees with the one that went back;
                // only when every app asked had nothing to show is the user told.
                return muted.isEmpty && complete ? .noticeMuteKept : .nothing
            }
            let name = app.displayName
            if !muted.isEmpty || live.count > 1 || othersInMeeting(than: app) {
                return .unmuteRefused("microphone opened from outside while \(name) shows live, but "
                                      + "another meeting app is in a meeting; the mute stands", apps: live)
            }
            // Its live says nothing about the device: a page script can set Meet's.
            guard app.vouchesForDevice else {
                return .unmuteRefused("microphone opened from outside; \(name) shows live but does not "
                                      + "follow the device, the mute stands", apps: [app])
            }
            guard mutedAt[app] == self.serial else {
                return .unmuteRefused("microphone opened from outside; \(name) shows live but was not "
                                      + "seen muted since the last command, the mute stands", apps: [app])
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
            // Opening the device is an unmute too: only when the app kept in step says live,
            // and its saying so is about the device.
            guard let synced, live.contains(synced), synced.vouchesForDevice else { return .nothing }
            return .openSilenced
        }
    }

    // One app is kept in step, so there is no other app to weigh against it. These stay
    // as the seam where syncing two at once goes back in.
    private func othersInMeeting(than app: MeetingApp) -> Bool { false }
    private func othersLive(than app: MeetingApp) -> Bool { true }
    public func othersSeenLive(than app: MeetingApp) -> [MeetingApp] { [] }
}
