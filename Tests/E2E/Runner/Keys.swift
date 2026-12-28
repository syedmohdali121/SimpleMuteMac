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

    /// The shortcut held down while `body` runs, its modifier keys too: the app looks at those
    /// itself, and ends a hold when they are up.
    static func holdShortcut(keyCode: UInt16, carbonModifiers: UInt32, _ body: () throws -> Void) rethrows {
        let source = CGEventSource(stateID: .hidSystemState)
        let all: [(Int, CGKeyCode, CGEventFlags)] = [(controlKey, 59, .maskControl), (optionKey, 58, .maskAlternate),
                                                     (shiftKey, 56, .maskShift), (cmdKey, 55, .maskCommand)]
        let modifiers = all.filter { carbonModifiers & UInt32($0.0) != 0 }
        var flags: CGEventFlags = []
        func post(_ key: CGKeyCode, _ down: Bool) {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)!
            event.flags = flags
            event.post(tap: .cghidEventTap)
            usleep(15_000)
        }
        for (_, key, flag) in modifiers { flags.insert(flag); post(key, true) }
        Hook.lastAction = Date()
        post(keyCode, true)
        defer {
            Hook.lastAction = Date()
            post(keyCode, false)
            for (_, key, flag) in modifiers.reversed() { flags.remove(flag); post(key, false) }
        }
        try body()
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
