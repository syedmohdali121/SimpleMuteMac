import Foundation
import SimpleMuteCore

/// Owns the meeting-app adapters and the `SyncCoordinator`, and carries out what the
/// coordinator decides. The microphone itself, the tones and the keys stay with the
/// app delegate, which this reaches only through the closures below. Main thread only.
final class SyncController {

    /// One meeting app as Settings and the menu show it.
    struct AppStatus: Equatable {
        var app: MeetingApp
        var enabled: Bool
        var running: Bool
        var inMeeting: Bool
        /// What the app last showed in its meeting, true for muted; nil until read.
        var shows: Bool?
        /// Whether that matches the microphone; nil until read.
        var agrees: Bool?
        /// The app whose mute is kept in step: the most recent in a meeting.
        var keptInStep: Bool
    }

    /// A question to the meeting apps, waiting for their answers.
    private final class Pending {
        let question: SyncCoordinator.Question
        let serial: Int
        let call: Int
        var asked: Set<MeetingApp>
        var readings: [MeetingApp: MeetingReading] = [:]
        init(_ question: SyncCoordinator.Question, asked: Set<MeetingApp>, serial: Int, call: Int) {
            self.question = question
            self.asked = asked
            self.serial = serial
            self.call = call
        }
    }
    private var pending: [Pending] = []

    private(set) var coordinator = SyncCoordinator()
    private let adapters: [MeetingApp: MeetingSyncAdapter]
    /// Apps whose mute is synced. A switched-off app is not watched, told or asked, and
    /// its meeting does not count towards the two-app rule.
    private var enabled: Set<MeetingApp>

    /// The microphone's mute and whether a key is being held, read at each decision.
    var micMuted: () -> Bool = { false }
    var holding: () -> Bool = { false }
    /// A microphone in use is muted by something else, while this app says live.
    var silenced: () -> Bool = { false }

    /// Move the microphone to follow a meeting app. The app is already there.
    /// `answersUser`: it takes back an unmute the user just made, so it is never silent.
    var onFollow: ((_ muted: Bool, _ reason: String, _ answersUser: Bool) -> Void)?
    /// The apps and the microphone all say live: open the device the call is using.
    var onOpenSilenced: (() -> Void)?
    /// The mute was kept against something opening the microphone: say so.
    var onNoticeMuteKept: (() -> Void)?
    /// A meeting app would not follow a command.
    var onGaveUp: ((_ app: MeetingApp, _ target: Bool) -> Void)?
    /// Which apps are in a meeting, or switched on, changed: for Settings and the menu.
    var onStatusChange: (() -> Void)?

    init(adapters: [MeetingSyncAdapter], enabled: Set<MeetingApp>) {
        self.adapters = Dictionary(uniqueKeysWithValues: adapters.map { ($0.app, $0) })
        self.enabled = enabled
        for adapter in adapters {
            let app = adapter.app
            adapter.onChange = { [weak self] muted, serial, call, kind in
                self?.changed(app, muted: muted, serial: serial, call: call, kind: kind)
            }
            adapter.onGaveUp = { [weak self] target in self?.onGaveUp?(app, target) }
            adapter.onSeen = { [weak self] muted, call, serial in
                guard let self, self.enabled.contains(app) else { return }
                let before = self.coordinator.inMeeting
                self.coordinator.seen(app, muted: muted, call: call, serial: serial)
                if before != self.coordinator.inMeeting {
                    Log.write("sync: in a meeting now: \(Self.names(self.coordinator.inMeeting))")
                }
                self.handOver(from: before)
                self.askAgain(ifChangedFrom: before)
                self.onStatusChange?()
                // Who is in a meeting decides which answers a question still waits for.
                self.decideReady()
            }
        }
    }

    var inCall: Bool { coordinator.inCall }

    #if E2E
    /// Holds back the microphone's next mute after an unmute the app took back: Teams then
    /// takes the mute back nearly every time, which it otherwise does not.
    var e2eFollowDelay: TimeInterval?
    func holdReads(of name: String) {
        for adapter in active where adapter.app.displayName == name { (adapter as? MuteControlAdapter)?.holdReads() }
    }
    /// Still pressing, or waiting on what a meeting app shows, for the harness to wait out.
    var isChecking: Bool {
        !pending.isEmpty || adapters.values.contains { ($0 as? MuteControlAdapter)?.isChecking == true }
    }
    #endif

    var status: [AppStatus] {
        let mic = micMuted()
        return MeetingApp.allCases.compactMap { app in
            guard let adapter = adapters[app] else { return nil }
            let shows = coordinator.seen[app]
            return AppStatus(app: app, enabled: enabled.contains(app), running: adapter.isRunning,
                             inMeeting: coordinator.inMeeting.contains(app),
                             shows: shows, agrees: shows.map { $0 == mic },
                             keptInStep: coordinator.synced == app)
        }
    }

    /// The apps that are synced, in a fixed order.
    private var active: [MeetingSyncAdapter] {
        MeetingApp.allCases.compactMap { enabled.contains($0) ? adapters[$0] : nil }
    }

    // MARK: - Switching apps on and off

