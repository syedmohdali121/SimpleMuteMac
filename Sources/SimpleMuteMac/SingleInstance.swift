import AppKit

/// Keeps one copy running. A second launch asks the first to show Settings and quits.
///
/// Must run before `AppDelegate` exists: building it starts the audio controller, whose
/// crash recovery would undo a mute the running copy is holding.
enum SingleInstance {
    /// Also the lock's identity for `swift run`, which has no bundle identifier but
    /// drives the same devices as the installed app.
    private static let id = Bundle.main.bundleIdentifier ?? "io.github.syedmohdali121.simplemutemac"
    private static let request = Notification.Name(id + ".showSettings")
    private static let acknowledged = Notification.Name(id + ".showSettings.ack")

    /// Held open, and locked, for as long as this copy runs. The kernel drops the lock
    /// when the process exits, however it exits.
    private static var lockFD: Int32 = -1

    private enum Lock { case acquired, held, unavailable(String) }

    /// Returns when this copy should run. Exits the process when another copy owns the
    /// devices, or when ownership cannot be established at all.
    ///
    /// The lock decides, not the list of running apps: two copies starting together
    /// would each find the other there and both quit.
    static func claimOrHandOff() {
        guard let path = lockPath() else { fail("no Application Support folder") }
        switch acquire(path) {
        case .acquired: return
        case .unavailable(let reason): fail(reason)
        case .held: break
        }
        // The running copy may still be starting and not listening yet, so the request
        // is repeated until it answers. A copy that is quitting still holds the lock
        // for a moment; once it lets go, this one takes over instead.
        let token = UUID().uuidString
        final class Flag: @unchecked Sendable { var value = false }
        let answered = Flag()
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: acknowledged, object: token, queue: nil) { _ in
            answered.value = true
        }
        let deadline = Date().addingTimeInterval(10)
        while !answered.value && Date() < deadline {
            center.postNotificationName(request, object: token, userInfo: nil, deliverImmediately: true)
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            guard !answered.value else { break }
            switch acquire(path) {
            case .acquired:
                center.removeObserver(observer)
                return
            case .unavailable(let reason):
                center.removeObserver(observer)
                fail(reason)
            case .held:
                continue
            }
        }
        center.removeObserver(observer)
        exit(0)
    }

    /// Runs `handler` for each Settings request from another copy, and confirms it.
    static func observe(_ handler: @escaping () -> Void) {
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: request, object: nil, queue: .main) { note in
            handler()
            center.postNotificationName(acknowledged, object: note.object as? String,
                                        userInfo: nil, deliverImmediately: true)
        }
    }

    private static func lockPath() -> String? {
        guard let support = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first else { return nil }
        let directory = support.appendingPathComponent(id, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("instance.lock").path
    }

    private static func acquire(_ path: String) -> Lock {
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return .unavailable("cannot open \(path): \(String(cString: strerror(errno)))") }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(fd)
            return error == EWOULDBLOCK ? .held
                : .unavailable("cannot lock \(path): \(String(cString: strerror(error)))")
        }
        lockFD = fd
        return .acquired
    }

    /// Two copies writing the same devices undo each other's mutes, so without a lock
    /// the app does not start.
    private static func fail(_ reason: String) -> Never {
        Log.write("⚠︎ single instance: \(reason), not starting", level: .error, console: "another copy is running, not starting")
        Log.flush()
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "SimpleMuteMac could not start"
        alert.informativeText = """
            It could not make sure it is the only copy running (\(reason)). \
            Two copies would fight over the microphone, so it has quit.
            """
        _ = NSApplication.shared
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        exit(1)
    }
}
