import Foundation

/// The messages between the browser extension and the app, version 2. Parsed strictly: a
/// message with a missing or mistyped field is dropped, never guessed at.
///
/// Version 2 (0.6.0, after review): states carry the tab's last serial and join time, the
/// extension sends a snapshot on connecting, and each command has its own request id.
/// Since 1.1.0 a state may also name its site and say whether that site lets go of the
/// microphone while muted; both are optional, so either side may be older. The app's hello
/// says `hold`: it keeps a call going for such a site. An extension does not send those
/// tabs to an app that does not say so, which would end the call and clear its mute
/// mid-meeting.
public enum BridgeProtocol {
    public static let version = 2

    /// Why a tab reports its state.
    public enum Cause: String, Sendable {
        /// The tab joined a meeting, or reconnected, or a hidden tab became visible and showed
        /// something other than what was assumed: an observation.
        case first
        /// The user changed it in Meet: its button, or ⌘D.
        case inApp
        /// A command of the app's took effect.
        case command
        /// Nothing changed; sent so the app knows the state under the latest command, or
        /// whether it is read or assumed now.
        case seen
    }

    public enum AckResult: String, Sendable {
        /// The tab shows the target, read back.
        case shown
        /// Clicked in a hidden tab, where Meet shows nothing until it is visible again.
        case unconfirmed
        /// The tab would not follow, however often it was clicked.
        case gaveUp
        /// No meeting in that tab any more.
        case noCall
        /// A newer command took over before this one was shown.
        case superseded
    }

    /// One tab's state, as a tab or the extension's snapshot reports it.
    public struct TabState: Equatable, Sendable {
        public let tab: Int
        public let muted: Bool
        public let confirmed: Bool
        /// When the tab joined its meeting, in the browser's milliseconds; nil if unknown.
        public let joined: Double?
        /// The last command the tab was given, if any.
        public let serial: Int?
        /// The site's name, as the extension shows it ("Google Meet", "Scaler"); nil from an
        /// extension older than 1.1.0, which only ever ran on Google Meet.
        public let site: String?
        /// The site stops capturing while muted, so the microphone going idle does not mean
        /// the meeting ended.
        public let releasesMic: Bool

        public init(tab: Int, muted: Bool, confirmed: Bool = true, joined: Double? = nil, serial: Int? = nil,
                    site: String? = nil, releasesMic: Bool = false) {
            self.tab = tab
            self.muted = muted
            self.confirmed = confirmed
            self.joined = joined
            self.serial = serial
            self.site = site
            self.releasesMic = releasesMic
        }
    }

    /// From the extension.
    public enum Incoming: Equatable, Sendable {
        case hello(version: Int, extensionVersion: String)
        case state(TabState, cause: Cause)
        /// Every tab in a meeting, sent once the app said hello.
        case snapshot([TabState])
        /// The tab is out of its meeting but still open.
        case left(tab: Int)
        /// The tab closed or navigated away.
        case bye(tab: Int)
        /// `request` names the `setMute` it answers.
        case ack(tab: Int, request: Int, result: AckResult)
        case checked(id: Int, tab: Int?, reading: MeetingReading)
        case ping

        /// Snapshots larger than this are dropped: nobody is in that many meetings.
        public static let maxTabs = 32

        public static func parse(_ object: [String: Any]) -> Incoming? {
            func int(_ key: String) -> Int? { BridgeProtocol.int(object[key]) }
            switch object["type"] as? String {
            case "hello":
                guard let version = int("v") else { return nil }
                return .hello(version: version, extensionVersion: object["ext"] as? String ?? "")
            case "state":
                guard let state = tabState(object),
                      let cause = (object["cause"] as? String).flatMap(Cause.init) else { return nil }
                return .state(state, cause: cause)
            case "snapshot":
                guard let list = object["tabs"] as? [[String: Any]], list.count <= maxTabs else { return nil }
                let states = list.compactMap(tabState)
                return states.count == list.count ? .snapshot(states) : nil
            case "left":
                return int("tab").map { .left(tab: $0) }
            case "bye":
                return int("tab").map { .bye(tab: $0) }
            case "ack":
                guard let tab = int("tab"), let request = int("request"),
                      let result = (object["result"] as? String).flatMap(AckResult.init) else { return nil }
                return .ack(tab: tab, request: request, result: result)
            case "checked":
                guard let id = int("id"), let tab = optional(object, "tab", BridgeProtocol.int) else { return nil }
                switch object["reading"] as? String {
                case "muted": return .checked(id: id, tab: tab, reading: .muted)
                case "live": return .checked(id: id, tab: tab, reading: .live)
                case "pressing": return .checked(id: id, tab: tab, reading: .pressing)
                case "unknown": return .checked(id: id, tab: tab, reading: .unknown)
                default: return nil
                }
            case "ping":
                return .ping
            default:
                return nil
            }
        }

