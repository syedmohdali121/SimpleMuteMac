import Foundation

/// Tabs in a web meeting (Google Meet, Scaler, …), across every connected browser, and which
/// one is kept in step: the one that joined most recently, as for apps. Only that tab's
/// readings reach the coordinator; the others keep their own mute.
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
        var site: String?
        var releasesMic: Bool
        /// When it joined, as the browser reports it; tabs never told are ordered as they
        /// arrive, after every known time.
        let order: Double
    }

    private var sessions: [Tab: Session] = [:]

    public init() {}

    /// The tab kept in step.
    public var current: Tab? { sessions.max { $0.value.order < $1.value.order }?.key }
    public var isEmpty: Bool { sessions.isEmpty }
    public func contains(_ tab: Tab) -> Bool { sessions[tab] != nil }
    public func count(on connection: Int) -> Int { sessions.keys.filter { $0.connection == connection }.count }

    /// What the tab kept in step shows, and whether that was read rather than assumed.
    public var currentState: (muted: Bool, confirmed: Bool)? {
        current.flatMap { sessions[$0] }.map { ($0.muted, $0.confirmed) }
    }

    /// The site of the tab kept in step, if it said.
    public var currentSite: String? { current.flatMap { sessions[$0]?.site } }

    /// A tab is in a meeting on a site that lets go of the microphone while muted: the call
    /// goes on whether or not anything is capturing.
    public var holdsCall: Bool { sessions.values.contains(where: \.releasesMic) }

    private var nextOrder: Double { (sessions.values.map(\.order).max() ?? 0) + 1 }

    public mutating func state(_ tab: Tab, muted: Bool, cause: BridgeProtocol.Cause, confirmed: Bool,
                               joined: Double? = nil, site: String? = nil, releasesMic: Bool = false) -> [Event] {
        let before = current
        guard var session = sessions[tab] else {
            // A tab never heard from is a tab that joined, whatever it says caused it. It is
            // kept in step only if it joined after the one that is.
            sessions[tab] = Session(muted: muted, confirmed: confirmed, site: site, releasesMic: releasesMic,
                                    order: joined ?? nextOrder)
            return current == before ? [] : firstReading()
        }
        let changed = session.muted != muted
        session.muted = muted
        session.confirmed = confirmed
        session.site = site
        session.releasesMic = releasesMic
        sessions[tab] = session
        guard current == tab else { return [] }
        switch cause {
        case .inApp:
            return changed ? [.seen(muted: muted), .changed(muted: muted, first: false)] : [.seen(muted: muted)]
        case .first:
            return [.seen(muted: muted), .changed(muted: muted, first: true)]
        case .command, .seen:
            return [.seen(muted: muted)]
        }
    }

    /// A browser's tabs, all at once, after it connected: the tab to keep in step is chosen
    /// before anything is reported, so an older tab never moves the microphone on the way.
    public mutating func restore(_ connection: Int, _ tabs: [BridgeProtocol.TabState]) -> [Event] {
        let before = current
        let beforeState = currentState
        sessions = sessions.filter { $0.key.connection != connection }
        var order = nextOrder
        for state in tabs {
            sessions[Tab(connection: connection, tab: state.tab)] =
                Session(muted: state.muted, confirmed: state.confirmed, site: state.site,
                        releasesMic: state.releasesMic, order: state.joined ?? order)
            order += 1
        }
        if current == nil { return before == nil ? [] : [.seen(muted: nil)] }
        if current == before, currentState?.muted == beforeState?.muted { return [] }
        return firstReading()
    }

    /// The tab left its meeting or closed.
    public mutating func remove(_ tab: Tab) -> [Event] {
        let wasCurrent = current == tab
        guard sessions.removeValue(forKey: tab) != nil, wasCurrent else { return [] }
        return firstReading()
    }

    /// A browser's connection ended: every tab it reported is gone.
    public mutating func removeConnection(_ connection: Int) -> [Event] {
        let wasCurrent = current?.connection == connection
        sessions = sessions.filter { $0.key.connection != connection }
        return wasCurrent ? firstReading() : []
    }

    /// The tab kept in step changed: the new one is reported from its own state, as a first
    /// reading, or no tab is in a meeting.
    private func firstReading() -> [Event] {
        guard let next = current.flatMap({ sessions[$0] }) else { return [.seen(muted: nil)] }
        return [.seen(muted: next.muted), .changed(muted: next.muted, first: true)]
    }
}
