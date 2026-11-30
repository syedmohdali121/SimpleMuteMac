import AppKit
import Carbon.HIToolbox
import SimpleMuteCore

/// Where the single key stands, for Settings.
enum SingleKeyStatus {
    case off
    case active
    /// Chosen, but Input Monitoring has not been granted.
    case needsPermission
    /// Chosen and granted, but the event tap could not be created.
    case unavailable
}

/// Watches one right-side modifier key through a listen-only event tap and reports a
/// tap of it alone, or a hold of it alone with Hold to Talk on.
///
/// Listen-only: no event is changed or swallowed, so the key keeps working as a
/// modifier everywhere. That needs Input Monitoring, which is asked for only when the
/// user picks a key. While nothing is pressed the tap only passes events along; the
/// one timer runs between the key going down and the hold threshold.
final class SingleKeyMonitor {
    let key: SingleKey
    /// The key went down alone and might become a tap or a hold: the moment to note
    /// what a tap would mean, before anything changes during the press.
    var onPress: ((_ pressedAt: TimeInterval) -> Void)?
    var onTap: ((_ pressedAt: TimeInterval) -> Void)?
    var onHoldBegan: ((_ pressedAt: TimeInterval) -> Void)?
    var onHoldEnded: (() -> Void)?
    /// macOS turned the tap off and it was asked back on: whether it came back is
    /// `isRunning`.
    var onDisabled: (() -> Void)?

    /// While Settings records a new shortcut, a press of the key is part of that
    /// shortcut, not a mute. Suspending ends a hold in flight the normal way.
    var suspended = false {
        didSet { if suspended && !oldValue { reset(silently: false) } }
    }

    /// Whether holding the key alone is push-to-talk. Changing it ends a hold in flight
    /// the normal way; setting the same value again does nothing.
    var holdToTalk: Bool {
        get { detector.holdToTalk }
        set {
            guard newValue != detector.holdToTalk else { return }
            reset(silently: false)
            detector.holdToTalk = newValue
        }
    }

    private var detector: ModifierTapDetector
    /// Ordinary keys seen going down and not yet up, with when they were last seen. Key
    /// codes only, never characters; kept only to know whether another key is down.
    private var heldKeys: [Int64: TimeInterval] = [:]
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?

    /// Input Monitoring, which a listen-only keyboard tap needs. Never prompts.
    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    /// Shows the system prompt the first time; later calls only report the answer.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestListenEventAccess() }

    /// Whether the key is still down, for the hold watchdog and before a hold begins:
    /// that very key, not either of its kind, so a held left-side twin cannot keep a
    /// hold alive. Read from the right-side device bit in the polled flags;
    /// `CGEventSource.keyState` reports right-side modifiers as up even while they are
    /// held (seen on macOS 27.2), so it cannot be used here.
    static func isDown(_ key: SingleKey) -> Bool {
        CGEventSource.flagsState(.hidSystemState).rawValue & key.deviceMask != 0
            || CGEventSource.flagsState(.combinedSessionState).rawValue & key.deviceMask != 0
    }

    /// A mouse button already down when the key goes down — a drag in progress, or a
    /// side button held — which the key then modifies.
    private static var anyButtonDown: Bool {
        (0..<8).contains { number in
            CGMouseButton(rawValue: number).map {
                CGEventSource.buttonState(.combinedSessionState, button: $0)
            } ?? false
        }
    }

    /// NX_SYSDEFINED: volume, brightness, mute and the other media keys, which send no
    /// key-down of their own.
    private static let systemDefined = CGEventType(rawValue: 14)!

    /// An ordinary key already down when the modifier goes down. Seen going down and not
    /// up: a key held longer than this without repeating is let go of, so a release the
    /// tap missed cannot turn every later tap into a chord.
    private func anyKeyDown(at now: TimeInterval) -> Bool {
        heldKeys = heldKeys.filter { now - $0.value < 10 }
        return !heldKeys.isEmpty
    }

    init(key: SingleKey, holdToTalk: Bool) {
        self.key = key
        detector = ModifierTapDetector(holdToTalk: holdToTalk)
    }

    deinit { stop() }

