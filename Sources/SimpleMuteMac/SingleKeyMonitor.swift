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
    var onTap: (() -> Void)?
    var onHoldBegan: ((_ pressedAt: TimeInterval) -> Void)?
    var onHoldEnded: (() -> Void)?

    var holdToTalk: Bool {
        get { detector.holdToTalk }
        set {
            detector.holdToTalk = newValue
            reset(silently: true)
        }
    }

    private var detector: ModifierTapDetector
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?

    /// Input Monitoring, which a listen-only keyboard tap needs. Never prompts.
    static var hasPermission: Bool { CGPreflightListenEventAccess() }

    /// Shows the system prompt the first time; later calls only report the answer.
    @discardableResult
    static func requestPermission() -> Bool { CGRequestListenEventAccess() }

    /// Whether the key is still down, for the hold watchdog. The side-independent flag
    /// is read because it is certain: clear means this key is up.
    static func isDown(_ key: SingleKey) -> Bool {
        CGEventSource.flagsState(.combinedSessionState).rawValue & key.genericMask != 0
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
        let types: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown,
                                    .rightMouseDown, .otherMouseDown]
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
            Log.write("single key: event tap could not be created (Input Monitoring: \(Self.hasPermission))")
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
        let event = detector.reset()
        if !silently { deliver(event) }
    }

    // MARK: - Events

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func handle(_ type: CGEventType, _ event: CGEvent) {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // The system turns a tap off when it is slow or when secure input starts.
            // Whatever was in flight can no longer be trusted.
            Log.write("single key: event tap was disabled (\(type.rawValue)), turning it back on")
            reset(silently: false)
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
        case .flagsChanged:
            flagsChanged(event)
        default:
            // Any key or click while the key is down makes it a modifier.
            if detector.isPressed { deliver(detector.otherInput(at: now)) }
        }
    }

    private func flagsChanged(_ event: CGEvent) {
        let flags = event.flags.rawValue
        let down = flags & key.deviceMask != 0
        let code = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))

        // The flag says whether the key is down whatever the event is about, so a
        // release that went missing is caught at the next modifier change.
        if !down {
            if detector.isPressed { finishPress() }
            return
        }
        guard code == key.keyCode, !detector.isPressed else {
            // Another modifier changed while this key is down.
            if detector.isPressed { deliver(detector.otherInput(at: now)) }
            return
        }
        deliver(detector.keyDown(at: now))
        // Already part of a chord: another modifier is down too, or a password field has
        // secure input on, which hides the keys typed alongside from every tap.
        if flags & key.otherModifierBits != 0 || IsSecureEventInputEnabled() {
            deliver(detector.otherInput(at: now))
        }
        armTimer()
    }

    private func finishPress() {
        timer?.invalidate()
        timer = nil
        deliver(detector.keyUp(at: now))
    }

    private func armTimer() {
        timer?.invalidate()
        timer = nil
        guard let deadline = detector.deadline else { return }
        let fire = Timer(timeInterval: max(0, deadline - now), repeats: false) { [weak self] _ in
            guard let self else { return }
            self.timer = nil
            self.deliver(self.detector.tick(at: max(self.now, deadline)))
        }
        RunLoop.main.add(fire, forMode: .common)
        timer = fire
    }

    private func deliver(_ event: ModifierTapDetector.Event?) {
        switch event {
        case .tap?: onTap?()
        case .holdBegan(let pressedAt)?: onHoldBegan?(pressedAt)
        case .holdEnded?: onHoldEnded?()
        case nil: break
        }
    }
}
