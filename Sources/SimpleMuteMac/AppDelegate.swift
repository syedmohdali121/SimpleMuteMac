import AppKit
import ApplicationServices
import SimpleMuteCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var menuBar = MenuBarPresenter(menuDelegate: self)
    /// Every surface that shows the mute. `DynamicIslandPresenter` joins this list once
    /// an SDK lets it start a Live Activity.
    private lazy var presenters: [MuteIndicatorPresenter] = [menuBar]
    private let audio = AudioController()
    /// The browser extension's way in.
    private let bridge = BrowserBridge()
    /// Web meetings (Google Meet, Scaler, …), through the extension.
    private lazy var meet = BrowserSyncAdapter(bridge: bridge)
    /// The meeting apps whose own mute follows the microphone, and back.
    private lazy var sync = SyncController(
        adapters: [MuteControlAdapter(TeamsControl()), MuteControlAdapter(ZoomControl()),
                   MuteControlAdapter(WhatsAppControl()), meet],
        enabled: Settings.syncedApps)
    private let feedback = Feedback()
    private lazy var windows = WindowCoordinator(actions: settingsActions)
    private let updater = Updater()
    /// This launch is the update the last run installed.
    private var updated: Updater.Updated?
    /// The update version the open menu offers, so closing it only clears that badge.
    private var updateShown: String?
    /// Why the last install did not go ahead; empty while one is under way or none was tried.
    private var lastInstallProblem = ""

    private var shortcut = Settings.shortcut
    private var signalSources: [DispatchSourceSignal] = []
    private var previewTimer: Timer?
    private var previewToneIsUnmute = false

    /// Alive only between a press of the shortcut and whatever ends it, so the app
    /// still has nothing running while you are not touching the keyboard.
    private var hold = HoldGesture()
    private var holdTimer: Timer?

    private var releaseToken = 0
    /// Bumped by a mute the user makes, so a clear already scheduled for the end of the
    /// last call leaves that mute alone.
    private var clearToken = 0
    /// How long nothing may capture before the call counts as over. Long enough for a
    /// Bluetooth headset to renegotiate when a call moves onto it.
    private static let idleGrace: TimeInterval = 5
    private var wasInputActive = false
    /// When capture last fell to idle. A press made after it belongs to the user now,
    /// not to the call that ended.
    private var idleAt = -TimeInterval.infinity
    /// A shortcut press while a leftover mute counts. With Hold to Talk on, it is only a
    /// tap once the key comes back up, and only if nothing has changed in between.
    private var leftoverPress: (at: TimeInterval, token: Int)?

    /// Watches the single key while one is chosen and Input Monitoring allows it.
    private var singleKeyMonitor: SingleKeyMonitor?
    /// Which trigger the hold in flight belongs to. Only that trigger's release may end
    /// it, and a second trigger cannot start one on top of it.
    private enum HoldOwner { case shortcut, singleKey }
    private var holdOwner: HoldOwner?
    /// When capture last started or stopped, so a single-key tap can tell that a call
    /// began or ended while the key was down.
    private var captureChangedAt = -TimeInterval.infinity
    /// What a tap of the single key meant when it went down: clear a leftover mute, or
    /// toggle. Decided then, so a call starting during the press cannot change it.
    private var singleKeyPress: (at: TimeInterval, clearsLeftover: Bool)?
    /// Settings is recording a new shortcut. Kept here rather than only on the monitor,
    /// because choosing another key or regaining permission replaces the monitor, and
    /// the new one must be suspended too.
    private var recordingShortcut = false
    /// Whether the shortcut is actually registered. A key another app already owns is
    /// refused, and with the icon hidden nothing else would say so.
    private var shortcutRegistered = true
    private var triggerAlert = TriggerAlert()
    /// The trigger problems the open menu lists: only these are seen when it closes.
    private var triggerProblemsShown: Set<Int> = []

    /// Whether Accessibility was allowed when last looked at, to notice it being granted.
    /// Read at launch, so a grant made before the app is first activated still counts.
    private var wasTrusted = AX.isTrusted

    /// When the current stretch of capture began (`sync.inCall` says whether one is under
    /// way). The first seconds of a call are the meeting app deciding how it starts,
    /// which is followed without a sound.
    private var callBegan = -TimeInterval.infinity

    /// When the mute tone last said that a mute was kept against something opening the
    /// microphone, so a device that keeps doing it does not turn into a drum roll.
    private var lastNotice = -TimeInterval.infinity

    /// When a microphone muted from outside was last opened, so something that keeps
    /// muting it again is left alone rather than fought every half second.
    private var recentOpens: [TimeInterval] = []
    /// Switches verbose logging off when its day is up.
    private var verboseExpiry: Timer?
    #if E2E
    /// The last diagnostics zip, for the harness.
    private var lastExport = ""
    #endif
    private var gaveUpOpening = false

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        #if E2E
        TestHook.start { [weak self] in self?.e2e($0) ?? ["error": "gone"] }
        #endif
        // First: the helper that relaunched this version waits to hear that it started.
        updated = updater.finishUpdate()
        applyVerboseLogging()
        startBrowserBridge()
        // Read first: the launch event is only current while this method runs.
        let atLogin = launchedAsLoginItem

        HotKeyManager.shared.installHandler()
        HotKeyManager.shared.onTrigger = { [weak self] in self?.shortcutPressed() }
        HotKeyManager.shared.onRelease = { [weak self] in self?.shortcutReleased() }
        shortcutRegistered = HotKeyManager.shared.register(shortcut)
        if !shortcutRegistered { Log.write("⚠︎ shortcut \(shortcut.displayString) could not be registered", level: .error, console: "the shortcut could not be registered") }
        configureSingleKey()
        // Granting Input Monitoring in System Settings and coming back should take
        // effect without a restart, where macOS allows it.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            self?.configureSingleKey()
            self?.checkTriggers("app became active")
            self?.accessibilityMayHaveChanged()
            self?.windows.model.refresh()
        }
        // Access granted in System Settings and the user goes straight back to Teams,
        // without SimpleMuteMac becoming active: noticed on that switch instead. A
        // cheap check, and none at all once access is there.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.wasTrusted else { return }
            self.accessibilityMayHaveChanged()
        }

        // Nothing is polled while no microphone is open: CoreAudio reports capture
        // starting and stopping, and the Teams button is only read while it is open.
        audio.onInputActivityChange = { [weak self] in
            guard let self else { return }
            let active = self.audio.isInputActive
            // This also fires when a device is plugged in or removed, so only a real
            // fall to idle ends the call.
            if active { self.feedback.warmUp() } else if self.wasInputActive { self.scheduleCallEnd() }
            self.wasInputActive = active
            self.render()
        }
        audio.onCaptureStarted = { [weak self] in self?.captureStarted() }
        // The only moment the icon cannot be trusted, so it is the moment to be loud.
        audio.onMuteLost = { [weak self] in self?.warnMuteLost() }
        audio.onReopenedWhileMuted = { [weak self] in self?.reopenedWhileMuted() }
        audio.onSilencedWhileLive = { [weak self] in self?.silencedWhileLive() }
        // A leftover mute undone or redone elsewhere has to reach the icon.
        audio.onMuteChange = { [weak self] in self?.render() }
        sync.micMuted = { [weak self] in self?.audio.isMuted ?? false }
        sync.holding = { [weak self] in self?.hold.isHolding ?? false }
        sync.silenced = { [weak self] in self.map { !$0.audio.isMuted && $0.audio.isCaptureSilent } ?? false }
        sync.onFollow = { [weak self] muted, reason, answersUser in self?.follow(muted, reason, answersUser: answersUser) }
        sync.onOpenSilenced = { [weak self] in self?.openSilenced() }
        sync.onNoticeMuteKept = { [weak self] in self?.noticeMuteKept() }
        sync.onGaveUp = { [weak self] app, target in self?.meetingAppWouldNotFollow(app, target) }
        sync.onStatusChange = { [weak self] in self?.windows.model.refresh() }
        // Read fresh from the hardware: an install quits, which gives every microphone back.
        // A Hold to Talk key held down has only lifted the mute until it comes up.
        // Nor while a call that just stopped capturing may only be switching microphones:
        // the same grace that decides a call has ended.
        updater.installBlock = { [weak self] in
            guard let self else { return .microphoneInUse }
            let capturing = self.audio.recheckInputActivity()
            let ending = ProcessInfo.processInfo.systemUptime - self.idleAt < Self.idleGrace
            return UpdateCheck.installBlock(microphoneInUse: capturing,
                                            callUnderWay: self.sync.inCall || ending,
                                            muted: self.audio.isMuted || self.audio.hasLeftoverMute
                                                || self.hold.isHolding)
        }
        updater.onChange = { [weak self] in self?.render() }
        updater.schedule()
        installSignalHandlers()
        observeSessionInterruptions()
        installMainMenu()
        SingleInstance.observe { [weak self] in self?.showFront() }
        checkTriggers("launch")
        render()
        Timing.note("accessibility trusted: \(AX.isTrusted)")
        // Launched into a call already under way, which nothing will report starting.
        wasInputActive = audio.isInputActive
        if audio.isInputActive { captureStarted() }
        // The icon is hidden while nothing is listening, so a launch by hand would
        // otherwise show nothing at all. A launch at login is meant to be silent. The
        // first manual launch shows the welcome instead, which also asks about Teams
        // sync: Accessibility is no longer requested on its own at launch.
        if TestHook.isActive {
            // Launched by the end-to-end harness: nothing on screen to get in its way.
        } else if openWhatsNew(atLogin: atLogin, lostPermission: updated?.lostPermission ?? false) {
            // Updated, by itself or otherwise, to a version with something to show.
        } else if let updated {
            // Relaunched by the update: ask again for what macOS forgot, show what else needs
            // attention, or say it updated.
            windows.model.refresh()
            openSettings(pane: updated.lostPermission ? .permissions
                : windows.model.needingAttention.first ?? .about)
        } else if WelcomeGate.shouldShow(launchedAtLogin: atLogin, welcomeSeen: Settings.welcomeSeen) {
            showWelcome()
        } else if !atLogin {
            openSettings()
        }
    }

    /// Opening the app again from Spotlight, Launchpad or Finder while it runs. With
    /// no icon on screen this is the way back to Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showFront()
        return false
    }

    private var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// Only on screen while Settings is open and the app is in the Dock; it is there so
    /// ⌘W and ⌘Q do what they do everywhere else.
    private func installMainMenu() {
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit SimpleMuteMac",
                                   action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)),
                                      keyEquivalent: "w"))
        let main = NSMenu()
        for (title, submenu) in [("SimpleMuteMac", appMenu), ("Window", windowMenu)] {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            main.addItem(item)
        }
        NSApp.mainMenu = main
    }

    func applicationWillTerminate(_ notification: Notification) {
        HotKeyManager.shared.unregister()
        singleKeyMonitor?.stop()
        stopHoldWatchdog()
        // A HAL mute outlives this process, so leaving one behind would kill the
        // microphone system wide with nothing in the macOS UI to explain it.
        audio.restoreOnExit()
        Log.write("quit")
        Log.flush()
    }

    /// `applicationWillTerminate` never runs for SIGTERM or SIGINT, which is how a
    /// killed or logged-out session used to leave the microphone muted for good.
    private func installSignalHandlers() {
        for value in [SIGTERM, SIGINT, SIGHUP] {
            signal(value, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: value, queue: .main)
            source.setEventHandler { [weak self] in
                Log.write("signal \(value)")
                self?.audio.restoreOnExit()
                NSApp.terminate(nil)
            }
            source.resume()
            signalSources.append(source)
        }
    }

    // MARK: - Muting

    /// The press edge of the shortcut. The toggle happens here, at the speed it always
    /// had, and whether it stands is decided when the key comes back up — waiting to
    /// find out would put the hold threshold in front of every mute.
    private func shortcutPressed() {
        let t0 = DispatchTime.now().uptimeNanoseconds
        Timing.note("press  \(modifierReport()) holdToTalk=\(Settings.holdToTalk)")
        // The single key is holding the microphone right now; a press of the shortcut on
        // top of it would toggle underneath that hold.
        guard holdOwner != .singleKey else { return Timing.note("press ignored, the single key holds") }
        if audio.hasLeftoverMute && !audio.isMuted {
            guard Settings.holdToTalk else { return clearLeftoverMute() }
            // Clearing it reaches devices this app cannot put back, so a hold has
            // nothing to revert to. Only a tap clears it, decided on release. Key repeat
            // sends the press again, and must not restart the clock; a press whose
            // release never came is given up after the hold ceiling.
            let now = ProcessInfo.processInfo.systemUptime
            if let press = leftoverPress, now - press.at < HoldGesture.maxHold { return }
            leftoverPress = (now, releaseToken)
            return
        }
        leftoverPress = nil
        guard Settings.holdToTalk else { return toggle(pressedAt: nil, source: .shortcut) }
        // One hold at a time: a press while the single key holds the microphone would
        // otherwise toggle it underneath that hold.
        guard holdOwner == nil, !hold.isHolding else { return }
        let before = audio.isMuted
        apply(!before, since: t0, .pressed(.shortcut))
        hold.began(stateBefore: before, at: ProcessInfo.processInfo.systemUptime)
        holdOwner = .shortcut
        startHoldWatchdog()
    }

    /// The release edge. A tap leaves the toggle standing; a hold hands the microphone
    /// back to the state it was in before the key went down.
    private func shortcutReleased() {
        let now = ProcessInfo.processInfo.systemUptime
        if let press = leftoverPress {
            leftoverPress = nil
            guard now - press.at < HoldGesture.holdThreshold else { return }
            // A call starting or ending while the key was down makes the press about a
            // state that is gone; clearing now could open a microphone in the new call.
            // The HAL is asked first, since that call may not have been reported yet.
            guard audio.recheckInputActivity() != nil, press.token == releaseToken,
                  audio.hasLeftoverMute, !audio.isMuted else { return }
            clearLeftoverMute()
            return
        }
        guard holdOwner == .shortcut else { return }
        finishHold(at: now)
    }

    /// Ends a hold on its release, from the shortcut or the single key.
    private func finishHold(at now: TimeInterval) {
        let elapsed = hold.held(at: now)
        let source = holdSource
        holdOwner = nil
        guard let outcome = hold.ended(at: now) else {
            Timing.note("release with no press in flight")
            return
        }
        Timing.note(String(format: "release after %.0f ms -> %@",
                           (elapsed ?? 0) * 1000,
                           outcome == .keep ? "tap, toggle stands" : "hold, reverting"))
        stopHoldWatchdog()
        if outcome == .keep { sync.settled(.tap(source)) }
        settle(outcome, source: source, pressedAt: now - (elapsed ?? 0))
    }

    // MARK: - Single key

    /// The single key was tapped alone. Known only on release, so the toggle happens
    /// then; `pressedAt` is when the key went down.
    private func singleKeyTapped(pressedAt: TimeInterval) {
        Timing.note("single key tap")
        leftoverPress = nil
        let press = singleKeyPress
        singleKeyPress = nil
        // The shortcut is holding the microphone; a tap on top would toggle underneath.
        guard holdOwner == nil else { return Timing.note("single key tap ignored, the shortcut holds") }
        if press?.clearsLeftover == true || (audio.hasLeftoverMute && !audio.isMuted) {
            // Meant to clear a leftover, or one appeared during the press. Either way it
            // only goes ahead if nothing changed: a call starting or ending while the key
            // was down makes the press about a state that is gone, and the HAL may not
            // have reported it yet.
            guard press?.clearsLeftover == true, audio.recheckInputActivity() != nil,
                  captureChangedAt < pressedAt, audio.hasLeftoverMute, !audio.isMuted
            else { return Timing.note("single key tap dropped, the microphone changed during it") }
            return clearLeftoverMute()
        }
        toggle(pressedAt: pressedAt, source: .singleKey)
    }

    private func singleKeyPressed(at pressedAt: TimeInterval) {
        singleKeyPress = (pressedAt, audio.hasLeftoverMute && !audio.isMuted)
    }

    /// Held alone past the threshold with the single-key hold on: the same push-to-talk
    /// as a held shortcut, measured from when the key went down.
    private func singleKeyHoldBegan(pressedAt: TimeInterval) {
        // A leftover is only cleared by a tap; another hold already owns the microphone.
        guard Settings.singleKeyHold, holdOwner == nil, !hold.isHolding,
              !(audio.hasLeftoverMute && !audio.isMuted) else { return }
        Timing.note("single key hold")
        leftoverPress = nil
        let before = audio.isMuted
        apply(!before, since: DispatchTime.now().uptimeNanoseconds, .holdBegan(.singleKey))
        hold.began(stateBefore: before, at: pressedAt)
        holdOwner = .singleKey
        startHoldWatchdog()
    }

    private func singleKeyHoldEnded() {
        guard holdOwner == .singleKey else { return }
        finishHold(at: ProcessInfo.processInfo.systemUptime)
    }

    /// Starts or stops watching the single key to match the setting and the permission.
    /// `ask` shows the Input Monitoring prompt, only ever because the user just chose a
    /// key.
    private func configureSingleKey(ask: Bool = false) {
        guard let key = Settings.singleKey else {
            stopSingleKey()
            return
        }
        if let monitor = singleKeyMonitor, monitor.key == key, monitor.isRunning {
            monitor.holdToTalk = Settings.singleKeyHold
            return
        }
        stopSingleKey()
        guard SingleKeyMonitor.hasPermission || (ask && SingleKeyMonitor.requestPermission()) else {
            Log.write("single key: \(key.displayName) chosen, Input Monitoring not granted")
            return
        }
        let monitor = SingleKeyMonitor(key: key, holdToTalk: Settings.singleKeyHold)
        monitor.suspended = recordingShortcut
        monitor.onPress = { [weak self] pressedAt in self?.singleKeyPressed(at: pressedAt) }
        monitor.onTap = { [weak self] pressedAt in self?.singleKeyTapped(pressedAt: pressedAt) }
        monitor.onHoldBegan = { [weak self] pressedAt in self?.singleKeyHoldBegan(pressedAt: pressedAt) }
        monitor.onHoldEnded = { [weak self] in self?.singleKeyHoldEnded() }
        monitor.onDisabled = { [weak self] in self?.checkTriggers("the single key's event tap was turned off") }
        if monitor.start() { singleKeyMonitor = monitor }
    }

    private func stopSingleKey() {
        if holdOwner == .singleKey { endHold() }
        singleKeyMonitor?.stop()
        singleKeyMonitor = nil
    }

    /// Read from the live state each time: Input Monitoring can be revoked while the tap
    /// still looks enabled.
    private var triggerHealth: TriggerHealth {
        var problem: TriggerHealth.SingleKeyProblem?
        if Settings.singleKey != nil {
            if !SingleKeyMonitor.hasPermission { problem = .needsPermission }
            else if singleKeyMonitor?.isRunning != true { problem = .unavailable }
        }
        return TriggerHealth(shortcut: shortcut.displayString, shortcutRegistered: shortcutRegistered,
                             singleKey: Settings.singleKey?.displayName, singleKeyProblem: problem)
    }

    /// Says once, with a badge on the icon, that a way to mute stopped working.
    private func checkTriggers(_ reason: String) {
        let health = triggerHealth
        guard triggerAlert.update(health) else { return }
        Log.write(health.problems.isEmpty ? "triggers: working again (\(reason))"
                                          : "⚠︎ triggers: \(health.problems.joined(separator: "; ")) (\(reason))")
        render()
    }

    @objc private func openTriggerSettings() { openSettings(pane: triggerHealth.pane) }

    private var singleKeyStatus: SingleKeyStatus {
        guard Settings.singleKey != nil else { return .off }
        if singleKeyMonitor?.isRunning == true { return .active }
        return SingleKeyMonitor.hasPermission ? .unavailable : .needsPermission
    }

    /// Which modifiers are physically down right now.
    ///
    /// The tell for a remapped mouse button: software that synthesises ⌃⌥⌘M posts the
    /// chord and drops it again in the same breath, so the hotkey fires with nothing
    /// actually held down — which is also why the watchdog cannot trust its own reading
    /// on that path.
    private func modifierReport() -> String {
        let down = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var out = ""
        if down.contains(.control) { out += "⌃" }
        if down.contains(.option)  { out += "⌥" }
        if down.contains(.shift)   { out += "⇧" }
        if down.contains(.command) { out += "⌘" }
        return "physical=[" + (out.isEmpty ? "none" : out) + "]"
    }

    @objc func toggleMute() { toggle(pressedAt: nil, source: .menu) }

    /// `pressedAt` is when the key behind the toggle went down, if one did: a mute
    /// pressed during a call belongs to that call even when it lands after capture
    /// stopped.
    private func toggle(pressedAt: TimeInterval?, source: TriggerSource) {
        if audio.hasLeftoverMute && !audio.isMuted { return clearLeftoverMute() }
        let t0 = DispatchTime.now().uptimeNanoseconds
        // The menu names an absolute state, so a press still in flight has nothing left
        // to say about it.
        cancelHold()
        let target = !audio.isMuted
        if target, (pressedAt ?? ProcessInfo.processInfo.systemUptime) >= idleAt { userMuted() }
        apply(target, since: t0, .tap(source))
    }

    /// Drops the hold in flight without acting on it, whichever trigger owns it, and the
    /// single key's own press with it, so a late release cannot settle a later hold.
    private func cancelHold() {
        hold.cancel()
        dropHoldOwner()
        stopHoldWatchdog()
        sync.keysReleased()
    }

    /// What is holding the microphone, for telling the meeting apps where a hold came from.
    private var holdSource: TriggerSource { holdOwner == .singleKey ? .singleKey : .shortcut }

    private func dropHoldOwner() {
        if holdOwner == .singleKey { singleKeyMonitor?.reset(silently: true) }
        holdOwner = nil
    }

    /// `pressedAt` is when the key went down: a tap pressed during a call belongs to
    /// that call, even if it is released after capture stopped.
    private func settle(_ outcome: HoldGesture.Outcome, source: TriggerSource,
                        pressedAt: TimeInterval? = nil) {
        defer { sync.keysReleased() }
        // A tap that stands has already been applied on the press edge. A hold that
        // reverts only puts back what was there, which says nothing about who owns it.
        guard case .revert(let previous) = outcome else {
            if audio.isMuted, (pressedAt ?? ProcessInfo.processInfo.systemUptime) >= idleAt { userMuted() }
            return
        }
        apply(previous, since: DispatchTime.now().uptimeNanoseconds, .holdEnded(source))
    }

    /// A mute the user committed to, which is theirs to keep even if it lands in the
    /// moments after a call ends.
    private func userMuted() { clearToken += 1 }

    /// The HAL runs first and synchronously, because it is the only layer that decides
    /// whether the microphone is actually live. Teams is told afterwards, in the
    /// background, and pressed again until its label shows it followed. It is still
    /// allowed to fail — an organiser's hard mute will not budge — and then the error
    /// tone says the two disagree, rather than leaving the user to find out from the
    /// silence.
    ///
    /// Teams is told on the hold edges too, and has to be: its Mute button is a second,
    /// app-level mute, so a hold that opened the microphone without pressing it would
    /// leave Teams still muted and the user talking to nobody.
    ///
    /// `t0` comes from the caller so the stopwatch still covers the state read that
    /// chose `target`.
    private func apply(_ target: Bool, since t0: UInt64, _ command: UserCommand) {
        let t1 = DispatchTime.now().uptimeNanoseconds

        // Play before unmuting and after muting, so the tone always happens while the
        // microphone is still closed and can never be picked up by an open mic.
        if !target { feedback.play(.unmute) }
        let t2 = DispatchTime.now().uptimeNanoseconds

        Log.write("apply -> \(target ? "MUTE" : "UNMUTE") (\(command.label))")
        let applied = audio.setMuted(target)
        sync.tell(target, command)
        let t3 = DispatchTime.now().uptimeNanoseconds
        if !applied { Log.write("⚠︎ no device accepted the \(target ? "mute" : "unmute")", level: .error, console: "no device accepted a mute change") }

        if target { feedback.play(applied ? .mute : .error) }
        if !applied && !target { feedback.play(.error) }
        let t4 = DispatchTime.now().uptimeNanoseconds

        render()
        let t5 = DispatchTime.now().uptimeNanoseconds
        Timing.log(target: target, marks: [t0, t1, t2, t3, t4, t5])
        // Late enough for the deferred devices and Teams' own reaction to have landed.
        audio.logSnapshot("after \(target ? "mute" : "unmute")", after: 0.5)
    }

    /// A device came back live and could not be closed. Worse than never muting: the
    /// icon says you cannot be heard. The error tone says otherwise, and the alert says
    /// what to do about it, since only the user can pull the headset or leave the call.
    private func warnMuteLost() {
        feedback.play(.error)
        render()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Microphone may be live"
        alert.informativeText = """
            An input device lost its mute and SimpleMuteMac could not close it again. \
            Mute in Teams directly, or disconnect the device, until this is resolved.
            """
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    // MARK: - Following the meeting apps

    /// Something opened a microphone, which is what a call starting looks like from
    /// here. The meeting apps are watched from now until nothing has captured for a moment.
    private func captureStarted() {
        // The moment a working shortcut matters most, and the icon is just appearing.
        checkTriggers("capture started")
        releaseToken += 1   // a call starting settles nothing that was owed to the last one
        captureChangedAt = ProcessInfo.processInfo.systemUptime
        guard !sync.inCall else { return }
        callBegan = ProcessInfo.processInfo.systemUptime
        sync.callStarted()
    }

    /// A web meeting on a site that lets go of the microphone while muted (Scaler) is going
    /// on. Nothing may be capturing, yet the call is not over: ending it would clear the
    /// mute and hide the icon in the middle of a class.
    private var callHeld: Bool { Settings.syncs(.meet) && meet.holdsCall }
    private var wasHeld = false

    /// Such a meeting started or ended. Joining one muted opens no microphone, so the call
    /// starts here, from the tab's own state; leaving it ends the call once nothing captures.
    /// Only a real change acts: rescheduling an end already counting down would take a
    /// newer `clearToken` and clear a mute the user made after that call.
    private func callHoldChanged() {
        let held = callHeld
        guard held != wasHeld else { return }
        wasHeld = held
        if held {
            // An end already counting down is called off.
            releaseToken += 1
            if !sync.inCall {
                Log.write("call started by a web meeting, with the microphone idle")
                callBegan = ProcessInfo.processInfo.systemUptime
                sync.callStarted()
            }
        } else if sync.inCall, !audio.isInputActive {
            scheduleCallEnd()
        }
        render()
    }

    /// Moves the microphone to where Teams is, which is the side other participants see.
    ///
    /// Teams used to be believed once per call, when it started, and pushed at
    /// everywhere else, so a mute changed inside Teams left the two apart for the rest
    /// of the call — and the half the user watches during a call is Teams. The log has
    /// it plainly: twice inside two seconds something took the mute off the microphone
    /// in use, the app put it straight back both times, and ten seconds later the
    /// shortcut found Teams had been showing "live" all along.
    ///
    /// Whatever Teams sets lasts for the call: Teams' own mute ends when the call does
    /// and a HAL mute does not, so the mute is cleared once the microphone goes idle.
    ///
    /// Whether to follow at all — not a stale reading, not after the call, not under a
    /// held key, not an unmute while another meeting app is in a meeting — is the
    /// `SyncCoordinator`'s to decide; this only carries it out.
    private func follow(_ teamsMuted: Bool, _ reason: String, answersUser: Bool) {
        Timing.note("\(reason), following it")
        // The first seconds of a call are Teams deciding how it starts, followed quietly
        // as they always were. After that it is someone acting inside Teams, and the
        // microphone moving sounds the way the shortcut would make it sound. Nor quietly
        // when it takes back an unmute they just heard: they would talk to nobody.
        let audible = answersUser || ProcessInfo.processInfo.systemUptime - callBegan > 3
        if audible && !teamsMuted { feedback.play(.unmute) }
        // Teams is already where it says it is, so it is not told anything back.
        let applied = audio.setMuted(teamsMuted)
        if teamsMuted && !applied { feedback.play(.error) } else if audible && teamsMuted { feedback.play(.mute) }
        render()
        audio.logSnapshot("after following the meeting app", after: 0.5)
    }

    /// A microphone in use lost the mute we put on it, and the mute is already back on.
    ///
    /// Most often that was Teams: it writes its own mute into the device, so unmuting
    /// inside Teams takes ours off, and putting it back without asking left Teams
    /// showing you live over a dead microphone — the report this whole section answers.
    /// So Teams is asked. Live means that was you, and the microphone follows. Muted
    /// means Teams agrees with the mute that went back, which is what a driver resetting
    /// as a call opens looks like. No answer — no Teams, no Accessibility, another app
    /// entirely — keeps the mute, because the app says muted, but says so out loud.
    ///
    /// The mute goes back before the question is asked, so the microphone is never open
    /// while the answer is on its way. Unmuting inside Teams costs a quarter of a second
    /// of speech for it.
    ///
    /// A call that is still joining gets longer to answer. Teams writes the device as it
    /// joins, which makes that the commonest moment of all for this, and its toolbar is
    /// often not on screen yet — five seconds after capture began, in one log. Asked too
    /// early, every such call would play the tone for a mute Teams agrees with.
    private func reopenedWhileMuted() {
        // Two statements, not a ternary: two array literals either side of `?:` took the
        // type checker over twelve minutes.
        var delays: [TimeInterval] = [0.25, 0.5, 1.0]
        if ProcessInfo.processInfo.systemUptime - callBegan < 10 { delays += [1.5, 1.5, 1.5, 2.0] }
        sync.ask(.reopenedWhileMuted, after: delays)
    }

    /// Whatever opened the microphone was most likely the user, unmuting somewhere this
    /// app cannot read, and they are still not being heard. The mute tone says so.
    private func noticeMuteKept() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastNotice > 5 else { return }
        lastNotice = now
        Timing.note("the mute was kept, telling the user")
        feedback.play(.mute)
    }

    /// A microphone in use went quiet while the app says live: muted from inside Teams,
    /// which writes that into the device as well, or left muted by something else on
    /// the device a call has just moved to. Teams says which.
    private func silencedWhileLive() {
        sync.askAboutSilence()
    }

    private func openSilenced() {
        let now = ProcessInfo.processInfo.systemUptime
        recentOpens = recentOpens.filter { now - $0 < 30 }
        guard recentOpens.count < 3 else {
            if !gaveUpOpening { Timing.note("something keeps muting the microphone in use, leaving it be") }
            gaveUpOpening = true
            return
        }
        gaveUpOpening = false
        guard !audio.openCapturingDevices().isEmpty else { return }
        recentOpens.append(now)
        render()
        audio.logSnapshot("after opening a microphone muted from outside", after: 0.5)
    }

    /// Teams ignored the button however often it was pressed — an organiser's hard mute
    /// does exactly that. The microphone did what was asked and Teams shows otherwise,
    /// and only the user can say which of the two they meant.
    private func meetingAppWouldNotFollow(_ app: MeetingApp, _ target: Bool) {
        Timing.note("\(app.displayName) would not \(target ? "mute" : "unmute"), it no longer matches the microphone")
        feedback.play(.error)
    }

    // MARK: - Browser bridge

    /// Registers the browser hosts, and tells the user once if a retired browser's host had to
    /// go: the extension there stops reaching the app, and its own popup cannot say why.
    private func registerBrowserHosts() {
        let retired = NativeHostInstaller.install()
        guard !retired.isEmpty else { return }
        // Started from the run loop, not the main queue: a modal session inside a main-queue
        // block holds back every other main-queue block, browser messages included, until
        // it is dismissed.
        RunLoop.main.perform(inModes: [.default]) {
            let alert = NSAlert()
            alert.messageText = "\(retired.joined(separator: " and ")) is no longer supported"
            alert.informativeText = """
                SimpleMuteMac no longer keeps web meetings' Mute button in step in \(retired.joined(separator: " or ")), \
                which is no longer actively developed, and has removed its connection there. Muting your \
                microphone still works in every app. To keep web meetings in step, use the extension in \
                Microsoft Edge, Google Chrome or Brave.
                """
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// Opens the way in for the browser extension, and registers it with each browser while
    /// Google Meet sync is on. The socket stays open either way, so turning sync back on
    /// needs no restart; with sync off no browser can start the relay to reach it.
    private func startBrowserBridge() {
        if Settings.syncs(.meet) {
            registerBrowserHosts()
            BrowserExtensionFiles.refresh()
        } else {
            NativeHostInstaller.uninstall()
        }
        // A browser opened for the first time after SimpleMuteMac started has no profile folder
        // at launch, so no host: an extension from its store could not connect until the
        // next launch. Registered again when one starts, and once more when it has had time
        // to create its folder.
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard NativeHostInstaller.isBrowser(app?.bundleIdentifier), Settings.syncs(.meet) else { return }
            self?.registerBrowserHosts()
            DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
                if Settings.syncs(.meet) { self?.registerBrowserHosts() }
            }
        }
        bridge.onMessage = { [weak self] id, browser, copy, message in
            self?.meet.received(message, from: id, browser: browser, copy: copy)
        }
        bridge.onClose = { [weak self] id in self?.meet.closed(id) }
        meet.onConnectionsChange = { [weak self] in
            self?.windows.model.refresh()
            self?.render()
        }
        meet.onHoldChange = { [weak self] in self?.callHoldChanged() }
        bridge.start()
    }

    /// Ends the call once nothing has captured for a moment: Teams stops being watched,
    /// and the mute is cleared, whoever set it.
    ///
    /// A mute never outlives the microphone session. The icon is hidden while nothing
    /// is listening, so a mute kept past the call would be invisible, and the next app
    /// to open the microphone would hear silence nobody on screen could explain.
    /// Clearing it lets that app start from its own setting — Teams' "join muted", for
    /// one — which the Teams sync then follows.
    private func scheduleCallEnd() {
        idleAt = ProcessInfo.processInfo.systemUptime
        captureChangedAt = idleAt
        releaseToken += 1
        armCallEnd(token: releaseToken, clear: clearToken, after: Self.idleGrace)
    }

    /// Capture stopping is not proof a meeting ended. Teams stops one device and starts
    /// another when it switches, and for a moment in between nothing is capturing at
    /// all; ending the call on that would open the microphone mid-call.
    private func armCallEnd(token: Int, clear: Int, after delay: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, token == self.releaseToken else { return }
            // Asked again when the web meeting ends (`callHoldChanged`).
            guard !self.callHeld else { return Log.write("microphone idle, but a web meeting holds the call") }
            // The HAL is asked again: capture resuming may still be queued behind this.
            switch self.audio.recheckInputActivity() {
            case true?:
                return
            case nil:
                // Unmuting is only safe on a confirmed idle. Keep the mute and look
                // again, less often each time; nothing else needs to wait for it.
                Log.write("⚠︎ could not confirm the microphone is idle, keeping the mute", level: .error, console: "could not confirm the microphone is idle, keeping the mute")
                self.endCallWatch()
                return self.armCallEnd(token: token, clear: clear, after: min(delay * 2, 60))
            case false?:
                break
            }
            self.endCallWatch()
            if self.hold.isHolding {
                let now = ProcessInfo.processInfo.systemUptime
                // Pressed after the call ended: the user is steering the microphone right
                // now. Let the press finish, then decide.
                if now - (self.hold.held(at: now) ?? 0) >= self.idleAt {
                    return self.armCallEnd(token: token, clear: clear, after: Self.idleGrace)
                }
                // Held since the call: its release must not put that call's state back.
                self.cancelHold()
            }
            // The user muted after the call ended, which is theirs to keep. The session
            // is still over.
            guard clear == self.clearToken else {
                self.audio.closeSession()
                self.render()
                return
            }
            if self.audio.isMuted {
                Timing.note("microphone idle, clearing the mute")
                // Nothing is listening, so there is no tone: nobody can be heard either way.
                if !self.audio.setMuted(false) { Log.write("⚠︎ could not clear the mute after the call", level: .error, console: "could not clear the mute after a call") }
            }
            // Clearing restores each device to how it was before this app muted it, so a
            // device muted beforehand stays muted. The icon stays up to say so.
            let stillSilent = self.audio.closeSession()
            if !stillSilent.isEmpty { Log.write("still silent after the call: \(stillSilent)") }
            self.render()
            self.audio.logSnapshot("after call ended", after: 0.5)
        }
    }

    /// Stops reading Teams for a call that has ended, or that cannot be confirmed to be
    /// going on.
    private func endCallWatch() {
        sync.callEnded()
    }

    /// The icon says a device the last call used is still muted, and the user asked to
    /// unmute. Only clearing every device, as the escape hatch does, reaches a mute
    /// this app did not make.
    private func clearLeftoverMute() {
        Log.write("clearing a mute left on a device after the call")
        cancelHold()
        audio.forceUnmuteEverything()
        if sync.inCall { sync.tell(false, .tap(.leftoverClear)) }
        // Read back: a device that refused stays on the icon, and the tone says so.
        feedback.play(audio.hasLeftoverMute ? .error : .unmute)
        render()
    }

    // MARK: - Hold watchdog

    /// Runs only while the key is down, which is why the app can carry a timer at all
    /// without giving up its idle cost.
    ///
    /// It exists because `kEventHotKeyReleased` is not a promise: releasing the
    /// modifiers before the key swallows it, and a hold whose release never arrives
    /// would leave the microphone in the borrowed state — the exact accident that
    /// hold-to-talk is supposed to make impossible. Watching the modifiers is the
    /// tighter of the two nets, since nobody is still holding ⌃⌥⌘M with Control up, and
    /// the ceiling in `HoldGesture` catches what it cannot see: a shortcut bound to a
    /// bare function key has no modifiers to watch.
    private func startHoldWatchdog() {
        stopHoldWatchdog()
        // Common modes, so the watchdog and the ceiling keep running while a menu is open.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.checkHold()
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func stopHoldWatchdog() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func checkHold() {
        guard hold.isHolding else { return stopHoldWatchdog() }

        if holdOwner == .singleKey {
            if let key = Settings.singleKey, !SingleKeyMonitor.isDown(key) {
                Timing.note("hold: single key up without a release event")
                endHold()
                return
            }
        } else {
            let required = shortcut.menuModifierMask
            let down = NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if !required.isEmpty, !down.isSuperset(of: required) {
                Timing.note("hold: modifiers up without a release event")
                endHold()
                return
            }
        }

        if let outcome = hold.expired(at: ProcessInfo.processInfo.systemUptime) {
            Timing.note("hold: hit the \(Int(HoldGesture.maxHold))s ceiling")
            stopHoldWatchdog()
            let source = holdSource
            dropHoldOwner()
            settle(outcome, source: source)
        }
    }

    /// Gives up on a press macOS is never going to report the end of, and returns the
    /// microphone to where it was.
    private func endHold() {
        let source = holdSource
        dropHoldOwner()
        // A single-key press still waiting on the hold threshold has no owner yet, but
        // must not go on to start a hold after sleep, a lock or a rebinding.
        singleKeyMonitor?.reset(silently: true)
        singleKeyPress = nil
        guard let outcome = hold.abandon() else { return }
        stopHoldWatchdog()
        settle(outcome, source: source)
    }


    /// Sleep, a locked screen and a switched session all take the keyboard away without
    /// a release event. None of them may leave the microphone borrowed.
    private func observeSessionInterruptions() {
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification,
                     NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Log.write("session: \(name.rawValue)")
                self?.endHold()
            }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                              queue: .main) { [weak self] _ in
            // Devices come back from sleep renegotiated, and not always wearing the mute
            // they went to sleep with.
            Log.write("session: woke")
            self?.audio.logSnapshot("wake", after: 2, full: true)
            self?.applyVerboseLogging()
            self?.windows.model.refresh()
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in self?.endHold() }
    }

    // MARK: - Presentation

    private var indicatorState: MuteIndicatorState {
        let muted = audio.isMuted || audio.hasLeftoverMute
        // The meeting apps in a meeting, and whether each was last seen showing the same
        // mute as the microphone.
        let meeting = sync.coordinator.inMeeting
        return MuteIndicatorState(
            // A muted class that let go of the microphone is still a call; live with nothing
            // recording yet is not "Mic live".
            isMicActive: audio.isInputActive || (callHeld && sync.inCall && muted), isMuted: muted,
            activePlatformName: meeting.isEmpty ? nil : meeting.map(sessionName).joined(separator: ", "),
            isSynced: !meeting.isEmpty && meeting.allSatisfy { sync.coordinator.seen[$0] == muted },
            unconfirmedInputs: audio.isMuted && audio.isInputActive ? audio.unconfirmedInputs : [],
            triggerBadge: triggerAlert.badge, updateBadge: updater.badge)
    }

    private func render() {
        let state = indicatorState
        for presenter in presenters { presenter.update(state) }
        // Whether each meeting app agrees with the microphone changes with the microphone.
        windows.model.refresh()
    }

    /// What the menu calls a meeting app's session: for web meetings, the site's name.
    private func sessionName(_ app: MeetingApp) -> String {
        app == .meet ? (meet.currentSite ?? "web") : app.displayName
    }

    /// One line on the meeting apps: which is in a meeting, which are synced, or what
    /// is missing.
    private var meetingStatusText: String {
        guard AX.isTrusted else { return "Meeting sync: needs Accessibility" }
        let status = sync.status
        let meeting = status.filter { $0.enabled && $0.inMeeting && $0.keptInStep }
        if !meeting.isEmpty {
            let names = meeting.map { sessionName($0.app) }.joined(separator: " and ")
            let noun = meeting.allSatisfy { $0.app.sessionNoun == "call" } ? "call" : "meeting"
            if let off = meeting.first(where: { $0.agrees == false }) {
                return "In a \(names) \(noun) · \(sessionName(off.app)) shows "
                    + (off.shows == true ? "muted" : "live")
            }
            return "In a \(names) \(noun)" + (meeting.allSatisfy { $0.agrees == true } ? " · in sync" : "")
        }
        let on = status.filter(\.enabled).map(\.app.displayName)
        return on.isEmpty ? "Meeting sync: off" : "Meeting sync: \(on.joined(separator: ", "))"
    }

    // MARK: - Menu

    private func populate(_ menu: NSMenu) {
        let status = NSMenuItem(title: indicatorState.summary, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)

        let teams = NSMenuItem(title: meetingStatusText, action: nil, keyEquivalent: "")
        teams.isEnabled = false
        menu.addItem(teams)
        let problems = triggerHealth.problems
        triggerProblemsShown = triggerAlert.current
        if !problems.isEmpty {
            menu.addItem(.separator())
            for problem in problems {
                let line = NSMenuItem(title: "⚠︎ " + problem, action: nil, keyEquivalent: "")
                line.isEnabled = false
                menu.addItem(line)
            }
            let fix = NSMenuItem(title: "Fix in Settings…", action: #selector(openTriggerSettings), keyEquivalent: "")
            fix.target = self
            menu.addItem(fix)
        }
        updateShown = nil
        if case .ready(let version) = updater.phase {
            updateShown = version
            menu.addItem(.separator())
            // Installing quits for a moment, which would give the call your microphone back
            // and lift a mute.
            let waiting = audio.isInputActive ? "install after the call"
                : (audio.isMuted || audio.hasLeftoverMute) ? "unmute to install" : nil
            let install = NSMenuItem(title: waiting.map { "Update \(version) ready · \($0)" }
                                         ?? "Update Available: \(version) — Install and Relaunch…",
                                     action: waiting == nil ? #selector(installUpdate) : nil, keyEquivalent: "")
            install.target = self
            install.isEnabled = waiting == nil
            menu.addItem(install)
        }
        menu.addItem(.separator())

        let toggle = NSMenuItem(title: indicatorState.isMuted ? "Unmute" : "Mute",
                                action: #selector(toggleMute), keyEquivalent: "")
        toggle.target = self
        toggle.keyEquivalent = shortcut.menuKeyEquivalent
        toggle.keyEquivalentModifierMask = shortcut.menuModifierMask
        menu.addItem(toggle)
        if let key = Settings.singleKey, singleKeyMonitor?.isRunning == true {
            let alternative = NSMenuItem(title: "   or tap \(key.displayName)", action: nil, keyEquivalent: "")
            alternative.isEnabled = false
            menu.addItem(alternative)
        }

        menu.addItem(.separator())

        let sound = NSMenuItem(title: "Sound", action: nil, keyEquivalent: "")
        let soundMenu = NSMenu()
        let off = NSMenuItem(title: "Off", action: #selector(disableSound), keyEquivalent: "")
        off.target = self
        off.state = Settings.soundEnabled ? .off : .on
        soundMenu.addItem(off)
        soundMenu.addItem(.separator())
        for pack in Feedback.Pack.allCases {
            let item = NSMenuItem(title: pack.title, action: #selector(changeSoundPack(_:)),
                                  keyEquivalent: "")
            item.target = self
            item.representedObject = pack.rawValue
            item.state = (Settings.soundEnabled && Settings.soundPack == pack) ? .on : .off
            item.toolTip = pack.detail
            soundMenu.addItem(item)
        }
        sound.submenu = soundMenu
        soundMenu.delegate = self
        menu.addItem(sound)

        let launch = NSMenuItem(title: "Launch at Login",
                                action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launch.target = self
        launch.state = LaunchAtLogin.isEnabled ? .on : .off
        menu.addItem(launch)

        // Only worth a menu entry while it is missing; once granted there is nothing
        // to decide.
        if !AX.isTrusted {
            let grant = NSMenuItem(title: "⚠︎ Grant Accessibility Access…",
                                   action: #selector(openPermissions), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
        }

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromMenu),
                                  keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let about = NSMenuItem(title: "About SimpleMuteMac",
                               action: #selector(showAbout), keyEquivalent: "")
        about.target = self
        menu.addItem(about)

        menu.addItem(NSMenuItem(title: "Quit SimpleMuteMac",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    // MARK: - Menu actions

    /// The escape hatch, called from the settings panel. Unlike Unmute this does not
    /// consult a baseline, because the case it exists for is the one where the baseline
    /// is the thing that is wrong.
    private func forceUnmute() {
        cancelHold()
        audio.forceUnmuteEverything()
        sync.tell(false, .tap(.forceUnmute))
        render()
    }

    private func setHoldToTalk(_ enabled: Bool) {
        Settings.holdToTalk = enabled
        // Switching it off mid-press leaves a hold nothing will ever end.
        if !enabled, holdOwner == .shortcut { endHold() }
    }

    private func setRecordingShortcut(_ recording: Bool) {
        recordingShortcut = recording
        singleKeyMonitor?.suspended = recording
    }

    private func setSingleKeyHold(_ enabled: Bool) {
        Settings.singleKeyHold = enabled
        // Ends a single-key hold in flight the normal way.
        singleKeyMonitor?.holdToTalk = enabled
    }

    private func setSingleKey(_ key: SingleKey?) {
        // Said before macOS asks, and in plain terms: the system prompt does not say why
        // a mute button wants to see the keyboard.
        if let key, !SingleKeyMonitor.hasPermission, !explainInputMonitoring(for: key) { return }
        Settings.singleKey = key
        Log.write("single key set to \(key?.displayName ?? "none")")
        configureSingleKey(ask: key != nil)
        checkTriggers("single key changed")
    }

    private func explainInputMonitoring(for key: SingleKey) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Allow Input Monitoring to use \(key.displayName)"
        alert.informativeText = """
            To tell \(key.displayName) tapped on its own from the same key used with \
            another key or a click, SimpleMuteMac has to see key presses and clicks in \
            every app. It only checks whether something else was pressed while the key \
            was down. It does not read, store or log what you type, and blocks nothing. \
            Choose None at any time to stop.

            macOS asks next. \(shortcutRegistered
                ? "The shortcut keeps working either way."
                : "Note that the shortcut is not working right now: another app uses it. Choose a different one in Settings.")
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func setShortcut(_ new: Shortcut) -> Bool {
        // Rebinding unregisters the key a hold may still be down on, so its release
        // would never arrive.
        endHold()
        leftoverPress = nil
        guard HotKeyManager.shared.register(new) else {
            shortcutRegistered = HotKeyManager.shared.register(shortcut)
            checkTriggers("shortcut change failed")
            let alert = NSAlert()
            alert.messageText = "Shortcut unavailable"
            alert.informativeText = "\(new.displayString) is already claimed by macOS or another app. "
                + (shortcutRegistered
                   ? "The previous shortcut is still active."
                   : "The previous shortcut could not be restored either. Choose another one.")
            alert.runModal()
            return false
        }
        shortcutRegistered = true
        shortcut = new
        Settings.shortcut = new
        Log.write("shortcut set to \(new.displayString)")
        checkTriggers("shortcut changed")
        return true
    }

    private var settingsActions: SettingsModel.Actions {
        SettingsModel.Actions(
            setShortcut: { [weak self] new in self?.setShortcut(new) ?? false },
            setRecording: { [weak self] recording in self?.setRecordingShortcut(recording) },
            setSingleKey: { [weak self] key in self?.setSingleKey(key) },
            setHoldToTalk: { [weak self] enabled in self?.setHoldToTalk(enabled) },
            setSingleKeyHold: { [weak self] enabled in self?.setSingleKeyHold(enabled) },
            setSound: { [weak self] pack in self?.setSound(pack) },
            previewSound: { [weak self] pack in self?.previewSound(pack) },
            forceUnmute: { [weak self] in self?.forceUnmute() },
            showLog: { [weak self] in self?.showLog() },
            setVerboseLogging: { [weak self] on in self?.setVerboseLogging(on) },
            report: { [weak self] window, done in self?.reportProblem(window, done: done) },
            requestAccessibility: { [weak self] in self?.requestAccessibility() },
            setSync: { [weak self] app, on in
                Settings.setSyncs(app, on)
                self?.sync.setEnabled(app, on)
                if app == .meet { self?.callHoldChanged() }
                if app.isBrowser {
                    if on {
                        self?.registerBrowserHosts()
                        BrowserExtensionFiles.refresh()
                    } else {
                        NativeHostInstaller.uninstall()
                        self?.bridge.closeAll()
                    }
                }
            },
            installExtension: { [weak self] in
                // A browser first opened after SimpleMuteMac started has no host yet.
                if Settings.syncs(.meet) { self?.registerBrowserHosts() }
                BrowserExtensionFiles.reveal()
            },
            showWelcome: { [weak self] in self?.showWelcome() },
            showWhatsNew: { [weak self] in self?.showWhatsNew($0) },
            openSettings: { [weak self] in self?.openSettings() },
            checkForUpdates: { [weak self] in self?.updater.check(manual: true) },
            installUpdate: { [weak self] in self?.installUpdate() },
            setAutoCheckUpdates: { [weak self] on in
                Settings.autoCheckUpdates = on
                self?.updater.schedule()
            },
            status: { [weak self] in
                guard let self else {
                    return SettingsModel.Status(shortcut: .standard, shortcutRegistered: true,
                                                singleKeyStatus: .off, meetingApps: [])
                }
                return SettingsModel.Status(shortcut: self.shortcut,
                                            shortcutRegistered: self.shortcutRegistered,
                                            singleKeyStatus: self.singleKeyStatus,
                                            meetingApps: self.sync.status,
                                            browsers: self.meet.connectedBrowsers,
                                            outdatedBrowsers: self.meet.outdatedBrowsers,
                                            doubledBrowsers: self.meet.doubledBrowsers,
                                            update: self.updater.phase,
                                            updated: self.updated,
                                            microphoneInUse: self.audio.isInputActive,
                                            muted: self.audio.isMuted || self.audio.hasLeftoverMute)
            })
    }

    /// Settings, on `pane` if given; otherwise an open window keeps its pane and a new
    /// one opens where attention is needed, or where the user left it.
    private func openSettings(pane: SettingsPane? = nil) {
        // Rebinding unregisters the key that is being held, so its release is gone.
        endHold()
        configureSingleKey()
        windows.showSettings(pane: pane)
    }

    private func showWelcome() {
        // A first run: nothing is new to someone who has not used it yet.
        if !Settings.welcomeSeen { Settings.whatsNewSeen = AppInfo.version }
        endHold()
        configureSingleKey()
        windows.showWelcome()
    }

    /// Opens What's New if this version, or one skipped on the way to it, has notes not
    /// shown yet. False when something else should open.
    private func openWhatsNew(atLogin: Bool = false, lostPermission: Bool = false) -> Bool {
        // The first version with notes, on a copy already in use. Kept even if the notes
        // have to wait, as only this launch knows which version the update came from.
        if Settings.welcomeSeen, Settings.whatsNewSeen == nil {
            Settings.whatsNewSeen = updated?.from ?? WhatsNew.lastVersionWithout
        }
        guard let notes = AppInfo.whatsNew else { return false }
        // The update may have come from Homebrew or a download, with no `updated` to say a
        // permission was lost: Settings knows what is missing now.
        windows.model.refresh()
        let needsAttention = lostPermission || !windows.model.needingAttention.isEmpty
        switch notes.opening(seen: Settings.whatsNewSeen, current: AppInfo.version, launchedAtLogin: atLogin,
                             welcomeSeen: Settings.welcomeSeen, needsAttention: needsAttention) {
        case .none:
            return false
        case .settle:
            Settings.whatsNewSeen = AppInfo.version
            return false
        case .show(let points):
            windows.showWhatsNew(points, version: AppInfo.version, from: updated?.from)
            Settings.whatsNewSeen = AppInfo.version
            return true
        }
    }

    /// From Settings › About.
    private func showWhatsNew(_ release: WhatsNew.Release) {
        windows.showWhatsNew(release.points, version: release.version)
        if !TestHook.isActive, AppInfo.whatsNew?.settles(release, seen: Settings.whatsNewSeen, current: AppInfo.version) == true {
            Settings.whatsNewSeen = AppInfo.version
        }
    }

    /// For a reopen or a second launch: whichever window is open; otherwise the
    /// welcome if it has not been seen (the app may have started at login, silently),
    /// then What's New if it is still owed, else Settings.
    private func showFront() {
        // A copy under the end-to-end harness never puts a window in front of you.
        guard !TestHook.isActive else { return }
        if windows.isWelcomeOpen
            || WelcomeGate.shouldShowOnReopen(windowOpen: windows.hasOpenWindow,
                                              welcomeSeen: Settings.welcomeSeen) {
            showWelcome()
        } else if windows.bringWhatsNewForward() || (!windows.hasOpenWindow && openWhatsNew()) {
            // Shown.
        } else {
            openSettings()
        }
    }

    @objc private func openSettingsFromMenu() { openSettings() }

    @objc private func openPermissions() { openSettings(pane: .permissions) }

    /// From the menu or Settings. Says why when it cannot go ahead.
    @objc private func installUpdate() {
        updater.install { problem in
            guard let problem else { return }
            let alert = NSAlert()
            alert.messageText = "The update was not installed"
            alert.informativeText = problem
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// Takes a fresh reading first, so the file shows the state as it is now and not
    /// only as it was at the last keypress.
    private func showLog() {
        audio.logSnapshot("log opened", full: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            Log.flush()
            NSWorkspace.shared.activateFileViewerSelecting([Log.current])
        }
    }

    // MARK: - Logging and reports

    private func setVerboseLogging(_ on: Bool) {
        Settings.verboseLoggingUntil = on ? Date().addingTimeInterval(Settings.verboseLoggingSpan) : nil
        Log.write("logging: verbose " + (on ? "on for \(Int(Settings.verboseLoggingSpan / 3600)) hours" : "off"))
        applyVerboseLogging()
        if on { audio.logSnapshot("verbose logging on", full: true) }
    }

    /// Verbose logging as Settings has it, and its switching itself off when its time is up.
    /// Again on wake: a timer does not run while the Mac sleeps.
    private func applyVerboseLogging() {
        let until = Settings.verboseLoggingUntil
        Log.setVerbose(until != nil)
        verboseExpiry?.invalidate()
        verboseExpiry = nil
        guard let until else { return }
        verboseExpiry = Timer.scheduledTimer(withTimeInterval: max(1, until.timeIntervalSinceNow + 1),
                                             repeats: false) { [weak self] _ in
            Log.write("logging: verbose switched itself off")
            self?.applyVerboseLogging()
            self?.windows.model.refresh()
        }
    }

    /// A fresh reading of every device, into the log and the summary, then the zip of
    /// the span asked for, once that reading is in the log. The span is fixed at the click.
    /// The reading is waited for 5 s at most: a device that does not answer is likely the
    /// problem being reported, and must not keep the rest of the evidence from being saved.
    private func reportProblem(_ window: DiagnosticsWindow, done: @escaping (Result<Diagnostics.Report, Error>) -> Void) {
        let start = window.start(now: Date())
        Log.write("diagnostics: exporting \(window.rawValue)")
        let summary = diagnosticsSummary()
        var sent = false
        let export = { (reading: SnapshotFormat.Reading?) in
            guard !sent else { return }
            sent = true
            if reading == nil { Log.write("diagnostics: no device reading within 5 s, saving without it") }
            Diagnostics.export(window: window, start: start, summary: summary, reading: reading) { result in
                switch result {
                case .success(let report): Log.write("diagnostics: saved \(report.zip.lastPathComponent)")
                case .failure(let error):
                    Log.write("diagnostics: \(error.localizedDescription)", level: .error, console: "diagnostics could not be saved")
                }
                done(result)
            }
        }
        audio.logSnapshot("diagnostics", full: true) { export($0) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { export(nil) }
    }

    /// What the app and this Mac are set up as, for the top of a report. Nothing here
    /// reads a device: that is the export's own reading.
    private func diagnosticsSummary() -> String {
        var model = [CChar](repeating: 0, count: 64)
        var length = model.count
        let mac = sysctlbyname("hw.model", &model, &length, nil, 0) == 0 ? String(cString: model) : "unknown"
        let onOff = { (on: Bool) in on ? "on" : "off" }
        // Where it runs from, not the path, which can name folders of yours.
        let bundle = Bundle.main.bundlePath
        let location = bundle.hasPrefix("/Applications/") ? "/Applications"
            : bundle.hasPrefix(FileManager.default.homeDirectoryForCurrentUser.path + "/") ? "a folder in your home folder"
            : "elsewhere"
        var lines = [
            "SimpleMuteMac \(AppInfo.versionString), run from \(location)",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString), \(mac)",
            "",
            "Shortcut: \(shortcut.displayString)\(shortcutRegistered ? "" : " (could not be registered)")",
            "Single key: \(Settings.singleKey?.rawValue ?? "none") (\(singleKeyStatus)), "
                + "hold to talk: \(onOff(Settings.holdToTalk)), single key hold: \(onOff(Settings.singleKeyHold))",
            "Sound: \(Settings.soundEnabled ? Settings.soundPack.rawValue : "off")",
            "Launch at login: \(onOff(LaunchAtLogin.isEnabled))",
            "Check for updates automatically: \(onOff(Settings.autoCheckUpdates))",
            "Verbose logging: \(onOff(Settings.verboseLoggingUntil != nil))",
            "",
            "Accessibility: \(AX.isTrusted ? "allowed" : "not allowed")",
            "Input Monitoring: \(SingleKeyMonitor.hasPermission ? "allowed" : "not allowed")",
            "",
            // Nothing that reads a device here (a leftover mute does): the export's own reading has it.
            "App muted: \(audio.isMuted), microphone in use: \(audio.isInputActive)",
            "Meeting apps:",
        ]
        for app in sync.status {
            lines.append("  \(app.app.rawValue): sync \(onOff(app.enabled)), running \(app.running), "
                         + "in meeting \(app.inMeeting), shows muted \(app.shows.map { String($0) } ?? "unknown"), "
                         + "kept in step \(app.keptInStep)")
        }
        lines.append("Browsers connected: " + (meet.connectedBrowsers.isEmpty ? "none" : meet.connectedBrowsers.joined(separator: ", "))
                     + (meet.outdatedBrowsers.isEmpty ? "" : "; outdated extension: " + meet.outdatedBrowsers.joined(separator: ", ")))
        return lines.joined(separator: "\n") + "\n"
    }

    @objc private func disableSound() {
        setSound(nil)
    }

    /// nil switches the sound off. A pack is played as it is chosen: picking a sound you
    /// cannot hear first is a guess.
    private func setSound(_ pack: Feedback.Pack?) {
        guard let pack else {
            Settings.soundEnabled = false
            windows.model.refresh()
            return
        }
        Settings.soundEnabled = true
        Settings.soundPack = pack
        feedback.play(.unmute, pack: pack)
        windows.model.refresh()
    }

    /// Both tones of a pack, mute then unmute.
    private func previewSound(_ pack: Feedback.Pack) {
        stopPreview()
        feedback.play(.mute, pack: pack)
        previewTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.feedback.play(.unmute, pack: pack)
            self?.previewTimer = nil
        }
    }

    /// Plays the pack as it is chosen — picking a sound you cannot hear first is a
    /// guess, and the whole point is that you recognise it later without looking.
    @objc private func changeSoundPack(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let pack = Feedback.Pack(rawValue: raw) else { return }
        setSound(pack)
    }

    @objc private func showAbout() {
        openSettings(pane: .about)
    }

    // MARK: - Sound preview

    private func startPreview(for pack: Feedback.Pack) {
        stopPreview()
        // Play the first tone immediately
        previewToneIsUnmute = false
        feedback.play(.mute, pack: pack)

        // Then alternate mute/unmute every 1.2 seconds
        previewTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.previewToneIsUnmute.toggle()
            self.feedback.play(self.previewToneIsUnmute ? .unmute : .mute, pack: pack)
        }
    }

    private func stopPreview() {
        previewTimer?.invalidate()
        previewTimer = nil
    }

    @objc private func toggleLaunchAtLogin() {
        if let message = LaunchAtLogin.set(!LaunchAtLogin.isEnabled) {
            let alert = NSAlert()
            alert.messageText = "Could not update login item"
            alert.informativeText = message
            alert.runModal()
        }
        windows.model.refresh()
    }

    /// Accessibility granted in System Settings during a call: the watcher that
    /// capture starting could not install is started now, rather than at the next call.
    private func accessibilityMayHaveChanged() {
        let trusted = AX.isTrusted
        defer { wasTrusted = trusted }
        guard trusted, !wasTrusted else { return }
        Log.write("accessibility: granted")
        sync.accessibilityGranted()
    }

    /// Asked for only when the user chooses Teams sync, in the welcome or in
    /// Permissions. Always through the system call with its prompt: besides the prompt,
    /// which macOS only shows once, that call is what puts the app in the Accessibility
    /// list, and it has to go back in after an entry left by an older build was
    /// removed. From the second time on, the list itself is opened as well.
    private func requestAccessibility() {
        guard !AX.isTrusted else { return }
        let askedBefore = Settings.hasAskedForAccessibility
        Settings.hasAskedForAccessibility = true
        Log.write("accessibility: requested by the user (asked before: \(askedBefore))")
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if AXIsProcessTrustedWithOptions(options as CFDictionary) { return }
        if askedBefore { NSWorkspace.shared.open(AppInfo.accessibilitySettings) }
    }
}

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        // Only rebuild the main status item menu, not submenus
        if menu == menuBar.menu {
            menuBar.keepShown = true
            checkTriggers("menu opened")
            // Zero input gain has no listener, so the icon is brought up to date here too.
            render()
            menu.removeAllItems()
            populate(menu)
        }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        // Only handle sound submenu highlights
        guard menu != menuBar.menu else {
            // Main menu: stop any running preview when moving away from Sound submenu
            stopPreview()
            return
        }

        // This is a submenu — check if the highlighted item is a sound pack
        if let raw = item?.representedObject as? String,
           let pack = Feedback.Pack(rawValue: raw) {
            startPreview(for: pack)
        } else {
            stopPreview()
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        stopPreview()
        // Seen: the badge goes, though the menu lines stay while the problem does. Not on
        // open, which would hide an idle icon from under its own menu.
        guard menu == menuBar.menu else { return }
        triggerAlert.acknowledge(triggerProblemsShown)
        updater.menuSeen(updateShown)
        updateShown = nil
        render()
        menuBar.keepShown = false
    }
}

#if E2E
extension AppDelegate {
    /// What the end-to-end harness asks for. Presses go through the same handlers as the
    /// real keys and menu, so only the key events themselves are left out.
    func e2e(_ command: [String: Any]) -> [String: Any] {
        switch command["do"] as? String {
        case "state":
            return e2eState()
        case "shortcut":
            shortcutPressed()
            shortcutReleased()
        case "menu":
            toggleMute()
        case "breakTrigger":
            // Really broken, not just reported: the key no longer works afterwards.
            if command["what"] as? String == "shortcut" {
                HotKeyManager.shared.unregister()
                shortcutRegistered = false
            } else {
                singleKeyMonitor?.disableForTesting()
            }
            checkTriggers("e2e")
        case "repairTriggers":
            shortcutRegistered = HotKeyManager.shared.register(shortcut)
            stopSingleKey()
            configureSingleKey()
            checkTriggers("e2e")
        case "menuOpened":
            if let menu = menuBar.menu {
                menuNeedsUpdate(menu)
                menuDidClose(menu)
            }
        case "checkUpdate":
            updater.check(manual: true)
        case "installUpdate":
            // Answers at once; the harness watches the state, or the app quitting.
            lastInstallProblem = ""
            let simulation = (command["fail"] as? String).flatMap(Updater.Simulation.init(rawValue:))
            updater.install(simulating: simulation) { [weak self] problem in self?.lastInstallProblem = problem ?? "" }
        case "delayFollow":
            sync.e2eFollowDelay = command["seconds"] as? Double
        case "holdReads":
            sync.holdReads(of: command["app"] as? String ?? "")
        case "standInFront":
            StandIns.front = command["name"] as? String
        case "setHoldToTalk":
            Settings.e2eHoldToTalk = command["on"] as? Bool
        case "setVerbose":
            setVerboseLogging(command["on"] as? Bool ?? false)
        case "log":
            // The harness writes a line as the app would, for the export to find.
            Log.write(command["message"] as? String ?? "")
        case "pruneLogs":
            Log.prune()
        case "exportDiagnostics":
            // Answers at once; the harness waits for `lastExport` to change.
            lastExport = ""
            let window = (command["window"] as? String).flatMap(DiagnosticsWindow.init(rawValue:)) ?? .lastHour
            reportProblem(window) { [weak self] result in
                switch result {
                case .success(let report): self?.lastExport = report.zip.path
                case .failure(let error): self?.lastExport = "failed: \(error.localizedDescription)"
                }
            }
        case "notify":
            guard let name = command["name"] as? String else { return ["error": "name"] }
            NSWorkspace.shared.notificationCenter.post(name: Notification.Name(name), object: nil)
        default:
            return ["error": "unknown command"]
        }
        return e2eState()
    }

    private func e2eState() -> [String: Any] {
        let state = indicatorState
        let devices: [[String: Any]] = audio.inputDevices().map { info in
            var device: [String: Any] = ["id": info.id, "uid": info.uid, "capturing": audio.isCapturing(info.id)]
            if let mute = audio.mute(of: info.id) { device["mute"] = mute }
            if let volume = audio.volume(of: info.id) { device["volume"] = volume }
            return device
        }
        return [
            "muted": audio.isMuted, "leftover": audio.hasLeftoverMute, "inputActive": audio.isInputActive,
            "visible": state.isVisible, "summary": state.summary, "synced": state.isSynced,
            "unconfirmed": state.unconfirmedInputs, "badge": state.triggerBadge,
            "triggerProblems": triggerHealth.problems,
            "platform": state.activePlatformName ?? "", "checking": sync.isChecking, "shortcutRegistered": shortcutRegistered,
            "trusted": AX.isTrusted, "devices": devices,
            "shortcut": ["keyCode": shortcut.keyCode, "modifiers": shortcut.modifiers],
            "singleKey": Settings.singleKey?.rawValue ?? "", "holdToTalk": Settings.holdToTalk,
            "pid": ProcessInfo.processInfo.processIdentifier, "wakeups": audio.wakeups,
            "version": AppInfo.version, "build": AppInfo.build, "bundle": Bundle.main.bundlePath,
            "update": updater.phase.name, "updateDetail": "\(updater.phase)", "updateBadge": updater.badge,
            "updatedFrom": updated?.from ?? "", "installProblem": lastInstallProblem,
            "logFile": Log.current.path, "lastExport": lastExport,
            "verbose": Settings.verboseLoggingUntil != nil,
        ]
    }
}
#endif
