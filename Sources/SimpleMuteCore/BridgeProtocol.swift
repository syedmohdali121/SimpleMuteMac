import Foundation

/// The messages between the browser extension and the app, version 1. Parsed strictly: a
/// message with a missing or mistyped field is dropped, never guessed at.
public enum BridgeProtocol {
    public static let version = 1

    /// Why a tab reports its state.
    public enum Cause: String, Sendable {
        /// The tab joined a meeting, or the extension (re)connected, or a hidden tab became
        /// visible and showed something other than what was assumed: an observation.
        case first
        /// The user changed it in Meet: its button, or ⌘D.
        case inApp
        /// A command of the app's took effect.
        case command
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
    }

    /// From the extension.
    public enum Incoming: Equatable, Sendable {
        case hello(version: Int, extensionVersion: String)
        case state(tab: Int, muted: Bool, cause: Cause, serial: Int?, confirmed: Bool)
        /// The tab is out of its meeting but still open.
        case left(tab: Int)
        /// The tab closed or navigated away.
        case bye(tab: Int)
        case ack(tab: Int, serial: Int, result: AckResult)
        case checked(id: Int, reading: MeetingReading)
        case ping

        public static func parse(_ object: [String: Any]) -> Incoming? {
            func int(_ key: String) -> Int? {
                guard let number = object[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
                let value = number.doubleValue
                guard value == value.rounded(), abs(value) < 9e15 else { return nil }
                return Int(value)
            }
            func bool(_ key: String) -> Bool? {
                guard let number = object[key] as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
                return number.boolValue
            }
            switch object["type"] as? String {
            case "hello":
                guard let version = int("v") else { return nil }
                return .hello(version: version, extensionVersion: object["ext"] as? String ?? "")
            case "state":
                guard let tab = int("tab"), let muted = bool("muted"),
                      let cause = (object["cause"] as? String).flatMap(Cause.init) else { return nil }
                let serial = object["serial"] == nil ? nil : int("serial")
                if object["serial"] != nil && serial == nil { return nil }
                return .state(tab: tab, muted: muted, cause: cause, serial: serial, confirmed: bool("confirmed") ?? true)
            case "left":
                return int("tab").map { .left(tab: $0) }
            case "bye":
                return int("tab").map { .bye(tab: $0) }
            case "ack":
                guard let tab = int("tab"), let serial = int("serial"),
                      let result = (object["result"] as? String).flatMap(AckResult.init) else { return nil }
                return .ack(tab: tab, serial: serial, result: result)
            case "checked":
                guard let id = int("id") else { return nil }
                switch object["reading"] as? String {
                case "muted": return .checked(id: id, reading: .muted)
                case "live": return .checked(id: id, reading: .live)
                case "pressing": return .checked(id: id, reading: .pressing)
                case "unknown": return .checked(id: id, reading: .unknown)
                default: return nil
                }
            case "ping":
                return .ping
            default:
                return nil
            }
        }
    }

    /// To the extension.
    public enum Outgoing: Equatable, Sendable {
        case hello(appVersion: String)
        case setMute(tab: Int, serial: Int, muted: Bool)
        case cancel(tab: Int, serial: Int)
        case check(tab: Int, id: Int)
        /// Every tab in a meeting reports its state again, as a first reading.
        case resync
        case pong

        public var object: [String: Any] {
            switch self {
            case .hello(let app): return ["type": "hello", "v": BridgeProtocol.version, "app": app]
            case .setMute(let tab, let serial, let muted): return ["type": "setMute", "tab": tab, "serial": serial, "muted": muted]
            case .cancel(let tab, let serial): return ["type": "cancel", "tab": tab, "serial": serial]
            case .check(let tab, let id): return ["type": "check", "tab": tab, "id": id]
            case .resync: return ["type": "resync"]
            case .pong: return ["type": "pong"]
            }
        }
    }
}
