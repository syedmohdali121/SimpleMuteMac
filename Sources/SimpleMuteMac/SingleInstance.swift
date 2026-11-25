import AppKit

/// Keeps one copy running. A second launch asks the first to show Settings and quits.
///
/// Must run before `AppDelegate` exists: building it starts the audio controller, whose
/// crash recovery would undo a mute the running copy is holding.
enum SingleInstance {
    static let showSettings = Notification.Name(
        (Bundle.main.bundleIdentifier ?? "SimpleMuteMac") + ".showSettings")

    /// True when another copy is running and has been told to show Settings.
    static func handOffToRunningCopy() -> Bool {
        // `swift run` has no bundle identifier, and nothing to compare against.
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let mine = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .filter { $0.processIdentifier != mine && !$0.isTerminated }
        guard !others.isEmpty else { return false }
        DistributedNotificationCenter.default().postNotificationName(
            showSettings, object: nil, userInfo: nil, deliverImmediately: true)
        return true
    }

    static func observe(_ handler: @escaping () -> Void) {
        DistributedNotificationCenter.default().addObserver(
            forName: showSettings, object: nil, queue: .main) { _ in handler() }
    }
}
