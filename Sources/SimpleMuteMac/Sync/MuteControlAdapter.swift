import AppKit
import ApplicationServices
import SimpleMuteCore

/// How to find one meeting app's mute control through Accessibility. Queue confined:
/// only ever called from its adapter's queue.
protocol MuteControl: AnyObject {
    var app: MeetingApp { get }
    var process: AXApp { get }
    /// What the log calls it, e.g. "teams".
    var logName: String { get }
    /// How long a press is given to show, with the app in front and behind another.
    var settle: TimeInterval { get }
    var backgroundSettle: TimeInterval { get }
    /// Seen to match the device's mute before a press of ours arrives (`TeamsSync`).
    var followsDevice: Bool { get }
    /// The mute control, or nil when there is none: the app is not running or not in a
    /// meeting. A scan can be slow; it is paced by the caller.
    func find(in element: AXUIElement) -> AXUIElement?
    /// Whether `label`, lowercased, is still the mute control's. A control found once is
    /// read again from a cached element, which an app may reuse for something else.
    func accepts(_ label: String) -> Bool
    /// What the control says and whether the app is muted.
    func read(_ element: AXUIElement) -> ControlReading
}

/// One look at a mute control.
enum ControlReading {
    case shows(label: String, muted: Bool)
    /// The control is there but its state could not be read this time: no state, and no
    /// sign of the meeting ending either.
    case unreadable
    /// No control: the element is gone or is something else now.
    case gone
}

extension MuteControl {
    /// The label names the action the control performs, so "unmute" in it means the app
    /// is muted: Teams' "unmute mic" and Zoom's "unmute audio" alike.
    func read(_ element: AXUIElement) -> ControlReading {
        AX.label(of: element).map { .shows(label: $0, muted: $0.contains("unmute")) } ?? .gone
    }
}

/// Reads and presses one meeting app's mute control through the Accessibility API.
///
/// Microsoft retired the local API that used to do this for Teams without any
/// permission, and Zoom never had one, so this is the only way to make the app itself
/// show the mute, and therefore the only way other people in a meeting see it rather
/// than merely hearing silence. It always runs.
///
/// Without the permission it does nothing and muting is unaffected: the microphone is
/// silenced by the audio device either way, which is the part that must never depend
/// on a permission being granted.
///
/// It never runs on the main thread, never blocks a keypress, and never drives the
/// menu bar icon. The icon follows the HAL, which is the layer that actually decides
/// whether the microphone is live.
///
/// It works both ways. A command presses the control, and presses it again if the label
/// shows the app did not follow. And for as long as anything has a microphone open the
/// control is read twice a second, so a mute changed inside the app reaches this one.
/// What each reading means is decided in `TeamsSync` and the `SyncCoordinator`; this
/// type only talks to the app. Each `MuteControl` says how its control shows the mute.
final class MuteControlAdapter: MeetingSyncAdapter {

    var app: MeetingApp { control.app }
    var isRunning: Bool { control.process.isRunning }

    /// How often the control is read while a microphone is open. From the cached element
    /// that is two attribute reads; the scan that finds the element again runs far less
    /// often, at the pace `TeamsSync.scanGap` sets.
    private static let watchInterval: TimeInterval = 0.5
    /// Between looks at an app left to follow the microphone by itself.
    private static let followLook: TimeInterval = 0.1
    /// Between looks while a mute made in the app is held.
    private static let closeLook: TimeInterval = 0.02
    /// Scans in a row that found nothing before the app counts as out of its meeting.
    /// One miss is not a leave: a busy app can fail to answer once.
    private static let missesToLeave = 2
    /// Between misses that count, and between scans for a control that was just there: while
    /// it is read every 20 ms, one short failure would otherwise be two misses.
    private static let missGap: TimeInterval = 0.4
    private static let presentGap: TimeInterval = 0.1
    /// How long the control may be found but unreadable before it counts as gone: long
    /// enough for a busy app to recover, short enough that a control that never reads
    /// again does not keep the app in a meeting it has left. Timed, not counted: commands
    /// and checks read the control too, and would otherwise use it up sooner.
    private static let unreadableGrace: TimeInterval = 3
    /// How long a command waits for a control that is not there before it is dropped:
    /// long enough for a meeting that is joining to show its toolbar, short enough that
    /// a command never reaches a meeting the user joins later.
    private static let requestTTL: TimeInterval = 10

