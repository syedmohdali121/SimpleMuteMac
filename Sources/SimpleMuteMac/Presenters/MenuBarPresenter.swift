import AppKit
import SimpleMuteCore

/// The status item. It owns the icon and whether it is on screen; what the menu holds is
/// still decided by its delegate, which builds it each time it opens.
final class MenuBarPresenter: MuteIndicatorPresenter {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

    var menu: NSMenu? { statusItem.menu }

    init(menuDelegate: NSMenuDelegate) {
        // Hidden until the first state says otherwise, so launching with nothing
        // listening never flashes an icon.
        statusItem.isVisible = false
        statusItem.button?.imagePosition = .imageOnly
        let menu = NSMenu()
        menu.delegate = menuDelegate
        statusItem.menu = menu
    }

    /// While its menu is open the icon stays, whatever the state says: hiding it would
    /// leave the menu hanging from nothing.
    var keepShown = false {
        didSet { if !keepShown, let last { update(last) } }
    }
    private var last: MuteIndicatorState?

    func update(_ state: MuteIndicatorState) {
        last = state
        if let button = statusItem.button {
            let badge: StatusIcon.Badge? = state.triggerBadge ? .trouble : state.updateBadge ? .update : nil
            button.image = StatusIcon.image(for: Self.icon(for: state), badge: badge,
                                            description: state.summary)
            button.toolTip = "SimpleMuteMac — \(state.summary)"
        }
        let visible = state.isVisible || keepShown
        if statusItem.isVisible != visible {
            statusItem.isVisible = visible
        }
    }

    private static func icon(for state: MuteIndicatorState) -> StatusIcon.State {
        guard state.isMicActive else { return state.isMuted ? .mutedIdle : .idle }
        guard state.isMuted else { return .live }
        return state.isMutedUnconfirmed ? .mutedUnconfirmed : .muted
    }
}
