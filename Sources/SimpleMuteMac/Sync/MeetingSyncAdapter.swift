import Foundation
import SimpleMuteCore

/// What a change an app showed is about.
enum MeetingChange {
    /// The first reading of its meeting: how the call starts.
    case first
    /// Made inside the app.
    case inApp
    /// The app shows muted after our press to unmute it: the user is told, whenever it is.
    case afterOurUnmute
}

/// Talks to one meeting app: presses its mute, watches it while a microphone is in use,
/// and answers one-off questions about it. What the readings mean is decided by the
/// `SyncCoordinator`; an adapter only reports them.
///
/// Every reading goes out with the command number and the call it was taken under, so
/// the coordinator can drop one taken before a newer command or in an earlier call.
/// Callbacks run on the main queue.
protocol MeetingSyncAdapter: AnyObject {
    var app: MeetingApp { get }
    var isRunning: Bool { get }

    /// The app showed something it was not asked to: a change made inside it, or the
    /// first reading of its meeting.
    var onChange: ((_ muted: Bool, _ serial: Int, _ call: Int, _ kind: MeetingChange) -> Void)? { get set }
    /// The app would not follow a command, however often it was pressed.
    var onGaveUp: ((_ target: Bool) -> Void)? { get set }
    /// What the app shows, when that changes or a new command has been made since: true
    /// for muted, or nil once its mute control is gone — out of its meeting, or quit.
    /// Sent with the call and the command it was read under.
    var onSeen: ((_ muted: Bool?, _ call: Int, _ serial: Int) -> Void)? { get set }

    /// Moves the app to `muted`, in the background, until it shows it or gives up. `held`:
    /// asked by a key that is still down, and may be talking.
    func setMuted(_ muted: Bool, serial: Int, held: Bool)
    /// The key that asked for command `serial` came up again as a tap.
    func keyReleased(serial: Int)
    /// A microphone opened. Watches the app until `stopWatching`; `serial` is the
    /// latest command and `call` the call being watched, both sent back with readings.
    func startWatching(serial: Int, call: Int)
    func stopWatching()
    /// A command the app is not told, because it already shows it: later readings must
    /// still carry its number.
    func adopt(serial: Int)
    /// The app is no longer kept in step: nothing more is pressed for what it was asked.
    func release(serial: Int)
    /// The app is kept in step again, over a live microphone. Nothing is pressed; what it
    /// shows is looked at afresh.
    func takeOver(serial: Int)
    /// One look at the app, tried after each delay in turn.
    ///
    /// `confirmLive`: muted is answered at once, live only once a mute made in the app just
    /// before would have had its time to show. Teams behind another app shows one up to 1.2 s
    /// late, and Zoom about 1 s late anywhere.
    func check(after delays: [TimeInterval], confirmLive: Bool, _ completion: @escaping (MeetingReading) -> Void)
}
