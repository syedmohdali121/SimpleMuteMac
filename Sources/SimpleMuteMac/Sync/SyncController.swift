import Foundation
import SimpleMuteCore

/// Owns the meeting-app adapters and the `SyncCoordinator`, and carries out what the
/// coordinator decides. The microphone itself, the tones and the keys stay with the
/// app delegate, which this reaches only through the closures below. Main thread only.
final class SyncController {

    private(set) var coordinator = SyncCoordinator()
    private let adapters: [MeetingSyncAdapter]

    /// The microphone's mute and whether a key is being held, read at each decision.
    var micMuted: () -> Bool = { false }
    var holding: () -> Bool = { false }

    /// Move the microphone to follow a meeting app. The app is already there.
    var onFollow: ((_ muted: Bool, _ reason: String) -> Void)?
    /// App and microphone both say live: open the device the call is using.
    var onOpenSilenced: (() -> Void)?
    /// The mute was kept against something opening the microphone: say so.
    var onNoticeMuteKept: (() -> Void)?
    /// A meeting app would not follow a command.
    var onGaveUp: ((_ app: MeetingApp, _ target: Bool) -> Void)?

    init(adapters: [MeetingSyncAdapter]) {
        self.adapters = adapters
        for adapter in adapters {
            let app = adapter.app
            adapter.onChange = { [weak self] muted, serial, call, first in
                self?.changed(app, muted: muted, serial: serial, call: call, first: first)
            }
            adapter.onGaveUp = { [weak self] target in self?.onGaveUp?(app, target) }
        }
    }

    var inCall: Bool { coordinator.inCall }

    /// A press turned out to be a tap: recorded, nothing new is sent.
    func settled(_ command: UserCommand) {
        coordinator.settled(command)
    }

    /// The user sent the microphone to `muted`; every meeting app is told.
    func tell(_ muted: Bool, _ command: UserCommand) {
        let serial = coordinator.command(command)
        for adapter in adapters { adapter.setMuted(muted, serial: serial) }
    }

    /// Something opened a microphone. False when a call was already under way.
    @discardableResult
    func callStarted() -> Bool {
        guard coordinator.callStarted() else { return false }
        for adapter in adapters { adapter.startWatching(serial: coordinator.serial, call: coordinator.call) }
        return true
    }

    /// The call is over: the meeting apps stop being watched.
    func callEnded() {
        guard coordinator.callEnded() else { return }
        for adapter in adapters { adapter.stopWatching() }
    }

    /// Accessibility was just granted: a call already going on starts being watched now,
    /// rather than at the next call. An adapter already watching ignores this.
    func accessibilityGranted() {
        guard inCall else { return }
        for adapter in adapters { adapter.startWatching(serial: coordinator.serial, call: coordinator.call) }
    }

    /// Asks the meeting apps about a microphone whose mute changed underneath the app,
    /// trying after each delay in turn.
    func ask(_ question: SyncCoordinator.Question, after delays: [TimeInterval]) {
        let serial = coordinator.serial
        let call = coordinator.call
        for adapter in adapters {
            let app = adapter.app
            adapter.check(after: delays) { [weak self] reading in
                guard let self else { return }
                self.carryOut(self.coordinator.answered(question, by: app, reading, serial: serial, call: call,
                                                        micMuted: self.micMuted(), holding: self.holding()))
            }
        }
    }

    private func changed(_ app: MeetingApp, muted: Bool, serial: Int, call: Int, first: Bool) {
        carryOut(coordinator.changed(app, muted: muted, first: first, serial: serial, call: call,
                                     micMuted: micMuted(), holding: holding()))
    }

    private func carryOut(_ decision: SyncCoordinator.Decision) {
        switch decision {
        case .nothing:
            break
        case .ignore(let reason):
            Timing.note(reason)
        case .follow(let muted, let reason):
            onFollow?(muted, reason)
        case .openSilenced:
            onOpenSilenced?()
        case .noticeMuteKept:
            onNoticeMuteKept?()
        }
    }
}
