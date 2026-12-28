#if E2E
import Foundation

/// The end-to-end harness's stand-ins for Teams and Zoom (`Tests/E2E/StandIn`): launched with
/// `SIMPLEMUTE_STANDINS=1`, the app looks for them and never for the real ones.
enum StandIns {
    private static let isOn = TestHook.isActive && ProcessInfo.processInfo.environment["SIMPLEMUTE_STANDINS"] == "1"
    private static let ids = ["com.microsoft.teams2": "io.github.syedmohdali121.simplemutemac.standin.teams",
                              "us.zoom.xos": "io.github.syedmohdali121.simplemutemac.standin.zoom"]
    private static let lock = NSLock()
    private static var inFront: String?

    /// The one to take as in front, "teams" or "zoom". None ever is, so as not to be in your
    /// way. Set on the main thread, read on any.
    static var front: String? {
        get { lock.withLock { inFront } }
        set { lock.withLock { inFront = newValue } }
    }

    /// nil when `bundleIDs` is not stood in for.
    static func replacing(_ bundleIDs: [String]) -> (ids: [String], isFront: Bool)? {
        let standIns = isOn ? bundleIDs.compactMap { ids[$0] } : []
        guard !standIns.isEmpty else { return nil }
        let front = front
        return (standIns, standIns.contains { $0.split(separator: ".").last.map(String.init) == front })
    }
}
#endif
