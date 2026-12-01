import Foundation

/// How a device snapshot is written to the log.
///
/// The full form lists every input device. It is written when it says something new:
/// at launch, when the devices change, when a device does not match the app (⚠︎), when
/// asked for, and always while verbose logging is on. The rest of the time one line
/// covers the microphones in use, which is what a report about a call needs.
public enum SnapshotFormat {
    public struct Device: Equatable {
        public let id: UInt32
        public let name: String
        public let uid: String
        /// nil when the device did not answer.
        public let mute: Bool?
        public let volume: Float?
        public let muteSettable: Bool
        public let volumeWritable: Bool
        public let capturing: Bool
        public let ignoresWrites: Bool
        public let hasBaseline: Bool
        /// Whether the device's controls prove it silent, as the menu bar icon decides it:
        /// every input channel, and every device inside an aggregate. nil: judged from
        /// `mute` and `volume` alone.
        public let confirmedSilent: Bool?

        public init(id: UInt32, name: String, uid: String, mute: Bool?, volume: Float?,
                    muteSettable: Bool, volumeWritable: Bool, capturing: Bool,
                    ignoresWrites: Bool, hasBaseline: Bool, confirmedSilent: Bool? = nil) {
            self.id = id
            self.name = name
            self.uid = uid
            self.mute = mute
            self.volume = volume
            self.muteSettable = muteSettable
            self.volumeWritable = volumeWritable
            self.capturing = capturing
            self.ignoresWrites = ignoresWrites
            self.hasBaseline = hasBaseline
            self.confirmedSilent = confirmedSilent
        }

        var silent: Bool { confirmedSilent ?? (mute == true || (volume.map { $0 <= 0.0001 } ?? false)) }
    }

    /// One reading, with what makes it trustworthy or not, so every place it is written
    /// says the same.
    public struct Reading {
        public let reason: String
        public let appMuted: Bool
        public let devices: [Device]
        /// Which devices are in use could be read.
        public let captureKnown: Bool
        /// A mute, capture or device change came while it was being taken.
        public let superseded: Bool

        public init(reason: String, appMuted: Bool, devices: [Device], captureKnown: Bool, superseded: Bool) {
            self.reason = reason
            self.appMuted = appMuted
            self.devices = devices
            self.captureKnown = captureKnown
            self.superseded = superseded
        }
    }

    public static func render(_ reading: Reading, full: Bool) -> String {
        render(reason: reading.reason + (reading.superseded ? ", superseded by a later change" : ""),
               appMuted: reading.appMuted, devices: reading.devices, full: full, captureKnown: reading.captureKnown)
    }

    public static let liveWhileMuted = "⚠︎ LIVE WHILE MUTED"
    public static let silentWhileLive = "⚠︎ SILENT WHILE LIVE"

    public static func flags(_ device: Device, appMuted: Bool) -> [String] {
        var flags: [String] = []
        if device.capturing { flags.append("CAPTURING") }
        if appMuted && device.capturing && !device.silent { flags.append(liveWhileMuted) }
        if !appMuted && device.capturing && device.silent { flags.append(silentWhileLive) }
        if device.ignoresWrites { flags.append("ignores-writes") }
        if device.hasBaseline { flags.append("has-baseline") }
        return flags
    }

    /// Whether any device does not match the app: the line a report is looking for.
    public static func hasWarning(_ devices: [Device], appMuted: Bool) -> Bool {
        devices.contains { flags($0, appMuted: appMuted).contains { $0.hasPrefix("⚠︎") } }
    }

    /// What identifies the set of devices, so the full list is written again when it changes.
    public static func signature(_ devices: [Device]) -> String {
        devices.map { "\($0.id)|\($0.uid)|\($0.muteSettable)|\($0.volumeWritable)" }.sorted().joined(separator: ",")
    }

    /// `captureKnown` false: which devices are in use could not be read, so every device
    /// is listed rather than claiming none is.
    public static func render(reason: String, appMuted: Bool, devices: [Device], full: Bool,
                              captureKnown: Bool = true) -> String {
        let capturing = devices.filter(\.capturing)
        var out = "snapshot (\(reason)): app muted=\(appMuted), capturing=" + (captureKnown ? "\(!capturing.isEmpty)" : "unknown")
        if full || !captureKnown {
            for device in devices { out += "\n    " + describe(device, appMuted: appMuted, full: true) }
        } else if capturing.isEmpty {
            out += "; no microphone in use"
        } else {
            out += "; in use: " + capturing.map { describe($0, appMuted: appMuted, full: false) }.joined(separator: "; ")
        }
        return out
    }

    private static func describe(_ device: Device, appMuted: Bool, full: Bool) -> String {
        // Built a piece at a time: as one expression the older compiler on the release
        // runner gives up type-checking it.
        let muteText: String = device.mute.map { String($0) } ?? "n/a"
        let volumeText: String = device.volume.map { String(format: "%.3f", $0) } ?? "n/a"
        var line = "[\(device.id)] \(device.name)"
        if full { line += " uid=\(device.uid)" }
        line += " mute=\(muteText) volume=\(volumeText)"
        if full {
            line += " muteSettable=\(device.muteSettable)"
            line += " volumeWritable=\(device.volumeWritable)"
        }
        let flags = flags(device, appMuted: appMuted).filter { full || $0 != "CAPTURING" }
        if !flags.isEmpty { line += " " + flags.joined(separator: " ") }
        return line
    }
}