    var isRunning: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    /// False when the tap could not be created, which without Input Monitoring is the
    /// usual reason.
    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        // Mouse-ups, drags and scrolls as well as presses: ⌥-drag and ⌘-scroll use the
        // key as a modifier just as surely as a key press does.
        let types: [CGEventType] = [.flagsChanged, .keyDown, .keyUp, Self.systemDefined,
                                    .leftMouseDown, .rightMouseDown, .otherMouseDown,
                                    .leftMouseUp, .rightMouseUp, .otherMouseUp,
                                    .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                    .scrollWheel]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let callback: CGEventTapCallBack = { _, type, event, info in
            if let info {
                Unmanaged<SingleKeyMonitor>.fromOpaque(info).takeUnretainedValue().handle(type, event)
            }
            return Unmanaged.passUnretained(event)
        }
        guard let port = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                           options: .listenOnly, eventsOfInterest: mask,
                                           callback: callback,
                                           userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            Log.write("single key: event tap could not be created (Input Monitoring: \(Self.hasPermission))", level: .error, console: "the single key's event tap could not be created")
            return false
        }
        let loopSource = CFMachPortCreateRunLoopSource(nil, port, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), loopSource, .commonModes)
        CGEvent.tapEnable(tap: port, enable: true)
        tap = port
        source = loopSource
        Log.write("single key: watching \(key.displayName)")
        return true
    }

    #if E2E
    /// The tap gone for good, as when macOS stops it and it cannot come back. Turning it
    /// off alone races the disabled notice, whose handler turns it back on.
    func disableForTesting() {
        stop()
    }
    #endif

    func stop() {
        reset(silently: true)
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
    }

    /// Forgets the press in flight. Silently when the app has already dealt with the
    /// hold itself; otherwise a hold that had begun is reported ended.
    func reset(silently: Bool) {
        timer?.invalidate()
        timer = nil
        heldKeys.removeAll()
        let event = detector.reset()
        if !silently { deliver(event) }
    }

    // MARK: - Events

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// When the event happened, on the same clock as `now`. Measured from the event
    /// rather than from when it is handled, so a busy moment that delivers a long press's
    /// two edges together does not make it look like a tap.
    ///
    /// The stamp is documented as nanoseconds since startup but has been seen in
    /// `mach_absolute_time` units, so whichever of the two it is closer to is assumed.
    /// nil when it is missing or implausible: substituting the time of handling would
    /// let a late-delivered long press look like a tap.
    private func time(of event: CGEvent) -> TimeInterval? {
        let stamp = event.timestamp
        guard stamp > 0 else { return nil }
        let nanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let ticks = mach_absolute_time()
        var seconds = Double(stamp) / 1e9
        if stamp.distance(to: ticks).magnitude < stamp.distance(to: nanos).magnitude {
            var base = mach_timebase_info_data_t()
            mach_timebase_info(&base)
            seconds = Double(stamp) * Double(base.numer) / Double(base.denom) / 1e9
        }
        let current = now
        return (current - 60 ... current + 0.05).contains(seconds) ? min(seconds, current) : nil
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system turns a tap off when it is slow or when secure input starts.
            // Whatever was in flight can no longer be trusted.
            Log.write("single key: event tap was disabled (\(type.rawValue)), turning it back on")
            reset(silently: false)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            onDisabled?()
        case .flagsChanged:
            flagsChanged(event)
        case .keyUp:
            heldKeys[event.getIntegerValueField(.keyboardEventKeycode)] = nil
        default:
            if type == .keyDown {
                heldKeys[event.getIntegerValueField(.keyboardEventKeycode)] = time(of: event) ?? now
            }
            // Any key, media key, click, drag or scroll while the key is down makes it a
            // modifier.
            if detector.isPressed { deliver(detector.otherInput(at: time(of: event) ?? now)) }
        }
    }

    private func flagsChanged(_ event: CGEvent) {
        let flags = event.flags.rawValue
        let down = flags & key.deviceMask != 0
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
        let at = time(of: event)

        // The flag says whether the key is down whatever the event is about, so a
        // release that went missing is caught at the next modifier change.
        if !down {
            if detector.isPressed { finishPress(at: at) }
            return
        }
        guard code == key.keyCode, !detector.isPressed else {
            // Another modifier changed while this key is down.
            if detector.isPressed { deliver(detector.otherInput(at: at ?? now)) }
            return
        }
        let pressedAt = at ?? now
        deliver(detector.keyDown(at: pressedAt))
        // Already part of a chord: another modifier, ordinary key or mouse button is down
        // too; a password field has secure input on, which hides the keys typed
        // alongside from every tap; Settings is recording a shortcut; or the press
        // cannot be timed.
        if flags & key.otherModifierBits != 0 || anyKeyDown(at: pressedAt) || Self.anyButtonDown
            || IsSecureEventInputEnabled() || suspended || at == nil {
            deliver(detector.otherInput(at: pressedAt))
        } else {
            onPress?(pressedAt)
        }
        armTimer()
    }

    /// A release that cannot be timed still ends a hold, but never becomes a tap.
    private func finishPress(at time: TimeInterval?) {
        timer?.invalidate()
        timer = nil
        guard let time else {
            deliver(detector.reset())
            return
        }
        deliver(detector.keyUp(at: time))
    }

    private func armTimer() {
        timer?.invalidate()
        timer = nil
        guard let deadline = detector.deadline else { return }
        let fire = Timer(timeInterval: max(0, deadline - now), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.timer = nil
            // A release still queued behind this would otherwise start a hold for a key
            // that is already up.
            let down = Self.isDown(self.key)
            if !down { Log.write("single key: released before the hold began") }
            guard down else { return }
            self.deliver(self.detector.tick(at: max(self.now, deadline)))
        }
        RunLoop.main.add(fire, forMode: .common)
        timer = fire
    }

    private func deliver(_ event: ModifierTapDetector.Event?) {
        switch event {
        case .tap(let pressedAt)?: onTap?(pressedAt)
        case .holdBegan(let pressedAt)?: onHoldBegan?(pressedAt)
        case .holdEnded?: onHoldEnded?()
        case nil: break
        }
    }
}
