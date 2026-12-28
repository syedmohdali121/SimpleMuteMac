#if E2E
import Foundation

/// The end-to-end harness's stand-ins for Teams and Zoom (`Tests/E2E/StandIn`): while on, the
/// app looks for them in place of the real ones. Set on the main thread, read on any.
enum StandIns {
    private static let ids = ["com.microsoft.teams2": "io.github.syedmohdali121.simplemutemac.standin.teams",
                              "us.zoom.xos": "io.github.syedmohdali121.simplemutemac.standin.zoom"]
    private static let lock = NSLock()
    private static var on = false, front: String?

    /// `front`: the one to take as in front. None ever is, so as not to be in your way.
    static func set(on: Bool, front: String?) {
        lock.withLock { (self.on, self.front) = (on, front) }
    }

    /// nil when `bundleIDs` is not stood in for.
    static func replacing(_ bundleIDs: [String]) -> (ids: [String], isFront: Bool)? {
        lock.withLock {
            let standIns = bundleIDs.compactMap { ids[$0] }
            guard on, !standIns.isEmpty else { return nil }
            return (standIns, front.map { name in standIns.contains { $0.hasSuffix("." + name) } } ?? false)
        }
    }
}
#endif
