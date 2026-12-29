import Foundation

/// Keeps the Teams Mute button and the microphone in step, in both directions.
///
/// Pressing the button whenever the shortcut was pressed was only ever half of it. One
/// week of logs shows the other half going wrong: unmute inside Teams — its own button,
/// its own shortcut, a headset whose button Teams listens to — and the app never heard
/// of it, because it read the button exactly once per call, when the call began. Teams
/// showed you live over a microphone that was still muted, and you talked to nobody.
///
/// Now the button is read for as long as anything has a microphone open, and every
/// reading comes through here to be told apart:
///
///   - one that differs from what the user last asked for is a press that has not
///     landed yet, and the button is pressed again, `maxPresses` times at most. Not so
///     when that would make the user heard: muted after one press towards live may just
///     as well be a mute the user made in Teams meanwhile, and pressing again put both
///     Teams and the microphone back to live over it. That is believed, and followed;
///   - one that differs from the reading before it, with nothing asked, is Teams moving
///     on its own, and the app follows it;
///   - the first reading of a call is Teams deciding how the call starts, and the app
///     follows that too — unless the user has pressed the shortcut since, in which case
///     that press is delivered instead, because it is the newer word on the matter.
///
/// Telling the first two apart is the whole job: following a press that had not landed
/// yet is how the app would undo the user's own shortcut.
///
/// Sometimes Teams does not need pressing at all. With some USB microphones — the K30,
/// once it was plugged in mid-call — Teams moves its own mute to match the device's,
/// within milliseconds of the app writing it. The press that lands right after is then
/// a second toggle that takes Teams straight back, and the press again half a second
/// later toggles it a third time: mute, unmute, mute, on one keypress, about twenty
/// times in half an hour. A first press read back undone is that, so for the rest of
/// the call Teams is given the settle time to follow the microphone by itself, and only
/// pressed when it has not.
///
/// Free of the Accessibility API, the way `HoldGesture` is free of Carbon, because
/// every case worth testing here is a timing case.
///
/// Zoom uses it too, with its own timing: its Meeting menu shows a change about a
/// second after it, in front or behind (`ZoomControl`). Only the settle times differ.
public struct TeamsSync {

    /// Something the user asked for that Teams has not yet been seen to show.
    public struct Request: Equatable {
        /// True for muted.
        public let target: Bool
        /// Which press asked, so a reading taken before a newer one can be told apart.
        public let serial: Int
        public let made: TimeInterval
        /// How long Teams is given to follow the microphone by itself, when it does that.
        /// Behind another app it shows that as late as it shows a press.
        public let settle: TimeInterval
        /// The key that asked is still down, talking: letting go mutes again, so this is
        /// pressed again like a mute would be.
        public internal(set) var held: Bool
        public internal(set) var presses = 0
        /// A press reached the button, or may have: what it shows since may be the user's
        /// doing. One made for the command before counts too, when it asked for the same.
        var mayHaveLanded = false
        /// What Teams shows is where it is, not a label yet to catch up with the command
        /// before: nothing was outstanding when this was asked, or it has moved since.
        var labelIsCurrent = false
        /// Puts back a mute Teams took back by itself, rather than being asked for.
        var corrective = false
    }

    /// What became of a press.
    public enum Outcome: Sendable {
        case landed
        /// Nothing was pressed.
        case failed
        /// The app did not answer in time, which says nothing about whether it was pressed.
        case unknown
    }

    public enum Step: Equatable {
        /// Nothing to do.
        case nothing
        /// Teams disagrees with the request: press the button, then report `pressed(at:)`.
        case press
        /// Teams shows what was asked. `pressed` is false when it already did.
        case settled(pressed: Bool)
        /// Pressed `maxPresses` times and Teams still disagrees. The request is dropped,
        /// and the user has to be told, because the microphone and Teams now say
        /// different things.
        case gaveUp(target: Bool)
        /// Teams moved without being asked, or this is the first look at it this call.
        case changed(muted: Bool, first: Bool)
        /// Pressed towards live, and muted when checked: muted by the user since, or the
        /// press was lost. Taken for the first. The request is dropped.
        case mutedSince
        /// Teams went live again right after the user muted it: press it back to muted, then
        /// report `pressed(at:)`.
        case takeBack
    }

