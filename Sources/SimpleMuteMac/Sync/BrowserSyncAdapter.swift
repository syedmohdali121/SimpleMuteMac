import Foundation
import SimpleMuteCore

/// Web meetings (Google Meet, Scaler, …), through the browser extension. Commands go to the
/// tab kept in step, which applies them itself: it reads the site's button, clicks only if it
/// differs, and checks it took (see `browser-extension/lib/mute-logic.js`; the sites are in
/// `lib/sites.js`). Readings come back as messages.
///
/// Some sites let go of the microphone while muted. A tab on one of them, in its meeting,
/// holds the call (`holdsCall`): the microphone going idle is then not the call ending.
///
/// Every reading is filed under the command it follows (`BridgeProtocol.serial`), so one
/// taken before a newer command, still on its way when that command was made, is dropped
/// by the coordinator rather than undoing it.
///
/// Everything runs on the main queue, where the bridge delivers.
final class BrowserSyncAdapter: MeetingSyncAdapter {
    let app = MeetingApp.meet
    var isRunning: Bool { !browsers.isEmpty }

    var onChange: ((_ muted: Bool, _ serial: Int, _ call: Int, _ kind: MeetingChange) -> Void)?
    var onGaveUp: ((_ target: Bool) -> Void)?
    var onSeen: ((_ muted: Bool?, _ call: Int, _ serial: Int) -> Void)?
    /// The connected browsers changed.
    var onConnectionsChange: (() -> Void)?
    /// `holdsCall` changed.
    var onHoldChange: (() -> Void)?

    /// A tab is in a meeting on a site that lets go of the microphone while muted.
    var holdsCall: Bool { sessions.holdsCall }
    /// The site of the tab kept in step, for the menu; nil with no tab in a meeting.
    var currentSite: String? { sessions.current.map { _ in sessions.currentSite ?? "Google Meet" } }
    private var heldBefore = false

    /// How long a command waits for a Meet tab to join, as for apps.
    private static let requestTTL: TimeInterval = 10
    /// How long a check waits for the tab's answer: a round trip takes 30–75 ms, and the
    /// question it serves gives all its attempts about a second.
    private static let checkTimeout: TimeInterval = 0.4

    private let bridge: BrowserBridge
    private var sessions = BrowserSessions()
    /// Connected browsers that said hello with this protocol, by connection, with the copy
    /// of the extension each runs and the version it reported.
    private var browsers: [Int: (name: String, copy: String, version: String)] = [:]
    /// Connected browsers whose extension speaks another protocol, with that copy: it needs
    /// reloading.
    private var incompatible: [Int: ExtensionConnections.Connection] = [:]
    private var watching = false
    private var serial = 0
    private var call = 0
    private var reported: Bool?? = nil
    private var reportedSerial = -1
    /// A command no tab could take yet.
    private var waiting: (muted: Bool, serial: Int, made: TimeInterval)?
    /// The command sent to a tab and not yet answered, by its own request id.
    private var inFlight: (tab: BrowserSessions.Tab, request: Int, serial: Int, muted: Bool)?
    /// The tab given the latest command, answered or not. It keeps that command's target, and
    /// clicks a late click of its own back toward it, until told to let go.
    private var commanded: (tab: BrowserSessions.Tab, request: Int)?
    private var nextRequest = 1
    /// The last command sent to each tab.
    private var lastSent: [BrowserSessions.Tab: Int] = [:]
    private var checks: [Int: (tab: BrowserSessions.Tab, answer: (MeetingReading) -> Void)] = [:]
    private var nextCheck = 1

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(bridge: BrowserBridge) {
        self.bridge = bridge
    }

    private var connections: [ExtensionConnections.Connection] {
        browsers.values.map { ExtensionConnections.Connection(browser: $0.name, copy: $0.copy) }
    }

    /// The connected browsers, each with its copy of the extension: "Microsoft Edge (Edge Add-ons)".
    var connectedBrowsers: [String] { ExtensionConnections.labels(connections) }

    /// Browsers with more than one copy of the extension connected, for a note in Settings; a copy
    /// waiting to be reloaded counts too.
    var doubledBrowsers: [String] { ExtensionConnections.doubled(connections + incompatible.values) }

    /// Browsers still running an extension older than the one this app ships, labelled with
    /// the copy to reload: "Microsoft Edge (from a folder)". Only an extension built with the app
    /// (one whose version names a build) is compared.
    var outdatedBrowsers: [String] {
        let mine = "\(AppInfo.version) (\(AppInfo.build))"
        let older = browsers.values.filter { $0.version.contains("(") && $0.version != mine }
            .map { ExtensionConnections.Connection(browser: $0.name, copy: $0.copy) }
        return ExtensionConnections.labels(older + incompatible.values)
    }

    // MARK: - From the bridge

