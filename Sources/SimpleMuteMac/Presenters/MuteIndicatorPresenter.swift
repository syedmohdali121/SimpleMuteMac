import SimpleMuteCore

/// Anything that shows the mute state to the user. Presenters only display state; audio,
/// hotkeys and meeting sync never reach into them, so a new surface plugs in by
/// conforming here and being added to the app delegate's list.
protocol MuteIndicatorPresenter: AnyObject {
    func update(_ state: MuteIndicatorState)
}