    /// The label flips about 100 ms after a press. Read sooner, it still reports the
    /// state the press was leaving — which is how a second press arriving 8 ms after
    /// the first, as a remapped mouse button sends them, used to read "already there",
    /// skip the button, and leave Teams the opposite of the microphone.
    public static let settle: TimeInterval = 0.5

    /// The same, for a Teams behind another app. Behind a full-screen Omnissa desktop the
    /// label showed a press up to 1.2 seconds after it, so the read half a second in
    /// still found the old one, and the press again landed on a press that had worked:
    /// a mute taken straight back to live, and Teams writing that into the microphone.
    /// That happened on 9 of the 11 keypresses made with Omnissa in front one morning.
    /// With Teams in front, one of 122 needed a second press, during a change of microphone.
    public static let backgroundSettle: TimeInterval = 2
    public static let maxPresses = 3

    /// How long after an unmute a mute made in Teams is looked out for, and how long it is then
    /// held. Unmuting the device makes Teams unmute itself, late, over a mute the user has made
    /// in it since: 6 of 14 made within half a second of the shortcut were taken back, the
    /// last 0.54 s after it, and none of 12 made later. With the device muted at once it does
    /// not happen (0 of 15); with that held up by 0.6 s it did in 7 of 8, and pressed back to
    /// muted, every one stayed (Teams 26334, 2026-12-28).
    ///
    /// What made Teams go live again cannot be told apart, so while a mute is held it is never
    /// followed: unmuting there within a second of muting there is undone too.
    public static let holdTime: TimeInterval = 1
    /// A mute this soon after our press, with Teams in front, is that press undoing Teams
    /// following the device. Nobody mutes that fast. Behind another app the label is too late
    /// to say, and it is taken for that either way.
    private static let ownDoing: TimeInterval = 0.2
    /// In front, a label shows a press within about 0.1 s: until this long after it, what it
    /// says may still be about that press.
    private static let showTime: TimeInterval = 0.25

    /// How long a press is given to show, with the app in front and behind another.
    public let settleTime: TimeInterval
    public let backgroundSettleTime: TimeInterval

    public private(set) var request: Request?
    /// What Teams showed at the last reading this call; nil until the first.
    public private(set) var seen: Bool?
    public private(set) var isWatching = false
    /// Whether Teams has been seen matching its mute to the microphone's on its own this
    /// call, per direction: `true` for a mute, `false` for an unmute. A request in a
    /// direction Teams follows waits for that before it presses anything.
    ///
    /// Per direction, because Teams 26289 follows a device mute within 200 ms but an
    /// unmute a second later or not at all. Treated as one, every unmute it did not follow
    /// switched the waiting off, the next mute was pressed straight away on top of Teams
    /// following the device, and the press toggled Teams back to live.
    private var follows: [Bool: Bool] = [:]
    /// Teams follows the device in at least one direction this call.
    public var followsDevice: Bool { follows.values.contains(true) }

    public func followsDevice(toward target: Bool) -> Bool { follows[target] ?? false }
    private var began: TimeInterval = 0
    private var lastPress: TimeInterval?
    /// How long the last press is given to show, decided when it was made.
    private var lastSettle: TimeInterval
    /// What the last press, if it reached the button, is moving Teams to.
    private var lastTarget: Bool?
    /// Until when a mute made in Teams is looked out for or held, and from when: a command
    /// before the unmute is first given its time to show, or its mute would be taken for the
    /// user's.
    private var holdUntil: TimeInterval?
    private var holdFrom: TimeInterval = 0
    /// Teams was seen to go live since that unmute, so muted after that is new.
    private var wentLive = false
    /// When Teams was first seen muted since. Believed at once, or, with the key that asked
    /// still down, only once that turns out to have been a tap.
    private var mutedSinceLive: TimeInterval?
    /// The key that asked last is still down. Outlives its request, which settles sooner.
    private var keyDown = false
    /// A mute made in Teams is being held.
    private var holdingMute = false
    private var lastSerial = 0

    /// Whether this app can match the device's mute by itself before our press arrives, which
    /// then undoes it. Only seen in Teams. Zoom goes live after the device is unmuted, but
    /// not ahead of a press, and WhatsApp does not react; taken for this, they would be
    /// waited for in vain before each press.
    private let canFollowDevice: Bool

