import Foundation
import SimpleMuteCore

/// Google Meet, through the browser extension. Commands go to the Meet tab kept in step,
/// which applies them itself: it reads Meet's button, clicks only if it differs, and checks
/// it took (see `browser-extension/lib/meet-logic.js`). Readings come back as messages.
///
/// Everything runs on the main queue, where the bridge delivers.
final class BrowserSyncAdapter: MeetingSyncAdapter {
    let app = MeetingApp.meet
    var isRunning: Bool { !browsers.isEmpty }

    var onChange: ((_ muted: Bool, _ serial: Int, _ call: Int, _ first: Bool) -> Void)?
    var onGaveUp: ((_ target: Bool) -> Void)?
    var onSeen: ((_ muted: Bool?, _ call: Int, _ serial: Int) -> Void)?
    /// The connected browsers changed.
    var onConnectionsChange: (() -> Void)?

    /// How long a command waits for a Meet tab to join, as for apps.
    private static let requestTTL: TimeInterval = 10
    /// How long a check waits for the tab's answer.
    private static let checkTimeout: TimeInterval = 1

    private let bridge: BrowserBridge
    private var sessions = BrowserSessions()
    /// Connected browsers that said hello with this protocol, by connection.
    private(set) var browsers: [Int: String] = [:]
    private var watching = false
    private var serial = 0
    private var call = 0
    private var reported: Bool?? = nil
    private var reportedSerial = -1
    /// A command no tab could take yet.
    private var waiting: (muted: Bool, serial: Int, made: TimeInterval)?
    /// A command sent to a tab and not yet answered.
    private var inFlight: (tab: BrowserSessions.Tab, serial: Int, muted: Bool)?
    private var checks: [Int: (MeetingReading) -> Void] = [:]
    private var nextCheck = 1

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(bridge: BrowserBridge) {
        self.bridge = bridge
    }

    /// Names of the connected browsers, for Settings.
    var connectedBrowsers: [String] { Array(Set(browsers.values)).sorted() }

    // MARK: - From the bridge

    func received(_ object: [String: Any], from connection: Int, browser: String) {
        guard let message = BridgeProtocol.Incoming.parse(object) else {
            return Log.write("meet: dropped a message from \(browser): \(object["type"] ?? "no type")")
        }
        if case .hello(let version, let ext) = message {
            guard version == BridgeProtocol.version else {
                Log.write("meet: \(browser) extension \(ext) speaks protocol \(version), not \(BridgeProtocol.version); ignored")
                return
            }
            browsers[connection] = browser
            Log.write("meet: \(browser) extension \(ext) connected")
            send(.hello(appVersion: AppInfo.versionString), to: connection)
            send(.resync, to: connection)
            onConnectionsChange?()
            return
        }
        guard browsers[connection] != nil else { return }
        switch message {
        case .hello:
            break
        case .ping:
            send(.pong, to: connection)
        case .state(let tab, let muted, let cause, let commandSerial, let confirmed):
            let key = BrowserSessions.Tab(connection: connection, tab: tab)
            let joining = !sessions.contains(key)
            if let flight = inFlight, flight.tab == key, cause == .command, commandSerial == flight.serial {
                inFlight = nil
            }
            Log.write("meet: \(browser) tab \(tab) \(cause.rawValue) \(muted ? "muted" : "live")"
                      + (confirmed ? "" : " (assumed, tab hidden)"))
            handle(sessions.state(key, muted: muted, cause: cause, confirmed: confirmed))
            if joining { deliverWaiting() }
        case .left(let tab), .bye(let tab):
            let key = BrowserSessions.Tab(connection: connection, tab: tab)
            if inFlight?.tab == key { inFlight = nil }
            if sessions.contains(key) { Log.write("meet: \(browser) tab \(tab) out of its meeting") }
            handle(sessions.remove(key))
        case .ack(let tab, let ackSerial, let result):
            let key = BrowserSessions.Tab(connection: connection, tab: tab)
            if inFlight?.tab == key, inFlight?.serial == ackSerial {
                let target = inFlight!.muted
                inFlight = nil
                if result == .gaveUp, ackSerial == serial {
                    Log.write("meet: ⚠︎ tab \(tab) would not \(target ? "mute" : "unmute"), giving up")
                    onGaveUp?(target)
                }
            }
        case .checked(let id, let reading):
            checks.removeValue(forKey: id)?(reading)
        }
    }

