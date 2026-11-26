import AppKit
import SimpleMuteCore

/// The settings panel: captures the next key combination the user presses, and carries
/// everything that is decided once and then left alone.
///
/// The menu is what you open mid-meeting to mute, so what stays in it is the mute, the
/// things you genuinely change between calls, and the way out. What lives here instead
/// is set-and-forget: the shortcut itself, whether the shortcut can be held, and the
/// escape hatch for a microphone that has gone silent with nothing in macOS to explain
/// it — worth keeping, worth being able to find, and not worth a line above Quit.
final class ShortcutRecorder: NSObject, NSWindowDelegate {

    /// What the panel is allowed to do to the running app, and what it reads back.
    struct Actions {
        var setHoldToTalk: (Bool) -> Void
        var forceUnmute: () -> Void
        var showLog: () -> Void
        var setSingleKey: (SingleKey?) -> Void
        var setSingleKeyHold: (Bool) -> Void
        /// Recording a shortcut: the single key is part of it, not a mute.
        var setRecording: (Bool) -> Void
        var status: () -> Status
    }

    struct Status {
        var shortcutRegistered: Bool
        var singleKey: SingleKey?
        var singleKeyStatus: SingleKeyStatus
        var singleKeyHold: Bool
    }

    private static var shared: ShortcutRecorder?

    /// Re-reads the status lines, for when the permission or a registration changed
    /// while Settings is open.
    static func refresh() { shared?.showStatus() }

    private var window: NSWindow?
    private var keyMonitor: Any?
    private var flagsMonitor: Any?
    /// Applies a recorded shortcut; false when it could not be registered.
    private var onShortcut: ((Shortcut) -> Bool)?
    private var actions: Actions?
    private let titleLabel = NSTextField(labelWithString: "Shortcut")
    private let promptLabel = NSTextField(labelWithString: "")
    private let hintLabel = NSTextField(labelWithString: "")
    private let changeButton = NSButton(title: "Change Shortcut…", target: nil, action: nil)
    private let registrationWarning = NSTextField(wrappingLabelWithString: "")
    private let singleKeyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let singleKeyStatusLabel = NSTextField(wrappingLabelWithString: "")
    private let holdCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let singleKeyHoldCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let singleKeyHoldHint = NSTextField(wrappingLabelWithString: "")
    private let holdChoices = NSStackView()
    private let singleKeyHint = NSTextField(wrappingLabelWithString: "")
    private var stack: NSStackView?
    private let permissionButton = NSButton(title: "Open Input Monitoring Settings…", target: nil, action: nil)
    private let forceButton = NSButton(title: "Force Unmute All Devices", target: nil, action: nil)
    private var currentShortcut: Shortcut?
    private var originalColor: NSColor = .labelColor

