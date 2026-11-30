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

    /// Running, or started and waited for. nil when it is not installed or never shows a
    /// window. `enhanced`: Chromium-based apps (Teams) only build their tree when asked.
    static func open(_ bundleID: String, enhanced: Bool = false) -> AXApp? {
        var launched = false
        if NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in }
            launched = true
        }
        guard let running = wait(30, { NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first })
        else { return nil }
        let element = AXUIElementCreateApplication(running.processIdentifier)
        AXUIElementSetMessagingTimeout(element, 1.0)
        let app = AXApp(running: running, element: element, launchedHere: launched, enhanced: enhanced)
        guard waitFor(30, { !app.windows.isEmpty }) else { return nil }
        return app
    }

    /// Brought to the front: some menu items (Window › Close) only work for the key window.
    func activate() {
        running.activate()
        Thread.sleep(forTimeInterval: 0.8)
    }

    /// Closes the app's dialogs (Zoom asks "How was your experience?" after a meeting,
    /// and will not quit while it is open).
    func closeDialogs() {
        for window in windows.map(Element.init) where window.subrole == "AXDialog" {
            window.children.first { $0.subrole == "AXCloseButton" }?.press()
        }
    }

    /// Quits the app if it was started here, and says whether it is gone: asked twice, then
    /// killed. Zoom refuses to quit while its meeting is on, and a meeting left open holds
    /// the microphone for every scenario after it. An app that was already running is
    /// left alone (true).
    @discardableResult
    func quit(_ c: Context, _ name: String) -> Bool {
        guard launchedHere else { return true }
        // By its pid: `isTerminated` is only brought up to date by a run loop, which this
        // runner does not have, so it never says the app is gone.
        let pid = running.processIdentifier
        let ended = { Darwin.kill(pid, 0) != 0 && errno == ESRCH }
        for _ in 0..<2 {
            closeDialogs()
            running.terminate()
            if waitFor(10, ended) { return true }
        }
        // SIGKILL by pid: `forceTerminate()` left Zoom running, in its meeting. Its helpers
        // (caphost, CptHost) watch its pid and go with it.
        Darwin.kill(pid, SIGKILL)
        let gone = waitFor(5, ended)
        c.note("\(name) would not quit, \(gone ? "killed" : "and could not be killed either")")
        c.expect(gone, "\(name), started by the test, is still running")
        return gone
    }

    /// Leaves the meeting with `action`, up to three times, until `inMeeting` (the app's own
    /// control) is gone and the app under test no longer sees `platform`. False when it
    /// could not be left.
    func leave(_ c: Context, _ name: String, platform: String, inMeeting: () -> Bool, _ action: () -> Void) -> Bool {
        for attempt in 1...3 {
            action()
            let left = waitFor(10) { !inMeeting() && (try? Hook.state().platform.contains(platform)) != true }
            if left { return true }
            c.note("\(name): still in the meeting after leaving (attempt \(attempt))")
        }
        return false
    }

    /// The end of a scenario in a meeting: left, then quit if it was started here. A meeting
    /// that will not end is forced to with the app, if the test started it; one you had
    /// running is never forced, and fails the scenario instead.
    func endMeeting(_ c: Context, _ name: String, platform: String, inMeeting: @escaping () -> Bool, _ action: () -> Void) {
        if inMeeting(), !leave(c, name, platform: platform, inMeeting: inMeeting, action) {
            c.expect(launchedHere, "\(name)'s meeting could not be ended, and \(name) was already running: end it by hand")
        }
        quit(c, name)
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
