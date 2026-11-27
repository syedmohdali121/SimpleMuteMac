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
    }

    private(set) var coordinator = SyncCoordinator()
    private let adapters: [MeetingApp: MeetingSyncAdapter]
    /// Apps whose mute is synced. A switched-off app is not watched, told or asked, and
    /// its meeting does not count towards the two-app rule.
    private var enabled: Set<MeetingApp>

    /// The microphone's mute and whether a key is being held, read at each decision.
    var micMuted: () -> Bool = { false }
    var holding: () -> Bool = { false }

    /// Move the microphone to follow a meeting app. The app is already there.
    var onFollow: ((_ muted: Bool, _ reason: String) -> Void)?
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
            adapter.onChange = { [weak self] muted, serial, call, first in
                self?.changed(app, muted: muted, serial: serial, call: call, first: first)
            }
            adapter.onGaveUp = { [weak self] target in self?.onGaveUp?(app, target) }
            adapter.onSeen = { [weak self] muted, call in
                guard let self, self.enabled.contains(app) else { return }
                let before = self.coordinator.inMeeting
                self.coordinator.seen(app, muted: muted, call: call)
                if before != self.coordinator.inMeeting {
                    Log.write("sync: in a meeting now: \(Self.names(self.coordinator.inMeeting))")
                    self.onStatusChange?()
                }
            }
        }
    }

    var inCall: Bool { coordinator.inCall }

    var status: [AppStatus] {
        MeetingApp.allCases.compactMap { app in
            guard let adapter = adapters[app] else { return nil }
            return AppStatus(app: app, enabled: enabled.contains(app), running: adapter.isRunning,
                             inMeeting: coordinator.inMeeting.contains(app))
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
            coordinator.meetingEnded(app)
        }
        Log.write("sync: \(app.displayName) \(on ? "on" : "off")")
        onStatusChange?()
    }

    // MARK: - Commands and calls

    /// The user sent the microphone to `muted`; every synced app is told.
    func tell(_ muted: Bool, _ command: UserCommand) {
        let serial = coordinator.command(command)
        for adapter in active { adapter.setMuted(muted, serial: serial) }
    }

    /// A press turned out to be a tap: recorded, nothing new is sent.
    func settled(_ command: UserCommand) {
        coordinator.settled(command)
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
        onStatusChange?()
    }

    /// Accessibility was just granted: a call already going on starts being watched now,
    /// rather than at the next call. An adapter already watching ignores this.
    func accessibilityGranted() {
        guard inCall else { return }
        for adapter in active { adapter.startWatching(serial: coordinator.serial, call: coordinator.call) }
    }

    // MARK: - Questions

    /// Asks the synced apps about a microphone whose mute changed underneath this app,
    /// trying after each delay in turn, and decides once: when every app has answered,
    /// or when the last could have, with whatever answers came. An app that never
    /// answers has no say.
    func ask(_ question: SyncCoordinator.Question, after delays: [TimeInterval]) {
        let asked = active
        guard !asked.isEmpty else { return }
        let serial = coordinator.serial
        let call = coordinator.call
        let seenWhenAsked = coordinator.seen
        var readings: [MeetingApp: MeetingReading] = [:]
        var decided = false
        let decide = { [weak self] in
            guard let self, !decided else { return }
            decided = true
            self.carryOut(self.coordinator.decide(question, readings: readings, seenWhenAsked: seenWhenAsked,
                                                  serial: serial, call: call,
                                                  micMuted: self.micMuted(), holding: self.holding()))
        }
        let answer = { (app: MeetingApp, reading: MeetingReading) in
            guard !decided else { return }
            readings[app] = reading
            if readings.count == asked.count { decide() }
        }
        for adapter in asked {
            let app = adapter.app
            // Not running has nothing to show, and need not hold up the others.
            guard adapter.isRunning else {
                answer(app, .unknown)
                continue
            }
            adapter.check(after: delays) { reading in answer(app, reading) }
        }
        // Past the last retry, with room for the read itself.
        let deadline = delays.reduce(0, +) + 1
        DispatchQueue.main.asyncAfter(deadline: .now() + deadline) { decide() }
    }

    // MARK: - Decisions

    private func changed(_ app: MeetingApp, muted: Bool, serial: Int, call: Int, first: Bool) {
        guard enabled.contains(app) else { return }
        let before = coordinator.inMeeting
        let decision = coordinator.changed(app, muted: muted, first: first, serial: serial, call: call,
                                           micMuted: micMuted(), holding: holding())
        if before != coordinator.inMeeting { onStatusChange?() }
        carryOut(decision)
    }

    private func carryOut(_ decision: SyncCoordinator.Decision) {
        switch decision {
        case .nothing:
            break
        case .ignore(let reason):
            Timing.note(reason)
        case .follow(let muted, let reason, let from):
            onFollow?(muted, reason)
            inStep(muted, with: from)
        case .tell(let app, let muted, let reason):
            Timing.note(reason)
            let serial = coordinator.command(.meetingSync(app))
            for adapter in active {
                if adapter.app == app { adapter.setMuted(muted, serial: serial) } else { adapter.adopt(serial: serial) }
            }
        case .openSilenced:
            onOpenSilenced?()
        case .noticeMuteKept:
            onNoticeMuteKept?()
        case .unmuteRefused(let reason):
            Timing.note(reason)
            onNoticeMuteKept?()
        }
    }

    /// The microphone followed `app`: any other app in a meeting is moved to match. With
    /// no other app in a meeting nothing is sent, so a single app is never told back
    /// what it has just shown.
    private func inStep(_ muted: Bool, with app: MeetingApp) {
        let others = coordinator.inMeeting.filter { $0 != app && enabled.contains($0) }
        guard !others.isEmpty else { return }
        let serial = coordinator.command(.meetingSync(app))
        Log.write("sync: \(muted ? "muting" : "unmuting") \(Self.names(others)) to match \(app.displayName)")
        for adapter in active {
            if others.contains(adapter.app) { adapter.setMuted(muted, serial: serial) } else { adapter.adopt(serial: serial) }
        }
    }

    private static func names(_ apps: [MeetingApp]) -> String {
        apps.isEmpty ? "none" : apps.map(\.displayName).joined(separator: ", ")
    }
}
