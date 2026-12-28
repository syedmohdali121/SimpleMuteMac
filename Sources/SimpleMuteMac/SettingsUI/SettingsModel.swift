import AppKit
import Combine
import SimpleMuteCore

/// What the Settings and welcome windows show, and the way back into the running app.
///
/// Everything is read from the app rather than kept here, so a change made from the
/// menu, from System Settings or by macOS itself shows up on the next `refresh()`.
final class SettingsModel: ObservableObject {

    /// What the windows may do to the running app. Each one is the same code path the
    /// menu uses, so Settings cannot drift from it.
    struct Actions {
        /// Applies a recorded shortcut; false when it could not be registered.
        var setShortcut: (Shortcut) -> Bool
        /// Recording a shortcut: the single key is part of it, not a mute.
        var setRecording: (Bool) -> Void
        var setSingleKey: (SingleKey?) -> Void
        var setHoldToTalk: (Bool) -> Void
        var setSingleKeyHold: (Bool) -> Void
        /// nil switches the sound off.
        var setSound: (Feedback.Pack?) -> Void
        var previewSound: (Feedback.Pack) -> Void
        var forceUnmute: () -> Void
        var showLog: () -> Void
        var setVerboseLogging: (Bool) -> Void
        /// Saves the diagnostics zip for a span of time.
        var report: (DiagnosticsWindow, @escaping (Result<Diagnostics.Report, Error>) -> Void) -> Void
        var requestAccessibility: () -> Void
        var setSync: (MeetingApp, Bool) -> Void
        /// Puts the browser extension where "Load unpacked" can find it, and shows it.
        var installExtension: () -> Void
        var showWelcome: () -> Void
        var showWhatsNew: (WhatsNew.Release) -> Void
        var openSettings: () -> Void
        var checkForUpdates: () -> Void
        var installUpdate: () -> Void
        /// Starts or stops the daily check.
        var setAutoCheckUpdates: (Bool) -> Void
        var status: () -> Status
    }

    struct Status {
        var shortcut: Shortcut
        var shortcutRegistered: Bool
        var singleKeyStatus: SingleKeyStatus
        var meetingApps: [SyncController.AppStatus]
        /// Browsers whose extension is connected, each with its copy ("Microsoft Edge (Edge
        /// Add-ons)"); those running an older copy of it; and those with more than one copy connected.
        var browsers: [String] = []
        var outdatedBrowsers: [String] = []
        var doubledBrowsers: [String] = []
        var update: Updater.Phase = .idle
        /// This launch is an update the last run installed.
        var updated: Updater.Updated?
        var microphoneInUse = false
        /// A mute is on: installing would lift it.
        var muted = false
    }

    let actions: Actions

    @Published var pane: SettingsPane = .general
    @Published private(set) var shortcut = Shortcut.standard
    @Published private(set) var shortcutRegistered = true
    @Published private(set) var singleKey: SingleKey?
    @Published private(set) var singleKeyStatus = SingleKeyStatus.off
    @Published private(set) var holdToTalk = false
    @Published private(set) var singleKeyHold = false
    @Published private(set) var sound: Feedback.Pack?
    @Published private(set) var launchAtLogin = false
    @Published private(set) var inputMonitoringAllowed = false
    @Published private(set) var accessibilityAllowed = false
    @Published private(set) var meetingApps: [SyncController.AppStatus] = []
    @Published private(set) var browsers: [String] = []
    @Published private(set) var outdatedBrowsers: [String] = []
    @Published private(set) var doubledBrowsers: [String] = []
    @Published private(set) var update = Updater.Phase.idle
    @Published private(set) var updated: Updater.Updated?
    @Published private(set) var autoCheckUpdates = true
    @Published private(set) var microphoneInUse = false
    @Published private(set) var muted = false
    /// When verbose logging switches itself off; nil when it is off.
    @Published private(set) var verboseUntil: Date?
    @Published private(set) var reporting = false
    /// The zip just saved, until another is asked for.
    @Published private(set) var report: Diagnostics.Report?
    @Published private(set) var reportProblem: String?
    /// Briefly true after Force Unmute, so the click visibly did something.
    @Published private(set) var forceUnmuteSent = false