    func received(_ object: [String: Any], from connection: Int, browser: String, copy: String) {
        guard let message = BridgeProtocol.Incoming.parse(object) else {
            return Log.write("web: dropped a message from \(browser): \(object["type"] ?? "no type")")
        }
        if case .hello(let version, let ext) = message {
            // Answered either way, so an extension of another version can say so.
            send(.hello(appVersion: AppInfo.versionString), to: connection)
            guard version == BridgeProtocol.version else {
                incompatible[connection] = ExtensionConnections.Connection(browser: browser, copy: copy)
                onConnectionsChange?()
                return Log.write("web: \(browser) extension \(ext) speaks protocol \(version), "
                                 + "not \(BridgeProtocol.version); ignored until it is reloaded")
            }
            browsers[connection] = (browser, copy, ext)
            Log.write("web: \(browser) extension \(ext) (\(copy)) connected")
            onConnectionsChange?()
            return
        }
        guard browsers[connection] != nil else { return }
        switch message {
        case .hello:
            break
        case .ping:
            send(.pong, to: connection)
        case .state(let state, let cause):
            let key = BrowserSessions.Tab(connection: connection, tab: state.tab)
            let joining = !sessions.contains(key)
            guard !joining || sessions.count(on: connection) < BridgeProtocol.Incoming.maxTabs else { return }
            Log.write("web: \(browser) \(state.site ?? "Google Meet") tab \(state.tab) \(cause.rawValue) "
                      + (state.muted ? "muted" : "live") + (state.confirmed ? "" : " (assumed, tab hidden)"))
            let stamped = BridgeProtocol.serial(reported: state.serial, lastSentToTab: lastSent[key] ?? 0,
                                                current: serial)
            var events = sessionsChange {
                $0.state(key, muted: state.muted, cause: cause, confirmed: state.confirmed, joined: state.joined,
                         site: state.site, releasesMic: state.releasesMic)
            }
            // A command made before the tab joined is the user's latest word: it goes to the
            // tab, rather than the tab's first reading moving the microphone the other way.
            if joining, waitingIsCurrent { events.removeAll(where: Self.isChange) }
            handle(events, serial: stamped)
            if joining { deliverWaiting() }
            reportHold()
        case .snapshot(let tabs):
            Log.write("web: \(browser) has \(tabs.count) tab(s) in a meeting")
            var events = sessionsChange { $0.restore(connection, tabs) }
            if waitingIsCurrent { events.removeAll(where: Self.isChange) }
            handle(events, serial: serial)
            deliverWaiting()
            reportHold()
        case .left(let tab), .bye(let tab):
            let key = BrowserSessions.Tab(connection: connection, tab: tab)
            if sessions.contains(key) { Log.write("web: \(browser) tab \(tab) out of its meeting") }
            lastSent[key] = nil
            handle(sessionsChange { $0.remove(key) }, serial: serial)
            reportHold()
        case .ack(let tab, let request, let result):
            let key = BrowserSessions.Tab(connection: connection, tab: tab)
            guard let flight = inFlight, flight.tab == key, flight.request == request, result != .superseded else { return }
            inFlight = nil
            if result == .gaveUp, flight.serial == serial {
                Log.write("web: ⚠︎ tab \(tab) would not \(flight.muted ? "mute" : "unmute"), giving up", level: .error, console: "a Meet tab would not follow the mute")
                onGaveUp?(flight.muted)
            }
        case .checked(let id, let tab, let reading):
            guard let check = checks[id], check.tab.connection == connection, tab.map({ $0 == check.tab.tab }) ?? true
            else { return }
            checks[id] = nil
            check.answer(reading)
        }
    }

    func closed(_ connection: Int) {
        if incompatible.removeValue(forKey: connection) != nil { onConnectionsChange?() }
        guard browsers.removeValue(forKey: connection) != nil else { return }
        lastSent = lastSent.filter { $0.key.connection != connection }
        handle(sessionsChange { $0.removeConnection(connection) }, serial: serial)
        reportHold()
        onConnectionsChange?()
    }

    // MARK: - MeetingSyncAdapter

    /// The extension has its own rule for a click of the user's over one of ours.
    func setMuted(_ muted: Bool, serial: Int, held: Bool) {
        self.serial = max(self.serial, serial)
        waiting = (muted, serial, now)
        deliverWaiting()
    }

    func keyReleased(serial: Int) {}

    func startWatching(serial latest: Int, call: Int) {
        guard !watching else { return }
        watching = true
        serial = max(serial, latest)
        self.call = call
        reported = nil
        Log.write("web: watching (call \(call))")
        // A tab already in a meeting when the microphone opens starts from a first reading,
        // unless a command to it is on its way: what it showed before that is out of date.
        if let state = sessions.currentState {
            let commanded = inFlight != nil || waitingIsCurrent
            handle(commanded ? [.seen(muted: state.muted)]
                             : [.seen(muted: state.muted), .changed(muted: state.muted, first: true)], serial: serial)
        }
    }

    func stopWatching() {
        watching = false
        reported = nil
        waiting = nil
        letGo()
    }

    func adopt(serial: Int) {
        self.serial = max(self.serial, serial)
        waiting = nil
    }

    /// The page says when its mute changes, so there is nothing to look at again.
    func takeOver(serial: Int) { adopt(serial: serial) }