    public init(settle: TimeInterval = TeamsSync.settle,
                backgroundSettle: TimeInterval = TeamsSync.backgroundSettle,
                canFollowDevice: Bool = true) {
        self.canFollowDevice = canFollowDevice
        settleTime = settle
        backgroundSettleTime = backgroundSettle
        lastSettle = settle
    }

    /// Something opened a microphone, which is what a call starting looks like from
    /// here. A press made before it is not carried in: how a call starts is Teams' to
    /// decide, and a press from before the meeting said nothing about it.
    ///
    /// Whether Teams follows the device is not carried in either. The same K30 that
    /// had it in one call did not in the call before, through 130 presses.
    public mutating func begin(at now: TimeInterval) {
        guard !isWatching else { return }
        isWatching = true
        began = now
        seen = nil
        request = nil
        follows = [:]
        lastTarget = nil
        holdNothing()
    }

    /// Nothing has had a microphone open for a while: the call is over.
    public mutating func end() {
        isWatching = false
        holdNothing()
        seen = nil
        request = nil
        follows = [:]
        lastTarget = nil
    }

    /// The app left its meeting while a microphone stays open: the next meeting starts
    /// from nothing, as a new call would, so its first reading is a first reading and
    /// nothing asked of the last meeting is carried into it.
    public mutating func restart(at now: TimeInterval) {
        end()
        begin(at: now)
    }

    /// Drops a request no press has been made for, once it is `ttl` old: it was asked of
    /// a meeting that was not there, and must not be pressed into one that comes later.
    /// True when one was dropped.
    public mutating func expire(at now: TimeInterval, after ttl: TimeInterval) -> Bool {
        guard let request, request.presses == 0, now - request.made > ttl else { return false }
        self.request = nil
        return true
    }

    /// Forgets a request no press has been made for: the microphone has moved on.
    public mutating func cancelUnpressed() {
        if request?.presses == 0 { request = nil }
        holdNothing()
    }

    /// Forgets the request, pressed or not: nothing more is to be pressed for it. A press
    /// already made is still given its time to show to the next request.
    public mutating func cancel() {
        request = nil
        holdNothing()
    }

    /// Kept in step again, last seen live, over a live microphone. Nothing is asked of it, so
    /// nothing is pressed towards live; a mute it shows from here on is new, even one read before
    /// and dropped. In Teams it is held as one made right after an unmute is: the microphone may
    /// have been unmuted a moment ago, which Teams follows late.
    public mutating func takeOver(at now: TimeInterval, inBackground: Bool = false) {
        request = nil
        keyDown = false
        holdNothing()
        seen = false
        // A mute our own press still brings about is not the user's. An unmute has landed: the
        // app was last seen live.
        holdFrom = lastTarget == true ? max(now, lastPress.map { $0 + lastSettle } ?? now) : now
        lookOut(from: now, settle: inBackground ? backgroundSettleTime : settleTime)
        wentLive = holdUntil != nil
    }

    /// The user asked for `target` — the shortcut, the menu, either edge of a hold.
    /// Replaces whatever was asked before, landed or not. `inBackground` is whether
    /// Teams is behind another app as it is asked, and `held` whether the key that asked
    /// is one that talks while it is down.
    public mutating func ask(_ target: Bool, serial: Int, at now: TimeInterval,
                             inBackground: Bool = false, held: Bool = false) {
        var asked = Request(target: target, serial: serial, made: now,
                            settle: inBackground ? backgroundSettleTime : settleTime, held: held)
        // The same asked again before the first was settled: the press already made for that
        // is this one's too, and must not be made again over a mute.
        if let request, request.target == target { asked.mayHaveLanded = request.mayHaveLanded }
        // With nothing asked and no press settling, the label is what Teams shows.
        let settling = lastPress.map { now < $0 + lastSettle } ?? false
        asked.labelIsCurrent = seen != nil && request == nil && !settling
        let behind = max(asked.settle, settling ? lastSettle : 0) > settleTime
        if behind, settling || request != nil {
            holdFrom = max(now + asked.settle, lastPress.map { $0 + lastSettle } ?? now)
        } else {
            holdFrom = max(now, (lastPress ?? -.infinity) + Self.showTime, (request?.made ?? -.infinity) + Self.showTime)
        }
        request = asked
        lastSerial = serial
        keyDown = held
        holdNothing()
        guard !target else { return }
        lookOut(from: now, settle: asked.settle)
    }

    // MARK: - Holding a mute made in Teams