    init(actions: Actions) {
        self.actions = actions
        refresh()
    }

    func refresh() {
        let status = actions.status()
        set(\.shortcut, status.shortcut)
        set(\.shortcutRegistered, status.shortcutRegistered)
        set(\.singleKeyStatus, status.singleKeyStatus)
        set(\.singleKey, Settings.singleKey)
        set(\.holdToTalk, Settings.holdToTalk)
        set(\.singleKeyHold, Settings.singleKeyHold)
        set(\.sound, Settings.soundEnabled ? Settings.soundPack : nil)
        set(\.launchAtLogin, LaunchAtLogin.isEnabled)
        set(\.inputMonitoringAllowed, SingleKeyMonitor.hasPermission)
        set(\.accessibilityAllowed, AX.isTrusted)
        set(\.meetingApps, status.meetingApps)
        set(\.browsers, status.browsers)
        set(\.outdatedBrowsers, status.outdatedBrowsers)
        set(\.doubledBrowsers, status.doubledBrowsers)
        set(\.update, status.update)
        set(\.updated, status.updated)
        set(\.autoCheckUpdates, Settings.autoCheckUpdates)
        set(\.verboseUntil, Settings.verboseLoggingUntil)
        set(\.microphoneInUse, status.microphoneInUse)
        set(\.muted, status.muted)
    }

    /// Only publishes real changes, so a refresh on every activation does not redraw.
    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<SettingsModel, Value>,
                                       _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    // MARK: - Attention

    var needingAttention: [SettingsPane] {
        SettingsPane.needingAttention(shortcutRegistered: shortcutRegistered,
                                      singleKeyNeedsPermission: singleKeyStatus == .needsPermission,
                                      singleKeyUnavailable: singleKeyStatus == .unavailable)
    }

    /// The pane to open on when nothing asked for a particular one.
    var initialPane: SettingsPane {
        SettingsPane.initial(last: Settings.lastSettingsPane,
                             shortcutRegistered: shortcutRegistered,
                             singleKeyNeedsPermission: singleKeyStatus == .needsPermission,
                             singleKeyUnavailable: singleKeyStatus == .unavailable)
    }

    // MARK: - Changes

    /// False when the shortcut could not be registered; the app has said why.
    @discardableResult
    func setShortcut(_ new: Shortcut) -> Bool {
        let applied = actions.setShortcut(new)
        refresh()
        return applied
    }

    func setRecording(_ recording: Bool) { actions.setRecording(recording) }

    func setSingleKey(_ key: SingleKey?) {
        guard key != singleKey else { return }
        // Shown at once; the app may still refuse it, after asking about Input
        // Monitoring, and then the refresh puts the picker back.
        singleKey = key
        // Out of the control's own update: the app may show a modal alert first.
        DispatchQueue.main.async { [weak self] in
            self?.actions.setSingleKey(key)
            self?.refresh()
        }
    }

    func setHoldToTalk(_ enabled: Bool) {
        actions.setHoldToTalk(enabled)
        refresh()
    }

    func setSingleKeyHold(_ enabled: Bool) {
        actions.setSingleKeyHold(enabled)
        refresh()
    }

    func setSound(_ pack: Feedback.Pack?) {
        actions.setSound(pack)
        refresh()
    }

    func previewSound() {
        actions.previewSound(sound ?? Settings.soundPack)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLogin = enabled
        DispatchQueue.main.async { [weak self] in
            if let message = LaunchAtLogin.set(enabled) {
                let alert = NSAlert()
                alert.messageText = "Could not update login item"
                alert.informativeText = message
                alert.runModal()
            }
            self?.refresh()
        }
    }