    func setEnabled(_ app: MeetingApp, _ on: Bool) {
        guard let adapter = adapters[app], on != enabled.contains(app) else { return }
        if on {
            enabled.insert(app)
            if inCall { adapter.startWatching(serial: coordinator.serial, call: coordinator.call) }
        } else {
            enabled.remove(app)
            adapter.stopWatching()
            let before = coordinator.inMeeting
            coordinator.meetingEnded(app)
            handOver(from: before)
            askAgain(ifChangedFrom: before)
            // A question still waiting on it no longer does, and its answer is not counted.
            for question in pending {
                question.asked.remove(app)
                question.readings[app] = nil
            }
        }
        Log.write("sync: \(app.displayName) \(on ? "on" : "off")")
        onStatusChange?()
        decideReady()
    }

    // MARK: - Commands and calls

    /// The user sent the microphone to `muted`. Every synced app that is running is told,
    /// so one joining its meeting still gets it; the adapter drops it if no meeting shows
    /// up soon. One not running only takes the new number.
    func tell(_ muted: Bool, _ command: UserCommand) {
        let serial = coordinator.command(command, target: muted)
        // With an app in a meeting, only that one is told; otherwise any running app, in
        // case one is joining.
        let synced = coordinator.synced
        for adapter in active {
            let told = synced.map { $0 == adapter.app } ?? adapter.isRunning
            if told { adapter.setMuted(muted, serial: serial, held: command.keyIsDown) } else { adapter.adopt(serial: serial) }
        }
    }

    /// A press turned out to be a tap: recorded, nothing new is sent. A mute made in the app
    /// while the key was down is followed.
    func settled(_ command: UserCommand) {
        for adapter in active { adapter.keyReleased(serial: coordinator.serial) }
        carryOut(coordinator.settled(command, micMuted: micMuted()), answersUser: true)
    }

    /// The keys are up, a tap or a hold settled: an app kept in step again meanwhile is
    /// matched to the microphone now.
    func keysReleased() {
        guard let app = coordinator.keysReleased() else { return }
        match(app)
    }

    /// Something opened a microphone. False when a call was already under way.
    @discardableResult
    func callStarted() -> Bool {
        guard coordinator.callStarted() else { return false }
        for adapter in active { adapter.startWatching(serial: coordinator.serial, call: coordinator.call) }
        return true
    }

    /// The call is over: the meeting apps stop being watched.
    func callEnded() {
        guard coordinator.callEnded() else { return }
        for adapter in adapters.values { adapter.stopWatching() }
        pending = []
        onStatusChange?()
    }

    /// Accessibility was just granted: a call already going on starts being watched now,
    /// rather than at the next call. An adapter already watching ignores this.
    func accessibilityGranted() {
        guard inCall else { return }
        for adapter in active { adapter.startWatching(serial: coordinator.serial, call: coordinator.call) }
    }

    // MARK: - Questions

    /// A microphone in use went quiet while the app says live. Asked one at a time: an answer
    /// about an earlier silence would open the microphone over the mute behind a newer one.
    func askAboutSilence() {
        pending.removeAll { $0.question == .silencedWhileLive }
        ask(.silencedWhileLive, after: [0.6, 1])
    }

    /// Who is in a meeting changed: an answer on its way is about the meetings before.
    private func askAgain(ifChangedFrom before: [MeetingApp]) {
        guard before != coordinator.inMeeting, pending.contains(where: { $0.question == .silencedWhileLive }) else { return }
        pending.removeAll { $0.question == .silencedWhileLive }
        if silenced() { askAboutSilence() }
    }

    /// Asks the synced apps about a microphone whose mute changed underneath this app,
    /// trying after each delay in turn, and decides once: as soon as every app in a
    /// meeting has answered, or every app asked has, or at the deadline with whatever
    /// came. An app that is open but not in a meeting has no say and holds nothing up.
    func ask(_ question: SyncCoordinator.Question, after delays: [TimeInterval]) {
        let asked = active
        guard !asked.isEmpty else {
            // No app to confirm an unmute: the mute stands, and the user hears so.
            if question == .reopenedWhileMuted, micMuted() { onNoticeMuteKept?() }
            return
        }
        let item = Pending(question, asked: Set(asked.map(\.app)),
                           serial: coordinator.serial, call: coordinator.call)
        pending.append(item)
        for adapter in asked {
            let app = adapter.app
            // Not running has nothing to show, and need not be waited for.
            guard adapter.isRunning else {
                item.readings[app] = .unknown
                continue
            }
            adapter.check(after: delays, confirmLive: question == .silencedWhileLive) { [weak self, weak item] reading in
                guard let self, let item, item.asked.contains(app) else { return }
                item.readings[app] = reading
                self.decideReady()
            }
        }
        decideReady()
        // Past the last retry, with room for the read itself, and for live to be believed.
        let deadline = delays.reduce(0, +) + (question == .silencedWhileLive ? 2 : 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) { [weak self, weak item] in
            guard let self, let item else { return }
            self.decide(item)
        }
    }