        /// `tab` and `muted` required; `confirmed`, `joined`, `serial`, `site` and
        /// `releasesMic` optional, but the message is dropped if one is present and mistyped.
        private static func tabState(_ object: [String: Any]) -> TabState? {
            guard let tab = BridgeProtocol.int(object["tab"]), let muted = BridgeProtocol.bool(object["muted"]),
                  let confirmed = optional(object, "confirmed", BridgeProtocol.bool),
                  let joined = optional(object, "joined", BridgeProtocol.double),
                  let serial = optional(object, "serial", BridgeProtocol.int),
                  let site = optional(object, "site", BridgeProtocol.siteName),
                  let releasesMic = optional(object, "releasesMic", BridgeProtocol.bool) else { return nil }
            return TabState(tab: tab, muted: muted, confirmed: confirmed ?? true, joined: joined, serial: serial,
                            site: site, releasesMic: releasesMic ?? false)
        }

        /// .some(nil) when absent or null, .some(value) when well typed, nil when mistyped.
        private static func optional<T>(_ object: [String: Any], _ key: String, _ read: (Any?) -> T?) -> T?? {
            guard let raw = object[key], !(raw is NSNull) else { return .some(nil) }
            guard let value = read(raw) else { return nil }
            return .some(value)
        }
    }

    /// To the extension.
    public enum Outgoing: Equatable, Sendable {
        case hello(appVersion: String)
        /// `request` is this message's own id, for its acknowledgement and cancellation;
        /// `serial` is the app's command it carries, which the tab reports readings under.
        case setMute(tab: Int, request: Int, serial: Int, muted: Bool)
        case cancel(tab: Int, request: Int)
        case check(tab: Int, id: Int)
        case pong

        public var object: [String: Any] {
            switch self {
            case .hello(let app): return ["type": "hello", "v": BridgeProtocol.version, "app": app, "hold": true]
            case .setMute(let tab, let request, let serial, let muted):
                return ["type": "setMute", "tab": tab, "request": request, "serial": serial, "muted": muted]
            case .cancel(let tab, let request): return ["type": "cancel", "tab": tab, "request": request]
            case .check(let tab, let id): return ["type": "check", "tab": tab, "id": id]
            case .pong: return ["type": "pong"]
            }
        }
    }

    // MARK: - JSON values, strictly

    /// A whole number, not a JSON `true`, within what a Double holds exactly.
    static func int(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, !isBoolean(number) else { return nil }
        let value = number.doubleValue
        guard value.isFinite, value == value.rounded(), abs(value) < 9e15 else { return nil }
        return Int(value)
    }

    static func double(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber, !isBoolean(number) else { return nil }
        return number.doubleValue.isFinite ? number.doubleValue : nil
    }

    /// A site's name for the menu and the log: short, one line, no control characters.
    static func siteName(_ raw: Any?) -> String? {
        guard let name = raw as? String, !name.isEmpty, name.count <= 40,
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        return name
    }

    /// JSON's true and false, not the numbers 1 and 0, which read as the same `NSNumber`.
    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        return number.objCType.pointee == CChar(UInt8(ascii: "c"))
        #endif
    }

    static func bool(_ raw: Any?) -> Bool? {
        guard let number = raw as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    /// The command number a tab's reading is filed under, for the coordinator's check that
    /// a reading was taken after the latest command. A tab reports the last command it was
    /// given; one that has not yet seen the latest command sent to it was read before it,
    /// and keeps its old number so the coordinator drops it. Otherwise it is as current as
    /// the app's latest command, including those this tab was never told.
    public static func serial(reported: Int?, lastSentToTab: Int, current: Int) -> Int {
        let reported = reported ?? 0
        return reported >= lastSentToTab ? current : reported
    }
}