    func closed(_ connection: Int) {
        guard browsers.removeValue(forKey: connection) != nil else { return }
        if inFlight?.tab.connection == connection { inFlight = nil }
        handle(sessions.removeConnection(connection))
        onConnectionsChange?()
    }

    // MARK: - MeetingSyncAdapter

    func setMuted(_ muted: Bool, serial: Int) {
        self.serial = max(self.serial, serial)
        waiting = (muted, serial, now)
        deliverWaiting()
    }

    func startWatching(serial latest: Int, call: Int) {
        guard !watching else { return }
        watching = true
        Log.write("meet: watching (call \(call))")
        serial = max(serial, latest)
        self.call = call
        reported = nil
        // A tab already in a meeting when the microphone opens starts from a first reading.
        if let state = sessions.currentState {
            handle([.seen(muted: state.muted), .changed(muted: state.muted, first: true)])
        }
    }

    func stopWatching() {
        watching = false
        reported = nil
        waiting = nil
    }

    func adopt(serial: Int) {
        self.serial = max(self.serial, serial)
        waiting = nil
    }

    func release(serial: Int) {
        self.serial = max(self.serial, serial)
        waiting = nil
        if let flight = inFlight {
            send(.cancel(tab: flight.tab.tab, serial: flight.serial), to: flight.tab.connection)
            inFlight = nil
        }
    }

    func check(after delays: [TimeInterval], _ completion: @escaping (MeetingReading) -> Void) {
        let first = delays.first ?? 0
        DispatchQueue.main.asyncAfter(deadline: .now() + first) { [weak self] in
            guard let self else { return }
            if self.inFlight != nil || self.waiting != nil && self.sessions.current != nil {
                return completion(.pressing)
            }
            guard let tab = self.sessions.current else { return completion(.unknown) }
            let id = self.nextCheck
            self.nextCheck += 1
            var answered = false
            self.checks[id] = { reading in
                guard !answered else { return }
                answered = true
                Log.write("meet: checked, tab \(tab.tab) says \(reading)")
                completion(reading)
            }
            self.send(.check(tab: tab.tab, id: id), to: tab.connection)
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.checkTimeout) { [weak self] in
                self?.checks.removeValue(forKey: id)?(.unknown)
            }
        }
    }

    // MARK: - Work

    /// Sends the standing command to the tab kept in step, once there is one, unless it is
    /// too old to press into whatever meeting is there now.
    private func deliverWaiting() {
        guard let request = waiting else { return }
        guard now - request.made <= Self.requestTTL else {
            waiting = nil
            return Log.write("meet: request \(Int(Self.requestTTL)) s old and never sent, dropping it")
        }
        guard let tab = sessions.current else { return }
        waiting = nil
        inFlight = (tab, request.serial, request.muted)
        Log.write("meet: telling tab \(tab.tab) to \(request.muted ? "mute" : "unmute")")
        send(.setMute(tab: tab.tab, serial: request.serial, muted: request.muted), to: tab.connection)
    }

    private func handle(_ events: [BrowserSessions.Event]) {
        guard watching else {
            if !events.isEmpty { Log.write("meet: not watching (no call), reading kept for when one starts") }
            return
        }
        for event in events {
            switch event {
            case .changed(let muted, let first):
                onChange?(muted, serial, call, first)
            case .seen(let muted):
                guard reported != .some(muted) || (muted != nil && reportedSerial != serial) else { continue }
                reported = .some(muted)
                reportedSerial = serial
                onSeen?(muted, call, serial)
            }
        }
    }

    private func send(_ message: BridgeProtocol.Outgoing, to connection: Int) {
        bridge.send(message.object, to: connection)
    }
}