    /// Decides every question whose answers are in.
    private func decideReady() {
        for item in pending where coordinator.isReady(asked: item.asked, answered: Set(item.readings.keys)) {
            decide(item)
        }
    }

    private func decide(_ item: Pending) {
        guard let index = pending.firstIndex(where: { $0 === item }) else { return }
        pending.remove(at: index)
        carryOut(coordinator.decide(item.question, readings: item.readings, asked: item.asked,
                                    serial: item.serial, call: item.call,
                                    micMuted: micMuted(), holding: holding()))
    }

    // MARK: - Decisions

    private func changed(_ app: MeetingApp, muted: Bool, serial: Int, call: Int, kind: MeetingChange) {
        guard enabled.contains(app) else { return }
        let before = coordinator.inMeeting
        let decision = coordinator.changed(app, muted: muted, first: kind == .first, serial: serial, call: call,
                                           micMuted: micMuted(), holding: holding())
        if before != coordinator.inMeeting { onStatusChange?() }
        handOver(from: before)
        askAgain(ifChangedFrom: before)
        carryOut(decision, answersUser: kind == .afterOurUnmute)
    }

    /// The app kept in step changed hands. One that another app joined after is no longer
    /// pressed for anything; one that is kept in step again, because the app after it left,
    /// is asked to match a muted microphone, which waits out any press of ours still landing. It
    /// is never pressed to match a live one: a mute just made in it may not have been read yet,
    /// and is followed once it is (issue #56).
    private func handOver(from before: [MeetingApp]) {
        let was = before.last, now = coordinator.synced
        guard was != now else { return }
        if let was, let now, coordinator.inMeeting.contains(was) {
            Log.write("sync: \(now.displayName) joined a meeting after \(was.displayName); "
                      + "\(was.displayName) is no longer kept in step")
            adapters[was]?.release(serial: coordinator.serial)
        }
        if let now, before.contains(now) {
            Log.write("sync: \(now.displayName) is kept in step again")
            let keyDown = holding()
            let decision = coordinator.tookOver(now, micMuted: micMuted(), holding: keyDown)
            carryOut(decision)
            guard !keyDown else { return }
            // A mute of its own the microphone has only now followed is held like one not read
            // yet: the unmute before it may still reach Teams, which would go live over it.
            var followed = false
            if case .follow = decision { followed = true }
            if micMuted(), !followed { return match(now) }
            for adapter in active {
                if adapter.app == now { adapter.takeOver(serial: coordinator.serial) } else { adapter.adopt(serial: coordinator.serial) }
            }
        }
    }

    /// Asks `app` to show what the microphone does, under a new number: what it showed
    /// before is stale, and what it shows once matched is reported again, which is the
    /// evidence a later unmute inside it is followed on.
    private func match(_ app: MeetingApp) {
        let muted = micMuted()
        Log.write("sync: matching \(app.displayName) to the microphone (\(muted ? "muted" : "live"))")
        let serial = coordinator.command(.meetingSync(app))
        for adapter in active {
            if adapter.app == app { adapter.setMuted(muted, serial: serial, held: false) } else { adapter.adopt(serial: serial) }
        }
    }

    private func carryOut(_ decision: SyncCoordinator.Decision, answersUser: Bool = false) {
        switch decision {
        case .nothing:
            break
        case .ignore(let reason):
            Timing.note(reason)
        case .follow(let muted, let reason, let from):
            #if E2E
            if answersUser, let delay = e2eFollowDelay {
                e2eFollowDelay = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.onFollow?(muted, reason, answersUser) }
                break
            }
            #endif
            onFollow?(muted, reason, answersUser)
            inStep(muted, with: from)
        case .inStep(let muted, let reason, let from):
            Timing.note("\(reason), the microphone is already there")
            inStep(muted, with: from)
        case .tell(let app, let muted, let reason):
            Timing.note(reason)
            // Under the current number: telling one app is no reason to make the others'
            // readings stale, a first reading of their own included.
            adapters[app]?.setMuted(muted, serial: coordinator.serial, held: false)
        case .openSilenced:
            onOpenSilenced?()
        case .confirmSilenced:
            if silenced() { askAboutSilence() }
        case .noticeMuteKept:
            onNoticeMuteKept?()
        case .unmuteRefused(let reason, let apps):
            Timing.note(reason + "; muting \(Self.names(apps)) again to match")
            coordinator.refused(apps)
            onNoticeMuteKept?()
            for app in apps where enabled.contains(app) {
                adapters[app]?.setMuted(true, serial: coordinator.serial, held: false)
            }
        }
        onStatusChange?()
    }

    /// The microphone followed `app`. Nothing else is pressed: only the app kept in step
    /// follows the microphone, and an app in a meeting it joined before keeps its own mute.
    /// A command still waiting for another app is dropped, since the microphone has moved
    /// on; no new number, so `app` is never told back what it has just shown.
    private func inStep(_ muted: Bool, with app: MeetingApp) {
        for adapter in active where adapter.app != app { adapter.adopt(serial: coordinator.serial) }
    }

    private static func names(_ apps: [MeetingApp]) -> String {
        apps.isEmpty ? "none" : apps.map(\.displayName).joined(separator: ", ")
    }
}
