import AppKit

/// Keeps one copy running. A second launch asks the first to show Settings and quits.
///
/// Must run before `AppDelegate` exists: building it starts the audio controller, whose
/// crash recovery would undo a mute the running copy is holding.
enum SingleInstance {
    static let showSettings = Notification.Name(
        (Bundle.main.bundleIdentifier ?? "SimpleMuteMac") + ".showSettings")

    /// Held open, and locked, for as long as this copy runs. The kernel drops the lock
    /// when the process exits, however it exits.
    private static var lockFD: Int32 = -1

    /// True when another copy holds the lock and has been told to show Settings.
    ///
    /// The lock decides, not the list of running apps: two copies starting together
    /// would each find the other there and both quit.
    static func handOffToRunningCopy() -> Bool {
        // `swift run` has no bundle identifier, and nothing to share a lock with.
        guard let id = Bundle.main.bundleIdentifier, let path = lockPath(id) else { return false }
        if acquire(path) { return false }
        DistributedNotificationCenter.default().postNotificationName(
            showSettings, object: nil, userInfo: nil, deliverImmediately: true)
        // A copy that is quitting still holds the lock for a moment. Wait it out, so
        // launching just as it quits does not leave neither running.
        for _ in 0..<10 {
            usleep(200_000)
            if acquire(path) { return false }
        }
        return true
    }

    private static func lockPath(_ id: String) -> String? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first else { return nil }
        let directory = support.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("instance.lock").path
    }

    private static func acquire(_ path: String) -> Bool {
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        // A lock that cannot be taken at all must not stop the app from starting.
        guard fd >= 0 else { return true }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        lockFD = fd
        return true
    }

    static func observe(_ handler: @escaping () -> Void) {
        DistributedNotificationCenter.default().addObserver(
            forName: showSettings, object: nil, queue: .main) { _ in handler() }
    }
}