    private let queue: DispatchQueue
    // Everything below is queue confined.
    private let control: MuteControl
    private var log: String { control.logName }
    private var name: String { control.app.displayName }
    private var cachedButton: AXUIElement?
    private var lastFailedScan = -TimeInterval.infinity
    private var sync: TeamsSync
    /// Scans in a row that found no control, and what was last reported to the main
    /// thread about presence and state, so each change is reported once.
    private var misses = 0
    private var lastMiss: TimeInterval = -.infinity
    private var reported: Bool?? = nil
    private var reportedSerial = -1
    /// Bumped by every start and stop, so a tick left over from a watch that has ended
    /// stops itself.
    private var watch = 0
    /// The latest press the main thread has told us about. It goes out with every
    /// report, so a reading taken before a newer press is recognised there and dropped.
    private var serial = 0
    private var reportedMissing = false
    /// Numbers the looks scheduled for a request, so only the latest is taken.
    private var looks = 0
    private var closeLooks = 0
    private var reportedUnreadable = false
    /// When the control was first found unreadable in the current run, or nil while it
    /// reads.
    private var unreadableSince: TimeInterval?
    /// Which watch a reading belongs to, on each side of the queue. The main thread
    /// moves `mainSession` on at every start and stop, so a reading or check that was
    /// already on its way when a call ended is dropped instead of acted on in the next.
    private var mainSession = 0
    /// Between `startWatching` and `stopWatching`, on the main thread.
    private var watchingOnMain = false
    private var session = 0
    /// From when live is an answer about a silent microphone. Main thread only.
    private var confirmedFrom: TimeInterval = 0
    /// The caller's call this watch belongs to, sent back with every reading.
    private var call = 0

    var onChange: ((_ muted: Bool, _ serial: Int, _ call: Int, _ kind: MeetingChange) -> Void)?
    var onGaveUp: ((_ target: Bool) -> Void)?
    var onSeen: ((_ muted: Bool?, _ call: Int, _ serial: Int) -> Void)?

    init(_ control: MuteControl) {
        self.control = control
        sync = TeamsSync(settle: control.settle, backgroundSettle: control.backgroundSettle,
                         canFollowDevice: control.followsDevice)
        queue = DispatchQueue(label: "io.github.syedmohdali121.simplemutemac.ax.\(control.logName)",
                              qos: .userInitiated)
    }

    #if E2E
    /// A press is on its way, or not yet confirmed by what the app shows, as of the last
    /// time this was asked: the answer is worked out behind the reads and presses on the
    /// queue, and waiting for it would hold up the main thread the harness is timing. One
    /// overdue counts as checking, so a slow app never looks done. Main thread only.
    var isChecking: Bool {
        if let asked = checkingAsked { return lastChecking || now - asked > 0.5 }
        checkingAsked = now
        queue.async { [weak self] in
            guard let self else { return }
            // A request with no control to press waits for a meeting, and is not being checked.
            let present = self.reported.map { $0 != nil } ?? false
            let checking = (self.sync.request != nil && present) || self.sync.wait(at: self.now) > 0
                || self.sync.isHolding(at: self.now)
            DispatchQueue.main.async {
                self.lastChecking = checking
                self.checkingAsked = nil
            }
        }
        return lastChecking
    }
    /// Leaves the app unread until it is next told something or takes over: what happens in
    /// between is then sure to come before what it shows.
    func holdReads() { queue.async { [weak self] in self?.readsHeld = true } }
    private var readsHeld = false
    private var lastChecking = true
    private var checkingAsked: TimeInterval?
    #endif

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Moves the app to where the user just sent the microphone. Fire and forget: returns
    /// at once, and keeps at it in the background until the app shows it or gives up.
    func setMuted(_ muted: Bool, serial: Int, held: Bool) {
        guard AX.isTrusted else {
            Log.write("\(log): no Accessibility permission, button not touched")
            return
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.serial = serial
            #if E2E
            self.readsHeld = false
            #endif
            self.sync.ask(muted, serial: serial, at: self.now, inBackground: self.inBackground, held: held)
            self.reportedMissing = false
            self.deliver()
            self.watchClosely()
        }
    }

    func keyReleased(serial: Int) {
        queue.async { [weak self] in self?.sync.keyReleased(serial: serial) }
    }

