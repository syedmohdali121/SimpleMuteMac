import AppKit
import SimpleMuteCore

// Before anything else: a second copy must not touch the devices or the log.
SingleInstance.claimOrHandOff()

// Before the delegate exists: building it already reads the devices and logs them.
let system = ProcessInfo.processInfo.operatingSystemVersionString
let hotkey = Settings.shortcut.displayString
let verbose = Settings.verboseLoggingUntil != nil
Log.setVerbose(verbose)
Log.write("===== SimpleMuteMac \(AppInfo.versionString) on macOS \(system), "
          + "shortcut \(hotkey), holdToTalk=\(Settings.holdToTalk), "
          + "singleKey=\(Settings.singleKey?.rawValue ?? "none"), verbose=\(verbose)")

let application = NSApplication.shared
let delegate = AppDelegate()
application.delegate = delegate
application.setActivationPolicy(.accessory)
application.run()
