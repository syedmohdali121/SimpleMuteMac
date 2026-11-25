import SimpleMuteCore

/// Placeholder for showing the mute state as a Live Activity: in the Dynamic Island on
/// MacBook Pros that have one, and in the menu bar on other Apple silicon Macs.
///
/// Not registered with the app delegate yet. The macOS 27.2 SDK ships ActivityKit, but
/// marks every type in it `@available(macOS, unavailable)`, so `canImport(ActivityKit)`
/// is true while nothing in it can be used. Until an SDK carries the macOS 27.3 API:
///
/// TODO(macOS 27.3):
///   1. `import ActivityKit` and make `MuteActivityAttributes` conform to
///      `ActivityAttributes`.
///   2. In `update`, start an `Activity<MuteActivityAttributes>` when the microphone
///      becomes active, update its content on every change, end it when it goes idle.
///   3. Add a WidgetKit extension with an `ActivityConfiguration`:
///        - compact leading: mic glyph, coloured like the menu bar icon
///        - compact trailing: meeting app name, or nothing
///        - minimal: the glyph alone
///        - expanded: glyph, "Muted"/"Live", app name and sync state, and a mute
///          toggle through an App Intent
///      SwiftPM cannot build an app extension, so this needs an Xcode project or a
///      build step that places a signed .appex in Contents/PlugIns.
///   4. Live Activities also appear in the menu bar, so either hide the
///      `MenuBarPresenter` icon while one is running or start one only on hardware with
///      a Dynamic Island; never show both.
@available(macOS 27.3, *)
final class DynamicIslandPresenter: MuteIndicatorPresenter {
    func update(_ state: MuteIndicatorState) {
        // TODO(macOS 27.3): start, update or end the Live Activity from `state`.
    }
}

/// What a mute Live Activity would carry. Kept free of ActivityKit until the SDK allows
/// the `ActivityAttributes` conformance.
struct MuteActivityAttributes: Codable {
    struct ContentState: Codable, Hashable {
        var isMicActive: Bool
        var isMuted: Bool
        var platformName: String?
        var isSynced: Bool

        init(_ state: MuteIndicatorState) {
            isMicActive = state.isMicActive
            isMuted = state.isMuted
            platformName = state.activePlatformName
            isSynced = state.isSynced
        }
    }
}
