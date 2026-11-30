/// Everything a mute indicator shows, built once per change and handed to every
/// presenter, so the menu bar and any later surface (the Dynamic Island) always agree.
public struct MuteIndicatorState: Equatable, Sendable {
    /// Some app is capturing from an input device.
    public var isMicActive: Bool
    public var isMuted: Bool
    /// The meeting app the mute is kept in step with, once a sync adapter reports one.
    public var activePlatformName: String?
    /// Whether that meeting app's own mute button agrees with the microphone.
    public var isSynced: Bool
    /// Inputs in use that the hardware does not confirm silent while muted: a device that
    /// ignores the mute, or one whose mute cannot be read. Red means none.
    public var unconfirmedInputs: [String]
    /// A way to mute stopped working and the user has not opened the menu since.
    public var triggerBadge: Bool
    /// An update is ready to install and the user has not opened the menu since.
    public var updateBadge: Bool

    public init(isMicActive: Bool, isMuted: Bool,
                activePlatformName: String? = nil, isSynced: Bool = false,
                unconfirmedInputs: [String] = [], triggerBadge: Bool = false, updateBadge: Bool = false) {
        self.isMicActive = isMicActive
        self.isMuted = isMuted
        self.activePlatformName = activePlatformName
        self.isSynced = isSynced
        self.unconfirmedInputs = unconfirmedInputs
        self.triggerBadge = triggerBadge
        self.updateBadge = updateBadge
    }

    /// Muted, with something listening that may still hear you.
    public var isMutedUnconfirmed: Bool { isMicActive && isMuted && !unconfirmedInputs.isEmpty }

    /// Shown while something is listening, and hidden otherwise — unless the mute is on,
    /// a way to mute stopped working, or an update is ready: the only place left to say so.
    ///
    /// The mute is cleared once the microphone goes idle, so muted-and-idle only happens
    /// when the user muted with nothing listening, or the clear did not take. Either way
    /// the next app to open the microphone will hear silence, and a hidden icon would
    /// leave nothing on screen to explain it.
    public var isVisible: Bool { isMicActive || isMuted || triggerBadge || updateBadge }

    public var summary: String {
        guard isMicActive else { return isMuted ? "Muted, nothing listening" : "Mic idle" }
        if isMutedUnconfirmed {
            let count = unconfirmedInputs.count
            return "Muted, \(count) input\(count == 1 ? "" : "s") not confirmed: " + unconfirmedInputs.joined(separator: ", ")
        }
        return isMuted ? "Muted" : "Mic live"
    }
}