    private mutating func holdNothing() {
        holdUntil = nil
        wentLive = false
        mutedSinceLive = nil
        holdingMute = false
    }

    /// Looks out for a mute for `holdTime` from when the unmute can be expected to show: at
    /// once in front, up to `settle` later behind another app.
    private mutating func lookOut(from now: TimeInterval, settle: TimeInterval) {
        guard canFollowDevice else { return }
        holdUntil = max(holdFrom, now + (settle > settleTime ? settle : 0)) + Self.holdTime
    }

    /// A mute made in Teams now would be held, or is: worth reading the button often, as Teams
    /// shows one it takes back for as little as 0.03 s.
    public func isHolding(at now: TimeInterval) -> Bool {
        holdUntil.map { now < $0 } ?? false
    }

    /// The user has just muted Teams: whatever it shows, that is no unmute to follow.
    public func isHoldingMute(at now: TimeInterval) -> Bool {
        holdingMute && isHolding(at: now)
    }

    /// `shown` is when Teams was first seen muted.
    private mutating func believeMute(at now: TimeInterval, shown: TimeInterval) -> Step {
        if let request, request.presses == 1, lastTarget == false, let lastPress,
           shown - lastPress < (lastSettle > settleTime ? lastSettle : Self.ownDoing) {
            follows[false] = true
            if follows[true] == nil { follows[true] = true }
        }
        holdMute(at: now)
        seen = true
        request = nil
        return .mutedSince
    }

    private mutating func holdMute(at now: TimeInterval) {
        guard canFollowDevice else { return }
        holdNothing()
        holdingMute = true
        holdFrom = now
        holdUntil = now + Self.holdTime
    }

    /// What a reading means for a mute made in Teams just after an unmute, or nil when it is
    /// for `read` to say.
    private mutating func holdStep(_ teamsMuted: Bool, at now: TimeInterval) -> Step? {
        guard isHolding(at: now), now >= holdFrom else { return nil }
        if request?.corrective == true {
            // Seen live before the press, so muted is the press having landed: nothing more is
            // to be pressed for it.
            guard teamsMuted else { return nil }
            seen = true
            request = nil
            return .settled(pressed: true)
        }
        guard request?.target != true else { return nil }
        if holdingMute {
            guard !teamsMuted else { return nil }
            seen = false
            request = Request(target: true, serial: lastSerial, made: now, settle: settleTime, held: false)
            request?.corrective = true
            return .takeBack
        }
        if teamsMuted {
            guard wentLive else { return nil }
            if mutedSinceLive == nil { mutedSinceLive = now }
        } else {
            wentLive = true
        }
        guard !keyDown, let shown = mutedSinceLive else { return nil }
        return believeMute(at: now, shown: shown)
    }

    /// The key that asked came up again as a tap: the request stands, as any other would.
    public mutating func keyReleased(serial: Int) {
        if serial == lastSerial { keyDown = false }
        if request?.serial == serial { request?.held = false }
    }

    /// What our last press is moving Teams to, while its label has not had time to show
    /// it. Nil once it has, and nil when the press never reached the button.
    ///
    /// The label cannot be trusted in that window, but the press can: it was made because
    /// Teams showed the opposite of what was asked, so Teams is going to show this.
    public func inFlight(at now: TimeInterval) -> Bool? {
        guard let target = lastTarget, let lastPress, now < lastPress + lastSettle else { return nil }
        return target
    }

    /// A request for the opposite of what a press is still bringing about. Teams is known
    /// to be heading for the other state, so one more press is the answer, now, without
    /// waiting for a label that would only show the press before it.
    ///
    /// Not while Teams follows the microphone by itself: its toggle would then be the
    /// second one, and that case waits for Teams to have done what it does.
    private func reversesPress(at now: TimeInterval) -> Bool {
        guard let request, !followsDevice(toward: request.target), let moving = inFlight(at: now)
        else { return false }
        return moving != request.target
    }

    /// How long until the label is worth reading: a press of ours settling, or Teams
    /// following the microphone by itself, when it does that.
    public func wait(at now: TimeInterval) -> TimeInterval {
        // Behind another app a press takes up to two seconds to show. A keypress that
        // undoes it inside that time used to be held back for what was left, and a third
        // keypress then replaced it before it was ever delivered: Teams got the unmute
        // and never the mute, while the microphone itself had been muted at once.
        if reversesPress(at: now) { return 0 }
        var until = lastPress.map { $0 + lastSettle } ?? 0
        if let request, followsDevice(toward: request.target), request.presses == 0 {
            until = max(until, request.made + request.settle)
        }
        return max(0, until - now)
    }

