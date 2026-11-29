import Foundation

/// Meet tabs in a meeting, across every connected browser, and which one is kept in step:
/// the one that joined most recently, as for apps. Only that tab's readings reach the
/// coordinator; the others keep their own mute.
public struct BrowserSessions: Sendable {
    public struct Tab: Hashable, Sendable {
        public let connection: Int
        public let tab: Int
        public init(connection: Int, tab: Int) {
            self.connection = connection
            self.tab = tab
        }
    }

    /// What the coordinator should hear, in order: what is seen before what changed, as the
    /// app adapters report them.
    public enum Event: Equatable, Sendable {
        /// What the tab kept in step shows, or nil once no tab is in a meeting.
        case seen(muted: Bool?)
        /// A change made inside Meet, or a first reading: of a tab that joined, of one that
        /// is kept in step again after a newer one left, or of a hidden tab whose real state
        /// turned out other than assumed.
        case changed(muted: Bool, first: Bool)
    }

    private struct Session: Sendable {
        var muted: Bool
        var confirmed: Bool
        let order: Int
    }

    private var sessions: [Tab: Session] = [:]
    private var nextOrder = 0

    public init() {}

    /// The tab kept in step.
    public var current: Tab? { sessions.max { $0.value.order < $1.value.order }?.key }
    public var isEmpty: Bool { sessions.isEmpty }
    public func contains(_ tab: Tab) -> Bool { sessions[tab] != nil }
    public var connections: Set<Int> { Set(sessions.keys.map(\.connection)) }

    /// What the tab kept in step shows, and whether that was read rather than assumed.
    public var currentState: (muted: Bool, confirmed: Bool)? {
        current.flatMap { sessions[$0] }.map { ($0.muted, $0.confirmed) }
    }

    public mutating func state(_ tab: Tab, muted: Bool, cause: BridgeProtocol.Cause, confirmed: Bool) -> [Event] {
        guard var session = sessions[tab] else {
            // A tab never heard from is a tab that joined, whatever it says caused it.
            sessions[tab] = Session(muted: muted, confirmed: confirmed, order: nextOrder)
            nextOrder += 1
            return [.seen(muted: muted), .changed(muted: muted, first: true)]
        }
        let wasCurrent = current == tab
        let changed = session.muted != muted
        session.muted = muted
        session.confirmed = confirmed
        sessions[tab] = session
        guard wasCurrent else { return [] }
        switch cause {
        case .inApp:
            return changed ? [.seen(muted: muted), .changed(muted: muted, first: false)] : [.seen(muted: muted)]
        case .first:
            return [.seen(muted: muted), .changed(muted: muted, first: true)]
        case .command:
            return [.seen(muted: muted)]
        }
    }

    /// The tab left its meeting or closed.
    public mutating func remove(_ tab: Tab) -> [Event] {
        let wasCurrent = current == tab
        guard sessions.removeValue(forKey: tab) != nil, wasCurrent else { return [] }
        return handOver()
    }

    /// A browser's connection ended: every tab it reported is gone.
    public mutating func removeConnection(_ connection: Int) -> [Event] {
        let wasCurrent = current?.connection == connection
        sessions = sessions.filter { $0.key.connection != connection }
        return wasCurrent ? handOver() : []
    }

    /// The tab kept in step is gone: the next most recent is kept in step from its own
    /// state, read as a first reading, or no tab is in a meeting.
    private func handOver() -> [Event] {
        guard let next = current.flatMap({ sessions[$0] }) else { return [.seen(muted: nil)] }
        return [.seen(muted: next.muted), .changed(muted: next.muted, first: true)]
    }
}