    /// Something opened a microphone. Reads the button until `stopWatching`. Calling it
    /// again while watching does nothing: a new session would orphan the watch already
    /// running, whose readings would then all be dropped as stale.
    ///
    /// `serial` is the caller's latest press. Readings carry it, and the caller drops
    /// any that do not match: presses made while Accessibility was missing never
    /// reached here, so without it every reading would look stale.
    func startWatching(serial latest: Int, call: Int) {
        guard AX.isTrusted, !watchingOnMain else { return }
        watchingOnMain = true
        mainSession += 1
        let session = mainSession
        queue.async { [weak self] in
            guard let self, !self.sync.isWatching else { return }
            self.session = session
            self.call = call
            self.serial = max(self.serial, latest)
            self.sync.begin(at: self.now)
            self.readable()
            self.watch += 1
            // A call starting is exactly what a scan that failed a moment ago would hide.
            self.lastFailedScan = -.infinity
            let watch = self.watch
            // The meeting toolbar is not there the instant capture starts.
            self.queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.tick(watch) }
        }
    }

    /// A command this app is not told: its readings must still carry the new number, or
    /// every one would be dropped as stale. A request of its own not yet pressed is about
    /// a microphone that has moved on since, and is dropped.
    func adopt(serial: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.serial = max(self.serial, serial)
            self.sync.cancelUnpressed()
        }
    }

    /// The app is no longer kept in step: the request it was working on, presses and
    /// retries included, is dropped, and its readings carry the new number.
    func release(serial: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.serial = max(self.serial, serial)
            self.sync.cancel()
        }
    }

    func takeOver(serial: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            self.serial = max(self.serial, serial)
            #if E2E
            self.readsHeld = false
            #endif
            self.sync.takeOver(at: self.now, inBackground: self.inBackground)
            self.watchClosely()
        }
    }

    /// Nothing has had a microphone open for a while: the call is over, or the app is no
    /// longer synced. A request made outside a call, such as Force Unmute All, has no
    /// watch to end, but is dropped all the same, so a retry never presses the app.
    func stopWatching() {
        watchingOnMain = false
        mainSession += 1
        queue.async { [weak self] in
            guard let self else { return }
            self.sync.cancel()
            guard self.sync.isWatching else { return }
            self.sync.end()
            self.watch += 1
            self.misses = 0
            self.reported = nil
            self.readable()
        }
    }

    /// Reads the app for a decision about a microphone whose mute just changed underneath
    /// this one. Tries at each delay in turn, since the label flips some time after the
    /// app does and the control may not be there yet; `.unknown` when it never turns up.
    /// The completion runs on the main queue.
    ///
    /// A plain read: it reports what the app shows, and leaves telling a change made in
    /// the app from a first reading to the watch, which sees every reading in order.
    ///
    /// Answers `.pressing` while a press of ours is on its way: that press is what the app
    /// is about to show, whatever it shows this instant, and it may well be what moved the
    /// device. A press still waiting for a control to appear is delivered if the control
    /// is there now, and answers `.pressing` too.
    func check(after delays: [TimeInterval], confirmLive: Bool, _ completion: @escaping (MeetingReading) -> Void) {
        guard AX.isTrusted else {
            DispatchQueue.main.async { completion(.unknown) }
            return
        }
        let asked = mainSession
        // Timed from here, not from when the queue gets to it: the caller's deadline is. Asked
        // again meanwhile, with the app now in front, the label is as late as it was.
        if confirmLive { confirmedFrom = max(confirmedFrom, now + (inBackground ? control.backgroundSettle : control.settle)) }
        let liveFrom = confirmLive ? confirmedFrom : 0
        let current: (MeetingReading) -> Void = { [weak self] reading in
            guard let self, asked == self.mainSession else { return }
            completion(reading)
        }
        queue.async { [weak self] in
            guard let self else { return }
            self.attemptCheck(delays[...], watch: self.watch, liveFrom: liveFrom, current)
        }
    }

    // MARK: - Work, entirely off the main thread

    /// Moves Teams toward the standing request, or leaves the request standing for the
    /// watch to deliver once the button can be found.
    private func deliver() {
        guard let request = sync.request else { return }
        // Too old to press into whatever meeting is there now, found or not.
        if sync.expire(at: now, after: Self.requestTTL) {
            Log.write("\(log): request \(Int(Self.requestTTL)) s old and never pressed, dropping it")
            return
        }
        let wait = sync.wait(at: now)
        let leftToFollow = wait > 0 && sync.isLeftToFollow(at: now)
        guard wait == 0 || leftToFollow || sync.isHolding(at: now) else {
            // A press is still settling and its label has not flipped. Reading it now is
            // how two presses 8 ms apart used to undo each other.
            schedule(after: wait, for: request.serial)
            return
        }
        guard let found = currentButton(scanGap: sync.scanGap(at: now)) else {
            if !reportedMissing && unreadableSince == nil {
                reportedMissing = true
                Log.write("\(log): no mute button found (no call, or \(name) not running)")
            }
            return
        }
        let (button, label, teamsMuted) = found
        let waited = sync.followsDevice(toward: request.target)
        let moving = sync.inFlight(at: now)
        let step = sync.read(teamsMuted, at: now)
        if sync.followsDevice(toward: request.target) && !waited {
            Log.write("\(log): \(name) follows the microphone's own \(request.target ? "mute" : "unmute") "
                      + "this call, waiting for it before pressing from now on")
        }
        switch step {
        case .settled(let pressed):
            if pressed {
                Log.write("\(log): after press shows \"\(label)\"")
            } else if waited {
                Log.write("\(log): shows \"\(label)\", followed the microphone by itself, not pressed")
            } else {
                Log.write("\(log): shows \"\(label)\", already \(Self.state(teamsMuted)), not pressed")
            }
        case .gaveUp(let target):
            Log.write("\(log): ⚠︎ still shows \"\(label)\" after \(TeamsSync.maxPresses) presses, giving up", level: .error, console: "a meeting app did not follow the mute, gave up")
            DispatchQueue.main.async { [weak self] in self?.onGaveUp?(target) }
        case .press:
            if request.presses > 0 {
                Log.write("\(log): shows \"\(label)\" ⚠︎ \(name) did NOT follow, pressing again")
            } else if let heading = moving, heading != request.target, !waited {
                Log.write("\(log): last press is still moving \(name) to \(Self.state(heading)), "
                          + "label \"\(label)\" is not to be trusted yet, pressing at once")
            } else if waited {
                Log.write("\(log): shows \"\(label)\", did not follow the microphone this time, pressing")
            }
            press(button, label, serial: request.serial)
        case .takeBack:
            takeBack(button, label)
        case .mutedSince:
            Log.write("\(log): shows \"\(label)\" after the press: \(name) muted since, or the press was lost. "
                      + "Not pressed again, as that could open the microphone over a mute of yours")
            // With no call there is nothing to follow; only say that it did not unmute.
            guard sync.isWatching else {
                DispatchQueue.main.async { [weak self] in self?.onGaveUp?(false) }
                return
            }
            watchClosely()
            report(true, .afterOurUnmute)
        case .nothing, .changed:
            // Looked at again soon, so that Teams following is seen as it happens.
            if wait > 0 { schedule(after: leftToFollow ? min(wait, Self.followLook) : wait, for: request.serial) }
        }
    }

    private func press(_ button: AXUIElement, _ label: String, serial: Int) {
        let result = AXUIElementPerformAction(button, kAXPressAction as CFString)
        let background = inBackground
        let pressedAt = now
        // Timed out is not failed: a busy app can still carry the press out afterwards.
        sync.pressed(at: pressedAt, inBackground: background,
                     outcome: result == .success ? .landed : result == .cannotComplete ? .unknown : .failed)
        if result == .success {
            Log.write("\(log): pressed \"\(label)\"" + (background ? " with \(name) in the background" : ""))
        } else {
            Log.write("\(log): press on \"\(label)\" FAILED (AXError \(result.rawValue))", level: .error, console: "pressing a meeting app's mute button failed")
            cachedButton = nil
        }
        watchClosely()
        // Whether Teams followed is read once the label has had time to flip, and the
        // button is pressed again if it did not.
        schedule(after: sync.wait(at: pressedAt), for: serial)
    }

    /// One look at a time: every look worked out how long is left afresh, so the latest one
    /// scheduled replaces any other.
    private func schedule(after delay: TimeInterval, for serial: Int) {
        looks += 1
        let look = looks
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, look == self.looks, self.sync.request?.serial == serial else { return }
            self.deliver()
        }
    }

    private func tick(_ watch: Int) {
        guard watch == self.watch, sync.isWatching else { return }
        defer {
            queue.asyncAfter(deadline: .now() + Self.watchInterval) { [weak self] in self?.tick(watch) }
        }
        #if E2E
        guard !readsHeld else { return }
        #endif
        // A press waiting to be delivered has the button until it lands or gives up.
        look()
    }

    /// One look at the app: for the request waiting, or for a change made inside it.
    private func look() {
        guard sync.request == nil else { return deliver() }
        guard sync.wait(at: now) == 0 || sync.isHolding(at: now),
              let found = currentButton(scanGap: sync.scanGap(at: now)) else { return }
        let label = found.1
        let step = sync.read(found.2, at: now)
        if step == .takeBack { return takeBack(found.0, label) }
        if step == .mutedSince {
            Log.write("\(log): now shows \"\(label)\", muted inside \(name) right after the unmute")
            watchClosely()
            return report(true, .afterOurUnmute)
        }
        guard case .changed(let muted, let first) = step else { return }
        Log.write(first ? "\(log): first reading \"\(label)\" -> \(name) is \(Self.state(muted))"
                        : "\(log): now shows \"\(label)\", changed inside \(name)")
        report(muted, first ? .first : .inApp)
    }

    /// The app went live right after the user muted it: pressed back, and never followed. The
    /// mute is reported again, so that a microphone reopened in the meantime is muted as well.
    private func takeBack(_ button: AXUIElement, _ label: String) {
        guard let request = sync.request else { return }
        Log.write("\(log): shows \"\(label)\" again right after it was muted there. Not followed, muting it again")
        press(button, label, serial: request.serial)
        report(true, .afterOurUnmute)
    }

    /// Reads the button often for as long as a mute made in the app would be held: one the app
    /// takes back shows for as little as 0.03 s. Under a millisecond a read, for about a second.
    private func watchClosely() {
        closeLooks += 1
        let watch = closeLooks
        func again() {
            queue.asyncAfter(deadline: .now() + Self.closeLook) { [weak self] in
                guard let self, watch == self.closeLooks, self.sync.isHolding(at: self.now) else { return }
                self.look()
                again()
            }
        }
        if sync.isHolding(at: now) { again() }
    }

    /// Hands a change made in the app to the caller, with what it was read under.
    private func report(_ muted: Bool, _ kind: MeetingChange) {
        let serial = self.serial
        let session = self.session
        let call = self.call
        DispatchQueue.main.async { [weak self] in
            guard let self, session == self.mainSession else { return }
            self.onChange?(muted, serial, call, kind)
        }
    }

    /// `watch` is the watch the check was asked during. Once a call starts or ends, a
    /// retry still pending stops before it reads Teams: a reading it took would count
    /// as the next call's first, which the watch would then never report.
    ///
    /// Live read before `liveFrom` may be a label yet to change, and is read again then.
    private func attemptCheck(_ delays: ArraySlice<TimeInterval>, watch: Int, liveFrom: TimeInterval,
                              _ completion: @escaping (MeetingReading) -> Void) {
        guard let delay = delays.first else {
            Log.write("\(log): checked, no mute button to read")
            DispatchQueue.main.async { completion(.unknown) }
            return
        }
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, watch == self.watch else { return }
            let pressing = { DispatchQueue.main.async { completion(.pressing) } }
            // An expired request is no press on its way; answer with a plain read instead.
            if self.sync.expire(at: self.now, after: Self.requestTTL) {
                Log.write("\(log): request \(Int(Self.requestTTL)) s old and never pressed, dropping it")
            }
            if let request = self.sync.request {
                guard request.presses == 0 else { return pressing() }
                if let found = self.currentButton(scanGap: 0) {
                    self.deliver()
                    // Still a request, or a press just made: on its way. Otherwise it
                    // expired or was already shown, and the read stands as the answer.
                    if self.sync.request != nil || self.sync.wait(at: self.now) > 0 { return pressing() }
                    let muted = found.2
                    if !muted, self.now < liveFrom { return self.readAgain(at: liveFrom, watch: watch, completion) }
                    Log.write("\(log): checked, shows \"\(found.1)\"")
                    DispatchQueue.main.async { completion(muted ? .muted : .live) }
                    return
                }
            } else if self.sync.wait(at: self.now) > 0 {
                return pressing()
            } else if let found = self.currentButton(scanGap: 0) {
                let muted = found.2
                // Live over a mute the user has just made there is about to be pressed back.
                if !muted, self.sync.isHoldingMute(at: self.now) { return pressing() }
                if !muted, self.now < liveFrom { return self.readAgain(at: liveFrom, watch: watch, completion) }
                Log.write("\(log): checked, shows \"\(found.1)\"")
                DispatchQueue.main.async { completion(muted ? .muted : .live) }
                return
            }
            self.attemptCheck(delays.dropFirst(), watch: watch, liveFrom: liveFrom, completion)
        }
    }

    private func readAgain(at time: TimeInterval, watch: Int, _ completion: @escaping (MeetingReading) -> Void) {
        attemptCheck([max(0, time - now), 0.5, 0.5], watch: watch, liveFrom: time, completion)
    }

    /// The button and what it says: from the cached element while it still answers,
    /// otherwise from a scan, as long as the last scan that came back empty is at least
    /// `scanGap` old.
    ///
    /// Every look that reached the app is also reported as presence: what the control
    /// shows, or that a scan found none.
    private func currentButton(scanGap: TimeInterval) -> (AXUIElement, String, Bool)? {
        if let cached = cachedButton {
            switch control.read(cached) {
            case .shows(let label, let muted) where control.accepts(label):
                readable()
                report(muted)
                return (cached, label, muted)
            case .unreadable:
                return unreadable()
            case .shows, .gone:
                cachedButton = nil
            }
        }
        // A control that was there a moment ago is looked for again at once, so a meeting
        // left is noticed within a second rather than at the pace of an idle scan.
        let wasPresent = reported.map { $0 != nil } ?? false
        guard now - lastFailedScan >= (wasPresent ? Self.presentGap : scanGap) else { return nil }
        let found = scan()
        switch found.map(control.read) ?? .gone {
        case .shows(let label, let muted):
            cachedButton = found
            readable()
            Log.write("\(log): found mute button \"\(label)\" in pid \(control.process.pid)")
            report(muted)
            return (found!, label, muted)
        case .unreadable:
            cachedButton = found
            return unreadable()
        case .gone:
            lastFailedScan = now
            report(nil)
            return nil
        }
    }

    /// A control that is there but cannot be read: kept, and tried again at the next look.
    /// Nothing is reported, so a passing failure is neither a change made in the app nor a
    /// meeting left; it does show the control is there, which ends a run of misses. Only
    /// a control unreadable for `unreadableGrace` counts as gone, and then as a meeting
    /// left at once, which also drops any request still waiting on it.
    private func unreadable() -> (AXUIElement, String, Bool)? {
        misses = 0
        let since = unreadableSince ?? now
        unreadableSince = since
        guard now - since < Self.unreadableGrace else {
            Log.write("\(log): mute button unreadable for \(Int(Self.unreadableGrace)) s, taking it as gone")
            readable()
            cachedButton = nil
            lastFailedScan = now
            misses = Self.missesToLeave - 1
            lastMiss = -.infinity
            report(nil)
            return nil
        }
        if !reportedUnreadable {
            reportedUnreadable = true
            Log.write("\(log): mute button there but unreadable, trying again")
        }
        return nil
    }

    private func readable() {
        unreadableSince = nil
        reportedUnreadable = false
    }

    private static func state(_ muted: Bool) -> String { muted ? "muted" : "live" }

    /// Whether the app is behind another, where it may show a press late. Being the app
    /// in front stands in for its meeting window being on screen, so an app in plain view
    /// next to the one in front is only given longer than it needs.
    private var inBackground: Bool { !control.process.isFrontmost }

    private func scan() -> AXUIElement? {
        guard let found = control.process.current() else { return nil }
        if found.isNew { cachedButton = nil }
        return control.find(in: found.element)
    }

    // MARK: - Presence

    /// Tells the main thread what the app shows, or that its control is gone, when that
    /// changes. A control missing from one scan is not yet a meeting left.
    private func report(_ muted: Bool?) {
        if muted == nil {
            // Quitting is a leave at once; a control not answering once is not.
            let running = control.process.isRunning
            guard now - lastMiss >= Self.missGap || !running else { return }
            misses += 1
            lastMiss = now
            guard misses >= Self.missesToLeave || !running else { return }
        } else {
            misses = 0
        }
        // Sent again under a new command, so the mute it shows counts as seen under it.
        guard reported != .some(muted) || (muted != nil && reportedSerial != serial) else { return }
        let wasPresent = reported.map { $0 != nil } ?? false
        reported = .some(muted)
        reportedSerial = serial
        // Only a control that was there and is gone is a meeting left. One that has not
        // shown up yet is a meeting still joining, and keeps the command waiting for it.
        if muted == nil, wasPresent, sync.isWatching {
            // Out of its meeting while the microphone stays open: the next meeting starts
            // from nothing, and no command asked of this one carries into it.
            Log.write("\(log): mute button gone, \(name) is out of its meeting")
            sync.restart(at: now)
            cachedButton = nil
        }
        let session = self.session
        let call = self.call
        let serial = self.serial
        DispatchQueue.main.async { [weak self] in
            guard let self, session == self.mainSession else { return }
            self.onSeen?(muted, call, serial)
        }
    }
}
