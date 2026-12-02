/// Whether the app is in the Dock and ⌘Tab.
///
/// A menu bar app by default: in the Dock only while one of its windows is open, so a
/// window behind other apps can be found again. With "Show in Dock" on, for as long as it
/// runs. macOS keeps an app in the Dock's recent apps only once it quits as a Dock app,
/// which an app that stays in the menu bar never does, so there is no middle way.
public enum DockPolicy: Equatable, Sendable {
    case regular, accessory

    public static func wanted(showInDock: Bool, windowOpen: Bool) -> DockPolicy {
        showInDock || windowOpen ? .regular : .accessory
    }
}