    static var versionString: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "dev"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (build \(build))"
    }

    static func present(current: Shortcut, holdToTalk: Bool, actions: Actions,
                        onShortcut: @escaping (Shortcut) -> Bool) {
        // Already open: bring it forward. Rebuilding it would drop the Dock icon for
        // a moment, which is what clicking that icon looked like.
        if let window = shared?.window {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        shared?.close()
        let recorder = ShortcutRecorder()
        shared = recorder
        recorder.show(current: current, holdToTalk: holdToTalk, actions: actions,
                      onShortcut: onShortcut)
    }

    private func show(current: Shortcut, holdToTalk: Bool, actions: Actions,
                      onShortcut: @escaping (Shortcut) -> Bool) {
        self.onShortcut = onShortcut
        self.actions = actions
        self.currentShortcut = current

        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 380, height: 700),
                            styleMask: [.titled, .closable],
                            backing: .buffered,
                            defer: false)
        panel.title = "SimpleMuteMac Settings"
        // An ordinary window. A panel hides itself when the app loses focus, and with
        // the menu bar icon hidden there would be nothing left to bring it back with.
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.alignment = .center

        promptLabel.font = .monospacedDigitSystemFont(ofSize: 22, weight: .medium)
        promptLabel.alignment = .center

        hintLabel.font = .systemFont(ofSize: 11)
        hintLabel.textColor = .secondaryLabelColor
        hintLabel.alignment = .center
        showCurrent()

        // Nothing is recorded until asked for: a window that listened from the moment
        // it opened turned ⌘W, pressed to close it, into the global mute shortcut.
        changeButton.target = self
        changeButton.action = #selector(startRecording)
        changeButton.bezelStyle = .rounded

        let resetButton = NSButton(title: "Reset to Default (\(Shortcut.standard.displayString))",
                                   target: self, action: #selector(resetToDefault))
        resetButton.bezelStyle = .recessed
        resetButton.controlSize = .small
        resetButton.font = .systemFont(ofSize: 11)

        let shortcutButtons = NSStackView(views: [changeButton, resetButton])
        shortcutButtons.orientation = .vertical
        shortcutButtons.spacing = 6

        registrationWarning.font = .systemFont(ofSize: 11)
        registrationWarning.textColor = .systemRed
        registrationWarning.alignment = .center
        registrationWarning.preferredMaxLayoutWidth = 320

        // A modifier key tapped alone, as well as the shortcut. Additive on purpose: if
        // Input Monitoring goes away, the shortcut above still works.
        let singleKeyTitle = NSTextField(labelWithString: "Single Key")
        singleKeyTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        singleKeyTitle.alignment = .center

        singleKeyPopup.addItem(withTitle: "None")
        singleKeyPopup.lastItem?.representedObject = nil
        for key in SingleKey.allCases {
            singleKeyPopup.addItem(withTitle: key.displayName)
            singleKeyPopup.lastItem?.representedObject = key.rawValue
        }
        singleKeyPopup.target = self
        singleKeyPopup.action = #selector(chooseSingleKey(_:))

        singleKeyHint.stringValue = (
            "Tap the key on its own to mute or unmute; it acts when the key comes back up. "
            + "Pressed with another key, a click, a drag or a scroll it stays an ordinary "
            + "modifier. Not recommended where Right ⌥ types characters (AltGr layouts), "
            + "with Sticky Keys, or if a remapper already uses the key.")
        singleKeyHint.font = .systemFont(ofSize: 11)
        singleKeyHint.textColor = .secondaryLabelColor
        singleKeyHint.alignment = .center
        singleKeyHint.preferredMaxLayoutWidth = 320

        singleKeyStatusLabel.font = .systemFont(ofSize: 11)
        singleKeyStatusLabel.alignment = .center
        singleKeyStatusLabel.preferredMaxLayoutWidth = 320


        permissionButton.target = self
        permissionButton.action = #selector(openInputMonitoring)
        permissionButton.bezelStyle = .recessed
        permissionButton.controlSize = .small
        permissionButton.font = .systemFont(ofSize: 11)

        // One feature, one section: which keys can be held to talk. The single key has
        // its own tick, off by default, because a modifier is held all the time while
        // deciding on a shortcut, and that would open a muted microphone after 0.4 s.
        let holdTitle = NSTextField(labelWithString: "Hold to Talk")
        holdTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        holdTitle.alignment = .center

        let holdHint = NSTextField(wrappingLabelWithString:
            "Tap to toggle, as usual. Hold and the microphone only changes while the key "
            + "is down: push-to-talk while muted, push-to-mute while live.")
        holdHint.font = .systemFont(ofSize: 11)
        holdHint.textColor = .secondaryLabelColor
        holdHint.alignment = .center
        holdHint.preferredMaxLayoutWidth = 320

        holdCheckbox.target = self
        holdCheckbox.action = #selector(toggleHoldToTalk(_:))
        holdCheckbox.state = holdToTalk ? .on : .off

        singleKeyHoldCheckbox.target = self
        singleKeyHoldCheckbox.action = #selector(toggleSingleKeyHold(_:))

        singleKeyHoldHint.stringValue = "Off by default: a modifier held while you decide on "
            + "a shortcut would open a muted microphone after 0.4 s."
        singleKeyHoldHint.font = .systemFont(ofSize: 11)
        singleKeyHoldHint.textColor = .secondaryLabelColor
        singleKeyHoldHint.alignment = .center
        singleKeyHoldHint.preferredMaxLayoutWidth = 320

        holdChoices.setViews([holdCheckbox, singleKeyHoldCheckbox], in: .top)
        holdChoices.orientation = .vertical
        holdChoices.alignment = .leading
        holdChoices.spacing = 6

        forceButton.target = self
        forceButton.action = #selector(forceUnmuteEverything)
        forceButton.bezelStyle = .rounded

        let forceHint = NSTextField(wrappingLabelWithString:
            "Clears the mute on every input device, whatever put it there, sets any input "
            + "level left at zero back to full, and asks Teams to unmute. For a microphone "
            + "that is silent with nothing in macOS to explain it.")
        forceHint.font = .systemFont(ofSize: 11)
        forceHint.textColor = .secondaryLabelColor
        forceHint.alignment = .center
        forceHint.preferredMaxLayoutWidth = 320

        // Written out in full here rather than left to the README, because whoever hits
        // a live microphone behind a red icon is on their own machine, mid-meeting, and
        // this panel is the one place in the app they are sure to find.
        let reportTitle = NSTextField(labelWithString: "Report a Problem")
        reportTitle.font = .systemFont(ofSize: 13, weight: .semibold)
        reportTitle.alignment = .center

        let reportHint = NSTextField(wrappingLabelWithString:
            "If you were heard while muted, or anything else went wrong, open a GitHub "
            + "issue and attach the log file below, with the time it happened. The log holds "
            + "device names and IDs, mute states, timestamps and settings, never audio or "
            + "anything you type. Look it over before posting it publicly.")
        reportHint.font = .systemFont(ofSize: 11)
        reportHint.textColor = .secondaryLabelColor
        reportHint.alignment = .center
        reportHint.preferredMaxLayoutWidth = 320

        let logPath = NSTextField(labelWithString:
            (Log.file.path as NSString).abbreviatingWithTildeInPath)
        logPath.font = .monospacedSystemFont(ofSize: 10, weight: .regular)
        logPath.textColor = .secondaryLabelColor
        logPath.alignment = .center
        logPath.isSelectable = true

        let logButton = NSButton(title: "Show Log in Finder", target: self,
                                 action: #selector(showLog))
        let issueButton = NSButton(title: "Open GitHub Issues", target: self,
                                   action: #selector(openIssues))
        for button in [logButton, issueButton] {
            button.bezelStyle = .recessed
            button.controlSize = .small
            button.font = .systemFont(ofSize: 11)
        }
        let reportButtons = NSStackView(views: [logButton, issueButton])
        reportButtons.orientation = .horizontal
        reportButtons.spacing = 8

        // The menu bar icon is gone whenever nothing is listening, so the things the
        // menu used to be the only way to reach have to be reachable from here too.
        let launchCheckbox = NSButton(checkboxWithTitle: "Launch at Login", target: self,
                                      action: #selector(toggleLaunchAtLogin(_:)))
        launchCheckbox.state = LaunchAtLogin.isEnabled ? .on : .off

        let visibilityHint = NSTextField(wrappingLabelWithString:
            "The menu bar icon only appears while an app is using the microphone. "
            + "Open SimpleMuteMac again from Spotlight to come back here.")
        visibilityHint.font = .systemFont(ofSize: 11)
        visibilityHint.textColor = .secondaryLabelColor
        visibilityHint.alignment = .center
        visibilityHint.preferredMaxLayoutWidth = 320

        let quitButton = NSButton(title: "Quit SimpleMuteMac", target: NSApp,
                                  action: #selector(NSApplication.terminate(_:)))
        quitButton.bezelStyle = .rounded

        let rules = (0..<5).map { _ in rule() }
        let stack = NSStackView(views: [titleLabel, promptLabel, hintLabel, shortcutButtons,
                                        registrationWarning,
                                        rules[0], singleKeyTitle, singleKeyPopup, singleKeyHint,
                                        singleKeyStatusLabel, permissionButton,
                                        rules[1], holdTitle, holdHint, holdChoices, singleKeyHoldHint,
                                        rules[2], forceButton, forceHint,
                                        rules[3], reportTitle, reportHint, logPath, reportButtons,
                                        rules[4], launchCheckbox, visibilityHint, quitButton])
        stack.orientation = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(8, after: shortcutButtons)
        stack.setCustomSpacing(12, after: registrationWarning)
        for rule in rules { stack.setCustomSpacing(16, after: rule) }
        stack.setCustomSpacing(8, after: singleKeyTitle)
        stack.setCustomSpacing(8, after: singleKeyPopup)
        stack.setCustomSpacing(8, after: singleKeyHint)
        stack.setCustomSpacing(6, after: singleKeyStatusLabel)
        stack.setCustomSpacing(20, after: permissionButton)
        stack.setCustomSpacing(6, after: holdTitle)
        stack.setCustomSpacing(10, after: holdHint)
        stack.setCustomSpacing(6, after: holdChoices)
        stack.setCustomSpacing(20, after: singleKeyHoldHint)
        stack.setCustomSpacing(6, after: forceButton)
        stack.setCustomSpacing(20, after: forceHint)
        stack.setCustomSpacing(6, after: reportTitle)
        stack.setCustomSpacing(6, after: reportHint)
        stack.setCustomSpacing(20, after: reportButtons)
        stack.setCustomSpacing(6, after: launchCheckbox)
        stack.setCustomSpacing(12, after: visibilityHint)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 16, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        // Scrolls when it is taller than the screen, so no setting is ever out of reach.
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        let scroll = NSScrollView(frame: panel.contentRect(forFrameRect: panel.frame))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.documentView = document
        NSLayoutConstraint.activate([
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor),
        ] + rules.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40) })
        panel.contentView = scroll
        window = panel
        self.stack = stack
        showStatus()
        panel.center()

        // In the Dock and ⌘Tab only while Settings is open, so a window behind other
        // apps can be found again.
        NSApp.setActivationPolicy(.regular)
        panel.makeKeyAndOrderFront(nil)
        // Activated once the policy change has landed: activating in the same turn is
        // not recorded as recent use, which left the app at the end of ⌘Tab.
        DispatchQueue.main.async { [weak panel] in
            NSApp.activate(ignoringOtherApps: true)
            panel?.makeKeyAndOrderFront(nil)
        }
    }

    /// The close button, ⌘W, or anything else that closes the window.
    func windowWillClose(_ notification: Notification) {
        guard window != nil else { return }
        close()
    }

    private var isRecording: Bool { keyMonitor != nil }
    /// Moves on with every start and stop, so a key captured by a recording that has
    /// since been cancelled cannot apply in a later one.
    private var recording = 0

    private func showCurrent() {
        promptLabel.textColor = .labelColor
        promptLabel.stringValue = currentShortcut?.displayString ?? ""
        hintLabel.stringValue = "Works from any app"
    }

    @objc private func startRecording() {
        guard !isRecording else { return }
        recording += 1
        titleLabel.stringValue = "Press the new shortcut"
        promptLabel.stringValue = "…"
        hintLabel.stringValue = "Esc to cancel · at least one modifier, or a function key"
        changeButton.isEnabled = false
        actions?.setRecording(true)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event)
        }
        // Live modifier preview: show which modifiers are held in real time
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlags(event)
            return event
        }
    }

    private func stopRecording() {
        recording += 1
        actions?.setRecording(false)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        keyMonitor = nil
        flagsMonitor = nil
        titleLabel.stringValue = "Shortcut"
        changeButton.isEnabled = true
        showCurrent()
    }

    /// Hands the shortcut to the app, and shows whichever one is active afterwards.
    private func apply(_ shortcut: Shortcut) {
        if onShortcut?(shortcut) == true { currentShortcut = shortcut }
        stopRecording()
        showStatus()
    }

    /// The registration warning and the single key's state, read from the app.
    private func showStatus() {
        guard let status = actions?.status() else { return }
        registrationWarning.stringValue = "\(currentShortcut?.displayString ?? "The shortcut") "
            + "could not be registered: macOS or another app already uses it. Choose another."
        registrationWarning.isHidden = status.shortcutRegistered

        let index = status.singleKey.flatMap { key in SingleKey.allCases.firstIndex(of: key) }
        singleKeyPopup.selectItem(at: index.map { $0 + 1 } ?? 0)
        switch status.singleKeyStatus {
        case .off:
            singleKeyStatusLabel.isHidden = true
            permissionButton.isHidden = true
        case .active:
            singleKeyStatusLabel.isHidden = false
            singleKeyStatusLabel.textColor = .secondaryLabelColor
            singleKeyStatusLabel.stringValue = "Input Monitoring: allowed. Tap \(status.singleKey?.displayName ?? "it") to mute."
            permissionButton.isHidden = true
        case .needsPermission:
            singleKeyStatusLabel.isHidden = false
            singleKeyStatusLabel.textColor = .systemOrange
            singleKeyStatusLabel.stringValue = "Needs Input Monitoring. In System Settings, switch "
                + "SimpleMuteMac on, or add it with + if it is not listed, then choose Quit & Reopen."
                + fallback(status)
            permissionButton.isHidden = false
        case .unavailable:
            singleKeyStatusLabel.isHidden = false
            singleKeyStatusLabel.textColor = .systemOrange
            singleKeyStatusLabel.stringValue = "Could not watch the key. Quit and reopen SimpleMuteMac."
                + fallback(status)
            permissionButton.isHidden = false
        }
        holdCheckbox.title = "Hold the shortcut (\(currentShortcut?.displayString ?? "⌃⌥⌘M"))"
        singleKeyHoldCheckbox.title = "Hold \(status.singleKey?.displayName ?? "the single key") alone"
        singleKeyHoldCheckbox.isHidden = status.singleKey == nil
        singleKeyHoldHint.isHidden = status.singleKey == nil
        singleKeyHoldCheckbox.state = status.singleKeyHold ? .on : .off
        // The gap before each separator belongs to whichever row is last on screen.
        if let stack {
            stack.setCustomSpacing(status.singleKeyStatus == .off ? 20 : 8, after: singleKeyHint)
            stack.setCustomSpacing(permissionButton.isHidden ? 20 : 6, after: singleKeyStatusLabel)
            stack.setCustomSpacing(status.singleKey == nil ? 20 : 6, after: holdChoices)
        }
        fitWindow()
    }

    /// Only promised when it is true.
    private func fallback(_ status: Status) -> String {
        status.shortcutRegistered ? " The shortcut works meanwhile." : ""
    }

    /// Sizes the window to what is showing, keeping its top edge where it is, but never
    /// taller than the screen: past that the contents scroll.
    private func fitWindow() {
        guard let window, let stack else { return }
        stack.layoutSubtreeIfNeeded()
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        var height = stack.fittingSize.height
        if let visible {
            let chrome = window.frameRect(forContentRect: .zero).height
            height = min(height, visible.height - chrome)
        }
        var frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 380, height: height))
        let old = window.frame
        frame.origin = NSPoint(x: old.minX, y: old.maxY - frame.height)
        if let visible {
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        window.setFrame(frame, display: true, animate: false)
    }

    @objc private func toggleSingleKeyHold(_ sender: NSButton) {
        actions?.setSingleKeyHold(sender.state == .on)
    }

    @objc private func chooseSingleKey(_ sender: NSPopUpButton) {
        let key = (sender.selectedItem?.representedObject as? String).flatMap(SingleKey.init(rawValue:))
        actions?.setSingleKey(key)
        showStatus()
    }

    @objc private func openInputMonitoring() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
        NSWorkspace.shared.open(url)
    }

    /// Shows modifiers in real time as they are held down, e.g. "⌃⌥…"
    private func handleFlags(_ event: NSEvent) {
        let flags = event.modifierFlags
        var parts = ""
        if flags.contains(.control) { parts += "⌃" }
        if flags.contains(.option)  { parts += "⌥" }
        if flags.contains(.shift)   { parts += "⇧" }
        if flags.contains(.command) { parts += "⌘" }
        promptLabel.textColor = .labelColor
        promptLabel.stringValue = parts.isEmpty ? "…" : "\(parts)…"
    }

    /// Returns the event to let it through, nil to swallow it.
    private func handle(_ event: NSEvent) -> NSEvent? {
        // Only keys meant for this window: an alert shown while recording keeps its
        // own Return and Esc.
        guard event.window === window else { return event }
        if event.keyCode == 53 {  // Escape
            stopRecording()
            return nil
        }
        // ⌘W and ⌘Q keep their usual meaning: binding either would take closing a
        // window or quitting away from every app.
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if mods == .command, ["w", "q"].contains(event.charactersIgnoringModifiers?.lowercased()) {
            stopRecording()
            return event
        }
        guard let shortcut = Shortcut.from(event: event) else {
            // Flash red and shake to signal the error
            flashError("Needs a modifier")
            return nil
        }
        promptLabel.textColor = .systemGreen
        promptLabel.stringValue = shortcut.displayString
        // Brief pause so the user sees what was captured before it is applied.
        let captured = recording
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self, self.isRecording, self.recording == captured else { return }
            self.apply(shortcut)
        }
        return nil
    }

    /// Shakes the prompt label and flashes it red briefly.
    private func flashError(_ message: String) {
        promptLabel.stringValue = message
        promptLabel.textColor = .systemRed

        // Shake animation
        if let layer = promptLabel.layer ?? promptLabel.superview?.layer {
            let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
            shake.timingFunction = CAMediaTimingFunction(name: .linear)
            shake.duration = 0.4
            shake.values = [0, -8, 8, -6, 6, -3, 3, 0]
            layer.add(shake, forKey: "shake")
        }

        // Restore color after a short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.promptLabel.textColor = .labelColor
            if self.isRecording { self.promptLabel.stringValue = "…" } else { self.showCurrent() }
        }
    }

    private func rule() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        return box
    }

    @objc private func toggleHoldToTalk(_ sender: NSButton) {
        actions?.setHoldToTalk(sender.state == .on)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSButton) {
        guard let message = LaunchAtLogin.set(sender.state == .on) else { return }
        sender.state = LaunchAtLogin.isEnabled ? .on : .off
        let alert = NSAlert()
        alert.messageText = "Could not update login item"
        alert.informativeText = message
        alert.runModal()
    }

    /// Says so afterwards. The whole point of the button is a microphone that is silent
    /// for no visible reason, and a click that changes nothing on screen is
    /// indistinguishable from a click that did not work.
    @objc private func forceUnmuteEverything() {
        actions?.forceUnmute()
        forceButton.title = "Unmute Sent to Every Device"
        forceButton.isEnabled = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.forceButton.title = "Force Unmute All Devices"
            self?.forceButton.isEnabled = true
        }
    }

    @objc private func showLog() {
        actions?.showLog()
    }

    @objc private func openIssues() {
        NSWorkspace.shared.open(URL(string: "https://github.com/syedmohdali121/SimpleMuteMac/issues/new")!)
    }

    @objc private func resetToDefault() {
        apply(Shortcut.standard)
    }

    private func close() {
        if isRecording { actions?.setRecording(false) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        keyMonitor = nil
        flagsMonitor = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        NSApp.setActivationPolicy(.accessory)
        actions = nil
        onShortcut = nil
        ShortcutRecorder.shared = nil
    }
}

/// Lays out top-down, so a short settings stack sits at the top of its scroll view.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
