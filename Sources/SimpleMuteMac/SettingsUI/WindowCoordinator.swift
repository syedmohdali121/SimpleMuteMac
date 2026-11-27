import AppKit
import Combine
import SwiftUI
import SimpleMuteCore

/// Owns the Settings and welcome windows, and the app's Dock presence while either is
/// open. One of them at a time: opening one closes the other, so two shortcut
/// recorders can never run together.
final class WindowCoordinator: NSObject, NSWindowDelegate {
    let model: SettingsModel
    private var settingsWindow: NSWindow?
    private var welcomeWindow: NSWindow?
    private var paneObserver: AnyCancellable?

    init(actions: SettingsModel.Actions) {
        model = SettingsModel(actions: actions)
        super.init()
    }

    var isWelcomeOpen: Bool { welcomeWindow != nil }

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
        let window = makeWindow(title: model.pane.title,
                                size: NSSize(width: Self.settingsWidth, height: 560),
                                autosave: "SimpleMuteMac.Settings",
                                content: SettingsView(model: model))
        // As System Settings: no visible title bar, the sidebar runs up under the
        // traffic lights, and the pane names itself in large type.
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        // Also as System Settings: a fixed width, and only the height can change.
        window.styleMask.insert(.resizable)
        window.contentMinSize = NSSize(width: Self.settingsWidth, height: 440)
        window.contentMaxSize = NSSize(width: Self.settingsWidth, height: .greatestFiniteMagnitude)
        var frame = window.frame
        let content = window.contentRect(forFrameRect: frame)
        if content.width != Self.settingsWidth {
            frame.size.width += Self.settingsWidth - content.width
            window.setFrame(frame, display: false)
        }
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
        let window = makeWindow(title: "Welcome to SimpleMuteMac",
                                size: NSSize(width: 520, height: 560),
                                autosave: nil,
                                content: WelcomeView(model: model, done: { [weak self] in
                                    self?.welcomeWindow?.performClose(nil)
                                }))
        // The heading inside says it already.
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        welcomeWindow = window
        present(window, replacing: settingsWindow)
    }

    // MARK: - Windows

    /// Whichever window is open, or Settings: for a reopen or a second launch.
    func showFront() {
        if let welcomeWindow { bringForward(welcomeWindow) } else { showSettings() }
    }

    private func makeWindow<Content: View>(title: String, size: NSSize, autosave: String?,
                                           content: Content) -> NSWindow {
        let hosting = NSHostingController(rootView: content)
        // The window is sized by the user, not by the content's ideal size.
        hosting.sizingOptions = []
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.contentViewController = hosting
        window.setContentSize(size)
        window.title = title
        window.isReleasedWhenClosed = false
        window.delegate = self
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
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        // Activated once the policy change has landed: activating in the same turn is
        // not recorded as recent use, which left the app at the end of ⌘Tab.
        DispatchQueue.main.async { [weak self, weak window] in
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
    private func activate(showing window: NSWindow?, joiningDock: Bool) {
        let activate = {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        guard joiningDock, NSApp.isActive,
              let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first
        else { return activate() }
        var token: NSObjectProtocol?
        let finish = {
            guard let pending = token else { return }
            token = nil
            NotificationCenter.default.removeObserver(pending)
            activate()
        }
        token = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                       object: nil, queue: .main) { _ in finish() }
        // Never left waiting: if the Dock does not take activation, take it back anyway.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finish() }
        if !dock.activate() { finish() }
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
        model.setRecording(false)
        window.delegate = nil
        if window === settingsWindow {
            settingsWindow = nil
            paneObserver = nil
        }
        if window === welcomeWindow { welcomeWindow = nil }
        if settingsWindow == nil && welcomeWindow == nil {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
