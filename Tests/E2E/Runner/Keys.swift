import ApplicationServices
import Carbon.HIToolbox
import Foundation
import SimpleMuteCore

/// Real key events, posted where the keyboard's are: the shortcut and the single key are
/// tested through the same macOS paths a person's fingers take. The process running this
/// needs Accessibility.
enum Keys {
    static var trusted: Bool { AXIsProcessTrusted() }

    /// The app's shortcut, given as its Carbon key code and modifiers.
    static func pressShortcut(keyCode: UInt16, carbonModifiers: UInt32) {
        var flags: CGEventFlags = []
        if carbonModifiers & UInt32(controlKey) != 0 { flags.insert(.maskControl) }
        if carbonModifiers & UInt32(optionKey) != 0 { flags.insert(.maskAlternate) }
        if carbonModifiers & UInt32(shiftKey) != 0 { flags.insert(.maskShift) }
        if carbonModifiers & UInt32(cmdKey) != 0 { flags.insert(.maskCommand) }
        Hook.lastAction = Date()
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)!
            event.flags = flags
            event.post(tap: .cghidEventTap)
            usleep(60_000)
        }
    }

    /// A tap of a modifier-only single key: a flagsChanged with its device bit, then clear.
    static func tap(_ key: SingleKey, hold: TimeInterval = 0.08) {
        Hook.lastAction = Date()
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key.keyCode, keyDown: down)!
            event.type = .flagsChanged
            event.flags = down ? CGEventFlags(rawValue: key.genericMask | key.deviceMask) : []
            event.post(tap: .cghidEventTap)
            usleep(useconds_t(hold * 1_000_000))
        }
    }
}
