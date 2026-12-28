import AppKit
import Combine
import SwiftUI
import SimpleMuteCore

/// Owns the Settings, welcome and What's New windows, and the app's Dock presence while any
/// is open. Settings and the welcome one at a time: opening one closes the other, so two
/// shortcut recorders can never run together. What's New has none, so it can sit over Settings.
final class WindowCoordinator: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var whatsNewWindow: NSWindow?
    private var paneObserver: AnyCancellable?

    init(actions: SettingsModel.Actions) {
        model = SettingsModel(actions: actions)
        super.init()
    }

    var isWelcomeOpen: Bool { welcomeWindow != nil }
    var isWhatsNewOpen: Bool { whatsNewWindow != nil }

    private static let settingsWidth: CGFloat = 700

    // MARK: - Settings

    /// Brings Settings forward, on `pane` if one is given. A window already open keeps
    /// its pane unless one is asked for, rather than being rebuilt.
    func showSettings(pane: SettingsPane? = nil) {
        model.refresh()
        if let window = settingsWindow {
            if let pane { model.pane = pane }
            bringForward(window)
            return
        }
        model.pane = pane ?? model.initialPane
        // As System Settings: no visible title bar, the sidebar runs up under the
        // traffic lights, the pane names itself in large type, and the width is fixed:
        // only the height can change.
        let window = makeWindow(title: model.pane.title,
                                size: NSSize(width: Self.settingsWidth, height: 560),
                                style: [.fullSizeContentView, .resizable],
                                autosave: "SimpleMuteMac.Settings",
                                content: SettingsView(model: model)) { window in
            window.contentMinSize = NSSize(width: Self.settingsWidth, height: 440)
            window.contentMaxSize = NSSize(width: Self.settingsWidth, height: .greatestFiniteMagnitude)
            // No full screen and no zoom, as System Settings: the green button is greyed out.
            window.collectionBehavior.insert(.fullScreenNone)
            window.standardWindowButton(.zoomButton)?.isEnabled = false
        }
        // A frame saved by an earlier, wider build, or for a display no longer there.
        var frame = window.frame
        let content = window.contentRect(forFrameRect: frame)
        if content.width != Self.settingsWidth {
            frame.size.width += Self.settingsWidth - content.width
        }
        window.setFrame(window.constrainFrameRect(frame, to: window.screen ?? NSScreen.main),
                        display: false)
        paneObserver = model.$pane.sink { [weak window] pane in
            window?.title = pane.title
            Settings.lastSettingsPane = pane.rawValue
        }
        settingsWindow = window
        present(window, replacing: welcomeWindow)
    }

    // MARK: - Welcome

    func showWelcome() {
        Settings.welcomeSeen = true
        model.refresh()
        if let window = welcomeWindow {
            bringForward(window)
            return
        }
        // The heading inside says what the title bar would.
        let window = makeWindow(title: "Welcome to SimpleMuteMac",
                                size: NSSize(width: 520, height: 560),
                                style: [.fullSizeContentView],
                                autosave: nil,
                                content: WelcomeView(model: model, done: { [weak self] in
                                    self?.welcomeWindow?.performClose(nil)
                                }))
        welcomeWindow = window
        present(window, replacing: settingsWindow)
    }

    // MARK: - What's New

    /// `from` is the version updated from, when it opens by itself after an update.
    func showWhatsNew(_ points: [WhatsNew.Point], version: String, from: String? = nil) {
        if bringWhatsNewForward() { return }
        let view = WhatsNewView(points: points, version: version, from: from,
                                seeAll: { [weak self] in self?.model.open(AppInfo.changelog) },
                                done: { [weak self] in self?.whatsNewWindow?.performClose(nil) })
        // As tall as its cards need, up to a point; past that they scroll.
        let width: CGFloat = 520
        let ideal = NSHostingController(rootView: view.frame(width: width).fixedSize(horizontal: false, vertical: true))
            .view.fittingSize.height
        let window = makeWindow(title: "What’s New in SimpleMuteMac",
                                size: NSSize(width: width, height: min(max(ideal, 260), 620)),
                                style: [.fullSizeContentView],
                                autosave: nil,
                                content: view)
        whatsNewWindow = window
        present(window, replacing: nil)
    }

    /// False when it is not open.
    @discardableResult
    func bringWhatsNewForward() -> Bool {
        guard let window = whatsNewWindow else { return false }
        bringForward(window)
        return true
    }

    // MARK: - Windows

    var hasOpenWindow: Bool { settingsWindow != nil || welcomeWindow != nil || whatsNewWindow != nil }

    /// Built with its final style and limits before a saved frame is applied: AppKit
    /// only restores the size of a window that is already resizable.
    private func makeWindow<Content: View>(title: String, size: NSSize,
                                           style: NSWindow.StyleMask, autosave: String?,
                                           content: Content,
                                           configure: (NSWindow) -> Void = { _ in }) -> NSWindow {
        let hosting = NSHostingController(rootView: content)
        // The window is sized by the user, not by the content's ideal size.
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: NSWindow.StyleMask([.titled, .closable, .miniaturizable]).union(style),
                              backing: .buffered, defer: false)
        window.contentViewController = hosting
        window.setContentSize(size)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        configure(window)
        if let autosave {
            if !window.setFrameUsingName(autosave) { window.center() }
            window.setFrameAutosaveName(autosave)
        } else {
            window.center()
        }
        return window
    }

    /// Shows `window`, then closes `other`. In that order, so the Dock icon does not
    /// disappear and come back in between.
    private func present(_ window: NSWindow, replacing other: NSWindow?) {
        // In the Dock and ⌘Tab only while a window is open, so one behind other apps
        // can be found again.
        let wasInDock = NSApp.activationPolicy() == .regular
        // Which app was in front when the window was asked for, so a switch the user
        // makes before the deferred activation runs is respected.
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        // Activated once the policy change has landed: activating in the same turn is
        // not recorded as recent use, which left the app at the end of ⌘Tab.
        DispatchQueue.main.async { [weak self, weak window] in
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let us = ProcessInfo.processInfo.processIdentifier
            guard front == frontBefore || front == us else { return }
            self?.activate(showing: window, joiningDock: !wasInDock)
        }
        other?.performClose(nil)
        // performClose does nothing to a window with no close button showing.
        if let other, other.isVisible { other.close() }
    }

    /// Makes this the most recently used app in ⌘Tab.
    ///
    /// Reopening the app from Spotlight, Finder or `open` activates it while it is still
    /// a menu bar app, before Settings is asked for. Becoming a Dock app afterwards does
    /// not count as a new activation, and activating again while already active does
    /// nothing, so ⌘Tab kept it last. Handing activation to the Dock for a moment and
    /// taking it back is recorded like any other switch; it takes a few milliseconds.
    ///
    /// Only ever completed for the window still being shown, and dropped if the user
    /// switches to another app meanwhile: it must never pull them back.
    private func activate(showing window: NSWindow?, joiningDock: Bool) {
        guard let window, isCurrent(window) else { return }
        guard joiningDock, NSApp.isActive,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }
        // Every activation is recorded in the order macOS reports it. Activation is
        // only taken back if the Dock is still the last app activated once its own
        // report has been handled, so a switch the user makes straight after is kept.
        let center = NSWorkspace.shared.notificationCenter
        var token: NSObjectProtocol?
        var lastActivated: pid_t?
        let cancel = {
            if let pending = token { center.removeObserver(pending) }
            token = nil
        }
        token = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                   object: nil, queue: .main) { [weak self, weak window] note in
            guard token != nil,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            lastActivated = app.processIdentifier
            guard app.processIdentifier == dock.processIdentifier else {
                // Any other app but this one is the user's choice, and is left in front.
                if app.processIdentifier != ProcessInfo.processInfo.processIdentifier { cancel() }
                return
            }
            DispatchQueue.main.async {
                guard token != nil, lastActivated == dock.processIdentifier,
                      let window, self?.isCurrent(window) == true else { return }
                cancel()
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            }
        }
        // Not left waiting if the Dock never takes it; the window is in front already.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { cancel() }
        if !dock.activate() { cancel() }
    }

    private func isCurrent(_ window: NSWindow) -> Bool {
        (window === settingsWindow || window === welcomeWindow || window === whatsNewWindow) && window.isVisible
    }

    private func bringForward(_ window: NSWindow) {
        if window.isMiniaturized { window.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// Settings keeps its width, as System Settings does; only the height follows a drag.
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        guard sender === settingsWindow else { return frameSize }
        return NSSize(width: sender.frame.width, height: frameSize.height)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        model.refresh()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        // Dropping the hosting view ends any recording through the field's onDisappear;
        // the single key is resumed here too, in case that never comes.
        window.contentViewController = nil
        // What's New closing over Settings leaves a recording there alone.
        if window !== whatsNewWindow { model.setRecording(false) }
        window.delegate = nil
        if window === settingsWindow {
            settingsWindow = nil
            paneObserver = nil
        }
        if window === welcomeWindow { welcomeWindow = nil }
        if window === whatsNewWindow { whatsNewWindow = nil }
        if !hasOpenWindow {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