    func forceUnmute() {
        actions.forceUnmute()
        forceUnmuteSent = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.forceUnmuteSent = false
        }
    }

    func showLog() { actions.showLog() }

    func setVerboseLogging(_ on: Bool) {
        actions.setVerboseLogging(on)
        refresh()
    }

    func report(_ window: DiagnosticsWindow) {
        guard !reporting else { return }
        reporting = true
        report = nil
        reportProblem = nil
        actions.report(window) { [weak self] result in
            self?.reporting = false
            switch result {
            case .success(let report): self?.report = report
            case .failure(let error): self?.reportProblem = error.localizedDescription
            }
        }
    }

    func showReport() {
        guard let report else { return }
        NSWorkspace.shared.activateFileViewerSelecting([report.zip])
    }

    /// A new issue, saying which zip to attach if there is one.
    func openIssue() { NSWorkspace.shared.open(Diagnostics.issue(zip: report?.zip)) }

    func setSync(_ app: MeetingApp, _ on: Bool) {
        actions.setSync(app, on)
        refresh()
    }

    func installExtension() {
        actions.installExtension()
    }

    func requestAccessibility() {
        actions.requestAccessibility()
        refresh()
    }

    func openInputMonitoringSettings() {
        NSWorkspace.shared.open(AppInfo.inputMonitoringSettings)
    }

    func open(_ url: URL) { NSWorkspace.shared.open(url) }

    /// Opens the extension's Edge Add-ons page in Microsoft Edge itself: another browser
    /// shows it but cannot install from it.
    func openEdgeAddOns() {
        openStore(BridgeEndpoint.edgeAddOns, in: ["com.microsoft.edgemac"],
                  missing: "Microsoft Edge is not installed",
                  advice: "Edge Add-ons installs only into Microsoft Edge. In Chrome or Brave, "
                      + "choose Install › Chrome Web Store instead.")
    }

    /// Opens the extension's Chrome Web Store page in Google Chrome, or in Brave without it:
    /// Safari or Firefox would show it but cannot install from it.
    func openChromeWebStore() {
        openStore(BridgeEndpoint.chromeWebStore, in: ["com.google.Chrome", "com.brave.Browser"],
                  missing: "Neither Google Chrome nor Brave is installed",
                  advice: "The Chrome Web Store installs into Chrome or Brave. In Microsoft Edge, "
                      + "choose Install › Edge Add-ons instead.")
    }

    /// Opens `copy`'s store page in the first of `browsers` that opens it, or says why it cannot.
    private func openStore(_ copy: ExtensionCopy, in browsers: [String], missing: String, advice: String) {
        guard let store = copy.store else { return }
        let installed = browsers.compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        func open(_ remaining: ArraySlice<URL>) {
            guard let browser = remaining.first else {
                let alert = NSAlert()
                alert.messageText = installed.isEmpty ? missing : "The store page could not be opened"
                alert.informativeText = advice
                alert.runModal()
                return
            }
            NSWorkspace.shared.open([store], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                guard let error else { return }
                Log.write("settings: cannot open \(store) in \(browser.lastPathComponent): \(error.localizedDescription)", level: .error)
                DispatchQueue.main.async { open(remaining.dropFirst()) }
            }
        }
        open(installed[...])
    }

    func showWelcome() { actions.showWelcome() }

    /// The notes Settings › About offers: this version's, or after a small fix the newest
    /// earlier ones.
    let whatsNew = AppInfo.whatsNew?.latest(upTo: AppInfo.version)

    func showWhatsNew(_ release: WhatsNew.Release) { actions.showWhatsNew(release) }

    func checkForUpdates() { actions.checkForUpdates() }

    func installUpdate() { actions.installUpdate() }

    func setAutoCheckUpdates(_ on: Bool) {
        actions.setAutoCheckUpdates(on)
        refresh()
    }

    func openSettings() { actions.openSettings() }
}
