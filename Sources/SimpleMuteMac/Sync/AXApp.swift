import AppKit
import ApplicationServices

/// Accessibility plumbing shared by the meeting-app adapters. Not thread-safe: each
/// adapter uses it from its own queue.
enum AX {
    /// True once the user has granted Accessibility. Never prompts.
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Title and description, the same text once, lowercased. Teams gives its button the
    /// label as both, and read twice it came out "mute mic mute mic", which no exact
    /// label matches.
    static func label(of element: AXUIElement) -> String? {
        var parts: [String] = []
        for attribute in [kAXTitleAttribute as String, kAXDescriptionAttribute as String] {
            guard let text = string(element, attribute), !text.isEmpty,
                  !parts.contains(where: { $0.caseInsensitiveCompare(text) == .orderedSame })
            else { continue }
            parts.append(text)
        }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ").lowercased()
    }

    /// Without left-to-right marks, which WhatsApp puts at the start of every label.
    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return (value as? String)?.replacingOccurrences(of: "\u{200E}", with: "")
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success
        else { return nil }
        return value as? Bool
    }

    static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success
        else { return [] }
        return (value as? [AXUIElement]) ?? []
    }

    static func windows(of app: AXUIElement) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success
        else { return nil }
        return value as? [AXUIElement]
    }
}

/// The Accessibility element of a running app, found by bundle identifier and kept
/// while the same process runs.
final class AXApp {
    let bundleIDs: [String]
    /// Called once for each new process, to switch on what it needs to be readable.
    private let prepare: (AXUIElement) -> Void
    private(set) var pid: pid_t = 0
    private var element: AXUIElement?

    init(bundleIDs: [String], prepare: @escaping (AXUIElement) -> Void = { _ in }) {
        self.bundleIDs = bundleIDs
        self.prepare = prepare
    }

    var isRunning: Bool { running != nil }

    /// Whether the app is the one in front.
    var isFrontmost: Bool {
        #if E2E
        if let standIn = StandIns.replacing(bundleIDs) { return standIn.isFront }
        #endif
        return bundleIDs.contains(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    }

    /// The first bundle identifier with a running process, in preference order. Each
    /// lookup is read once: a lazy chain looked the winner up twice, and an app quitting
    /// in between left the second lookup empty and the subscript out of range.
    private var running: NSRunningApplication? {
        #if E2E
        let bundleIDs = StandIns.replacing(self.bundleIDs)?.ids ?? self.bundleIDs
        #endif
        for id in bundleIDs {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
                return app
            }
        }
        return nil
    }

    /// The app's element, and whether it belongs to a different process than last time,
    /// in which case anything found inside the old one is gone.
    func current() -> (element: AXUIElement, isNew: Bool)? {
        guard let running else {
            element = nil
            pid = 0
            return nil
        }
        if running.processIdentifier != pid || element == nil {
            pid = running.processIdentifier
            let created = AXUIElementCreateApplication(pid)
            prepare(created)
            element = created
            return (created, true)
        }
        return element.map { ($0, false) }
    }
}
