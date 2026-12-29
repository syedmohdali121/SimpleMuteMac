import AppKit
import Darwin
import ApplicationServices

/// Another app's controls, found the way a screen reader finds them: by role and label or
/// identifier, never by position in the tree, which changes between versions.
struct AXApp {
    let running: NSRunningApplication
    let element: AXUIElement
    /// Started here, so it is quit here when done.
    let launchedHere: Bool
    let enhanced: Bool
    /// When the process the test started began, so a kill can check it is still that one.
    let startedAt: timeval?

    /// Real apps opened so far and still to be used: each is opened once a run, and quit after
    /// the last scenario that needs one (`quitAll`), if it was started here.
    private static var opened: [String: (name: String, app: AXApp)] = [:]

    static func quitAll(_ c: Context) {
        for (_, entry) in opened { entry.app.quit(c, entry.name) }
        opened = [:]
    }

    /// Running, or started and waited for. nil when it is not installed or never shows a
    /// window. `enhanced`: Chromium-based apps (Teams) only build their tree when asked.
    /// Counts as started here only if the process found began after it was asked for: a
    /// copy you opened at the same moment is yours.
    /// Throws `Skip` with the reason: not installed, or started without showing a window in
    /// time, in which case what was started here is quit again.
    static func open(_ c: Context, _ name: String, _ bundleID: String, enhanced: Bool = false) throws -> AXApp {
        if let app = opened[bundleID]?.app, app.isSameProcess {
            // Out of its meeting: Zoom's own window takes a moment to come back.
            guard waitFor(30, { !app.windows.isEmpty }) else { throw Skip(reason: "\(name) showed no window within 30 s") }
            return app
        }
        var asked: timeval?
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            else { throw Skip(reason: "\(name) is not installed") }
            var now = timeval()
            gettimeofday(&now, nil)
            asked = now
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
        }
        guard let running = wait(30, { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first })
        else { throw Skip(reason: "\(name) did not start within 30 s") }
        let start = processStart(running.processIdentifier)
        let launched = asked.flatMap { asked in start.map { $0.tv_sec > asked.tv_sec || ($0.tv_sec == asked.tv_sec && $0.tv_usec >= asked.tv_usec) } } ?? false
        let element = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1.0)
        let app = AXApp(running: running, element: element, launchedHere: launched, enhanced: enhanced,
                        startedAt: launched ? start : nil)
        guard waitFor(30, { !app.windows.isEmpty }) else {
            app.quit(c, name)
            throw Skip(reason: "\(name) showed no window within 30 s")
        }
        opened[bundleID] = (name, app)
        return app
    }

    private var isSameProcess: Bool {
        guard launchedHere else { return Self.processStart(running.processIdentifier) != nil }
        return Self.processStart(running.processIdentifier).map { $0.tv_sec == startedAt?.tv_sec && $0.tv_usec == startedAt?.tv_usec } ?? false
    }

    /// Brought to the front: some menu items (Window › Close) only work for the key window.
    func activate() {
        running.activate()
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// Brings a running app in front, and says whether it is. Asked through Accessibility: what
    /// `NSWorkspace` says is in front is only brought up to date by a run loop.
    static func bringForward(_ bundleID: String, within seconds: TimeInterval = 3) -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return false }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetAttributeValue(element, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        return waitFor(seconds) { value(element, kAXFrontmostAttribute) as? Bool == true }
    }

    /// Closes the app's dialogs (Zoom asks "How was your experience?" after a meeting,
    /// and will not quit while it is open).
    func closeDialogs() {
        for window in windows.map(Element.init) where window.subrole == "AXDialog" {
            window.closeButton?.press()
        }
    }

    /// For the report: each window's title and kind, and which is active.
    func describeWindows() -> String {
        windows.map(Element.init).map { "\"\($0.title)\" \($0.subrole)\($0.isMain ? ", main" : "")\($0.closeButton == nil ? ", no close button" : "")" }
            .joined(separator: "; ")
    }

    /// Quits the app if it was started here, and says whether it is gone: asked twice, then
    /// killed. Zoom refuses to quit while its meeting is on, and a meeting left open holds
    /// the microphone for every scenario after it. An app that was already running is
    /// left alone (true).
    @discardableResult
    func quit(_ c: Context, _ name: String) -> Bool {
        guard launchedHere, let startedAt else { return true }
        // By its pid and start time: `isTerminated` is only brought up to date by a run loop,
        // which this runner does not have, and a pid can be reused once its process is gone.
        let pid = running.processIdentifier
        guard pid > 0 else { return true }
        let ours = { Self.processStart(pid).map { $0.tv_sec == startedAt.tv_sec && $0.tv_usec == startedAt.tv_usec } ?? false }
        let ended = { !ours() }
        for _ in 0..<2 {
            closeDialogs()
            running.terminate()
            if waitFor(10, ended) { return true }
        }
        // SIGKILL by pid, only to the very process started here: `forceTerminate()` left
        // Zoom running, in its meeting. Its helpers (caphost, CptHost) go with it.
        guard ours() else { return true }
        Darwin.kill(pid, SIGKILL)
        let gone = waitFor(5, ended)
        c.note("\(name) would not quit, \(gone ? "killed" : "and could not be killed either")")
        c.expect(gone, "\(name), started by the test, is still running")
        return gone
    }

    /// When `pid` began, nil when there is no such process.
    static func processStart(_ pid: pid_t) -> timeval? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return timeval(tv_sec: Int(info.pbi_start_tvsec), tv_usec: Int32(info.pbi_start_tvusec))
    }

    /// Leaves the meeting with `action`, up to three times, until `inMeeting` (the app's own
    /// control) is gone and the app under test, asked and answering, no longer sees
    /// `platform`. False when it could not be left.
    func leave(_ c: Context, _ name: String, platform: String, inMeeting: () -> Bool, _ action: () -> Void) -> Bool {
        for attempt in 1...3 {
            action()
            let left = waitFor(10) { !inMeeting() && (try? Hook.state()).map { !$0.platform.contains(platform) } == true }
            if left { return true }
            c.note("\(name): still in the meeting after leaving (attempt \(attempt))")
        }
        return false
    }

    /// The end of a scenario in a meeting: left, with the app kept open for the next one. A
    /// meeting that will not end fails the scenario, and is ended with the app if the test started
    /// it; one you had running is never killed. False when the meeting could not be
    /// left, so may still be open on the service's side.
    @discardableResult
    func endMeeting(_ c: Context, _ name: String, platform: String, inMeeting: @escaping () -> Bool, _ action: () -> Void) -> Bool {
        var left = true
        if inMeeting(), !leave(c, name, platform: platform, inMeeting: inMeeting, action) {
            left = false
            c.expect(false, "\(name)'s meeting could not be ended, " + (launchedHere
                ? "and may still be open on \(name)'s side" : "and \(name) was already running: end it by hand"))
            quit(c, name)
        }
        return left
    }

    var windows: [AXUIElement] { (Self.value(element, kAXWindowsAttribute) as? [AXUIElement]) ?? [] }
    var menuBar: AXUIElement? { Self.value(element, kAXMenuBarAttribute).map { $0 as! AXUIElement } }

    /// The first element in the windows (then the menu bar) that matches, breadth first.
    func find(inMenus: Bool = false, _ match: (Element) -> Bool) -> Element? {
        // Asked again each time: a window built after the first ask has no tree otherwise.
        if enhanced {
            AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
            AXUIElementSetAttributeValue(element, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        let roots = inMenus ? [menuBar].compactMap { $0 } : windows
        var queue = roots.map(Element.init)
        var budget = 8000
        while !queue.isEmpty, budget > 0 {
            let next = queue.removeFirst()
            budget -= 1
            if match(next) { return next }
            queue.append(contentsOf: next.children)
        }
        return nil
    }

    /// Waits for a match: meeting windows take a while to build.
    func await(_ seconds: TimeInterval, inMenus: Bool = false, _ match: @escaping (Element) -> Bool) -> Element? {
        wait(seconds, every: 0.3) { find(inMenus: inMenus, match) }
    }

    struct Element {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }
        var role: String { AXApp.string(element, kAXRoleAttribute) ?? "" }
        var subrole: String { AXApp.string(element, kAXSubroleAttribute) ?? "" }
        var title: String { AXApp.string(element, kAXTitleAttribute) ?? "" }
        var label: String { AXApp.string(element, kAXDescriptionAttribute) ?? "" }
        var identifier: String { AXApp.string(element, "AXIdentifier") ?? "" }
        var children: [Element] { ((AXApp.value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map(Element.init) }
        /// Title or description: apps put the visible name in either.
        var name: String { title.isEmpty ? label : title }
        var enabled: Bool { (AXApp.value(element, kAXEnabledAttribute) as? Bool) ?? true }
        var isMain: Bool { (AXApp.value(element, kAXMainAttribute) as? Bool) ?? false }
        /// A window's.
        var closeButton: Element? { children.first { $0.subrole == "AXCloseButton" } }
        @discardableResult func press() -> Bool { AXUIElementPerformAction(element, kAXPressAction as CFString) == .success }
    }

    fileprivate static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    fileprivate static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }
}
