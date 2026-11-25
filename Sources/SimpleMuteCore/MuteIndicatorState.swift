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

    public init(isMicActive: Bool, isMuted: Bool,
                activePlatformName: String? = nil, isSynced: Bool = false) {
        self.isMicActive = isMicActive
        self.isMuted = isMuted
        self.activePlatformName = activePlatformName
        self.isSynced = isSynced
    }

    /// Shown while something is listening, and hidden otherwise — unless the mute is on.
    ///
    /// The mute is cleared once the microphone goes idle, so muted-and-idle only happens
    /// when the user muted with nothing listening, or the clear did not take. Either way
    /// the next app to open the microphone will hear silence, and a hidden icon would
    /// leave nothing on screen to explain it.
    public var isVisible: Bool { isMicActive || isMuted }

    public var summary: String {
        guard isMicActive else { return isMuted ? "Muted, nothing listening" : "Mic idle" }
        return isMuted ? "Muted" : "Mic live"
    }
}