    /// Nothing pressed yet, and Teams is being given time to follow the microphone by itself.
    /// The button can be read meanwhile, and is worth reading: Teams seen to have followed is
    /// done, and a mute the user makes in it right after is then seen for what it is.
    public func isLeftToFollow(at now: TimeInterval) -> Bool {
        guard let request, request.presses == 0, followsDevice(toward: request.target) else { return false }
        return lastPress.map { now >= $0 + lastSettle } ?? true
    }

    /// One reading of the button, true when it says Teams is muted.
    public mutating func read(_ teamsMuted: Bool, at now: TimeInterval) -> Step {
        if let step = holdStep(teamsMuted, at: now) { return step }
        guard wait(at: now) == 0 else {
            guard let request, isLeftToFollow(at: now) else { return .nothing }
            if teamsMuted != request.target {
                self.request?.labelIsCurrent = true
                return .nothing
            }
            guard request.labelIsCurrent else { return .nothing }
            seen = teamsMuted
            self.request = nil
            return .settled(pressed: false)
        }
        if let request {
            if reversesPress(at: now) { return .press }
            if teamsMuted == request.target {
                seen = teamsMuted
                self.request = nil
                return .settled(pressed: request.presses > 0)
            }
            // A first press read back undone: Teams had already followed the device, and
            // the press took it back. Taken to hold the other way too, until that way
            // shows otherwise. Towards live it may be the user's mute instead, and is learned
            // all the same: with such a microphone every unmute would be undone otherwise,
            // and one wrongly learned costs a single wait.
            if canFollowDevice, !request.corrective, request.presses == 1, lastTarget == request.target {
                follows[request.target] = true
                if follows[!request.target] == nil { follows[!request.target] = true }
            }
            // Pressed towards live, and muted: either the press was lost or the user has
            // muted Teams since, and nothing here tells them apart. Pressing again would
            // undo the second, with the microphone open; taking the first for it only costs
            // another press of the shortcut.
            if !request.target, request.mayHaveLanded, !request.held {
                holdMute(at: now)
                seen = teamsMuted
                self.request = nil
                return .mutedSince
            }
            guard request.presses < Self.maxPresses else {
                seen = teamsMuted
                self.request = nil
                return .gaveUp(target: request.target)
            }
            // Waited for and still not there: in this direction it did not follow this
            // time, so the next request this way is pressed straight away again. The
            // other direction keeps what it has shown. A request that never waited, because
            // this direction was not known to follow, is no evidence either way.
            if request.presses == 0, follows[request.target] == true { follows[request.target] = false }
            return .press
        }
        let first = seen == nil
        guard first || seen != teamsMuted else { return .nothing }
        seen = teamsMuted
        return .changed(muted: teamsMuted, first: first)
    }

    /// The button was pressed. A press that failed counts the same, so a button that
    /// keeps refusing is not retried forever — but it moved nothing, so unless it landed
    /// for certain it leaves no state to build on. `inBackground` is whether Teams was
    /// behind another app at the press, and so how long the press is given to show.
    public mutating func pressed(at now: TimeInterval, inBackground: Bool = false,
                                 outcome: Outcome = .landed) {
        lastPress = now
        lastSettle = inBackground ? backgroundSettleTime : settleTime
        lastTarget = outcome == .landed ? request?.target : nil
        request?.presses += 1
        if outcome != .failed { request?.mayHaveLanded = true }
        if request?.target == false { lookOut(from: now, settle: lastSettle) }
    }

    /// How old the last scan that found nothing must be before another is worth it.
    ///
    /// A scan walks the whole window when the button is not there, about a tenth of a
    /// second, and things with nothing to do with Teams hold microphones open for hours
    /// — something on this machine opens the K30 for two minutes at a time, over and
    /// over. So the pace falls away: quick while a call may still be joining, slow once
    /// this is plainly not one, and quick again while a press is waiting on the button.
    public func scanGap(at now: TimeInterval) -> TimeInterval {
        if let request, now - request.made < 5 { return 1 }
        guard isWatching else { return 1 }
        let age = now - began
        if age < 10 { return 1.5 }
        if age < 60 { return 5 }
        return 15
    }
}