    func release(serial: Int) {
        self.serial = max(self.serial, serial)
        waiting = nil
        letGo()
    }

    /// Asks the tab kept in step at each delay in turn, counted from now rather than from
    /// the last answer, so waiting on a slow tab never pushes an attempt past the question's
    /// own deadline. The first real answer wins; `.unknown` only once every attempt is spent.
    func check(after delays: [TimeInterval], confirmLive: Bool, _ completion: @escaping (MeetingReading) -> Void) {
        guard !delays.isEmpty else { return completion(.unknown) }
        let start = DispatchTime.now()
        let asked = call
        var done = false
        let finish: (MeetingReading) -> Void = { reading in
            guard !done else { return }
            done = true
            completion(reading)
        }
        var at: TimeInterval = 0
        for (index, delay) in delays.enumerated() {
            at += delay
            let last = index == delays.count - 1
            DispatchQueue.main.asyncAfter(deadline: start + at) { [weak self] in
                guard let self, !done else { return }
                guard self.call == asked else { return finish(.unknown) }
                if self.inFlight != nil || (self.waitingIsCurrent && self.sessions.current != nil) {
                    return finish(.pressing)
                }
                guard let tab = self.sessions.current else {
                    if last { finish(.unknown) }
                    return
                }
                let id = self.nextCheck
                self.nextCheck += 1
                self.checks[id] = (tab, { reading in
                    guard reading != .unknown else {
                        if last { finish(.unknown) }
                        return
                    }
                    Log.write("web: checked, tab \(tab.tab) says \(reading)")
                    finish(reading)
                })
                self.send(.check(tab: tab.tab, id: id), to: tab.connection)
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkTimeout) { [weak self] in
                    self?.checks.removeValue(forKey: id)?.answer(.unknown)
                }
            }
        }
    }

    // MARK: - Work

    /// Told after the readings are handled: a call started for the hold then begins from
    /// the tab's own state.
    private func reportHold() {
        guard sessions.holdsCall != heldBefore else { return }
        heldBefore = sessions.holdsCall
        Log.write(heldBefore ? "web: a tab in a meeting that lets go of the microphone while muted holds the call"
                             : "web: no tab holds the call any more")
        onHoldChange?()
    }

    private static func isChange(_ event: BrowserSessions.Event) -> Bool {
        if case .changed = event { return true }
        return false
    }

    private var waitingIsCurrent: Bool {
        guard let request = waiting else { return false }
        return now - request.made <= Self.requestTTL
    }

    /// Changes the sessions, and lets go of the tab last commanded once it is no longer the
    /// one kept in step: it must not keep clicking a meeting that is not followed.
    ///
    /// A question still waiting on the old tab's answer asks the new one instead: the old
    /// tab's answer says nothing about the meeting now followed.
    private func sessionsChange(_ change: (inout BrowserSessions) -> [BrowserSessions.Event]) -> [BrowserSessions.Event] {
        let before = sessions.current
        let events = change(&sessions)
        if let last = commanded, sessions.current != last.tab { letGo() }
        if sessions.current != before {
            for (id, check) in checks where check.tab != sessions.current {
                checks[id] = nil
                check.answer(.unknown)
            }
        }
        return events
    }

    /// Cancels the latest command, even one already answered, so that tab stops working
    /// toward its target.
    private func letGo() {
        inFlight = nil
        guard let last = commanded else { return }
        commanded = nil
        send(.cancel(tab: last.tab.tab, request: last.request), to: last.tab.connection)
    }

    /// Sends the standing command to the tab kept in step, once there is one, unless it is
    /// too old to press into whatever meeting is there now.
    private func deliverWaiting() {
        guard let request = waiting else { return }
        guard waitingIsCurrent else {
            waiting = nil
            return Log.write("web: request \(Int(Self.requestTTL)) s old and never sent, dropping it")
        }
        guard let tab = sessions.current else { return }
        waiting = nil
        if let last = commanded, last.tab != tab { letGo() }
        let id = nextRequest
        nextRequest += 1
        inFlight = (tab, id, request.serial, request.muted)
        commanded = (tab, id)
        lastSent[tab] = request.serial
        Log.write("web: telling tab \(tab.tab) to \(request.muted ? "mute" : "unmute")")
        send(.setMute(tab: tab.tab, request: id, serial: request.serial, muted: request.muted), to: tab.connection)
    }

    private func handle(_ events: [BrowserSessions.Event], serial stamped: Int) {
        guard watching else {
            if !events.isEmpty { Log.write("web: not watching (no call), reading kept for when one starts") }
            return
        }
        for event in events {
            switch event {
            case .changed(let muted, let first):
                onChange?(muted, stamped, call, first ? .first : .inApp)
            case .seen(let muted):
                guard reported != .some(muted) || (muted != nil && reportedSerial != stamped) else { continue }
                reported = .some(muted)
                reportedSerial = stamped
                onSeen?(muted, call, stamped)
            }
        }
    }

    private func send(_ message: BridgeProtocol.Outgoing, to connection: Int) {
        bridge.send(message.object, to: connection)
    }
}
