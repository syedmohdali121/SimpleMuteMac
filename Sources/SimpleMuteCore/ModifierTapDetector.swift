import Foundation

/// Tells a tap of a single modifier key apart from the same key used as a modifier.
///
/// Right Option is typed with all day — ⌥E for an accent, ⌥-click, ⌥⌘ shortcuts — so a
/// press only counts if the key goes down and up again alone, with nothing else
/// pressed or clicked in between. That can only be known on release, which is why the
/// toggle happens then rather than on the press the way the key combination does it.
///
/// With Hold to Talk on, holding the key alone past the hold threshold starts
/// push-to-talk; releasing it ends it. A chord that starts once push-to-talk has begun
/// does not end it: the user is talking, and typing while doing so is normal.
///
/// Time is passed in, as in `HoldGesture`, so every case can be tested.
public struct ModifierTapDetector {

    public enum Event: Equatable {
        /// Pressed and released alone, quickly: toggle the mute. Carries the time of the
        /// press, which decides what the tap belongs to if a call starts or ends in
        /// between.
        case tap(pressedAt: TimeInterval)
        /// Held alone past the threshold with Hold to Talk on. Carries the time of the
        /// press, so the hold is measured from when the key went down.
        case holdBegan(pressedAt: TimeInterval)
        /// The key behind a `holdBegan` came up, or the press was abandoned.
        case holdEnded
    }

    private enum State: Equatable {
        case idle
        case pressed(since: TimeInterval)
        case chord
        case holding
    }

    public var holdToTalk: Bool
    private var state: State = .idle

    public init(holdToTalk: Bool = false) {
        self.holdToTalk = holdToTalk
    }

    /// True from the key going down until it comes up or the press is reset.
    public var isPressed: Bool { state != .idle }

    /// When `tick` should next be called, or nil when nothing is waiting on the clock.
    public var deadline: TimeInterval? {
        guard holdToTalk, case .pressed(let since) = state else { return nil }
        return since + HoldGesture.holdThreshold
    }

    /// The key went down. A second down while it is already down changes nothing.
    public mutating func keyDown(at now: TimeInterval) -> Event? {
        guard state == .idle else { return nil }
        state = .pressed(since: now)
        return nil
    }

    /// The key came up.
    public mutating func keyUp(at now: TimeInterval) -> Event? {
        defer { state = .idle }
        switch state {
        case .pressed(let since):
            // At or past the threshold it was not a tap. With Hold to Talk on, `tick`
            // would have turned it into a hold; arriving here instead means the timer
            // was late, and a hold that begins and ends at once changes nothing.
            // A release dated before its press means the timing cannot be trusted, and an
            // untrusted press must never toggle the microphone.
            let held = now - since
            return held >= 0 && held < HoldGesture.holdThreshold ? .tap(pressedAt: since) : nil
        case .holding:
            return .holdEnded
        case .idle, .chord:
            return nil
        }
    }

    /// Anything else happened while the key was down: another key, another modifier, a
    /// click. Before push-to-talk begins, that makes the press an ordinary modifier.
    public mutating func otherInput(at now: TimeInterval) -> Event? {
        if case .pressed = state { state = .chord }
        return nil
    }

    /// The clock reached `deadline`.
    public mutating func tick(at now: TimeInterval) -> Event? {
        guard holdToTalk, case .pressed(let since) = state,
              now - since >= HoldGesture.holdThreshold else { return nil }
        state = .holding
        return .holdBegan(pressedAt: since)
    }

    /// Forgets the press in flight: sleep, a locked screen, the event tap being turned
    /// off by the system. A hold that had begun is reported ended.
    public mutating func reset() -> Event? {
        defer { state = .idle }
        return state == .holding ? .holdEnded : nil
    }
}
