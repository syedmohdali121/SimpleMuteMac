import Foundation

/// Which scenarios a change can affect, for `./e2e.sh --changed`. A rule is a folder (ending
/// in "/") or one exact file, and the first that matches decides. A file no rule knows runs
/// everything, so a gap here costs time and never coverage: only add a rule for a file whose
/// reach is certain.
enum Affected {
    static let web = ["meet", "scaler", "bosscoder"]
    static let teams = ["teams", "teams-race"]
    static let pressed = ["zoom"] + teams + ["two-meetings", "handover-mute", "late-label"]

    static let rules: [(path: String, scenarios: [String])] = [
        // Never in the app under test, or covered by unit tests alone: it opens no window.
        // VERSION and BUILD move in most pull requests, without changing what the app does.
        ("docs/", []), ("assets/", []), (".github/", []), (".gitignore", []), ("LICENSE", []),
        ("VERSION", []), ("BUILD", []), ("ReleaseUtils/", []), ("package-dmg.sh", []), ("check.sh", []),
        ("Resources/WhatsNew.json", []), ("Resources/AppIcon.icns", []), ("Resources/AppIcon.svg", []), ("Resources/Sounds/", []),
        ("Tests/SimpleMuteCoreTests/", []), ("browser-extension/tests/", []),
        ("Sources/SimpleMuteCore/WhatsNew.swift", []), ("Sources/SimpleMuteCore/SettingsPane.swift", []),
        ("Sources/SimpleMuteMac/SettingsUI/", []),
        // WhatsApp has no scenario: it needs a real call.
        ("Sources/SimpleMuteCore/WhatsAppMenu.swift", []), ("Sources/SimpleMuteMac/Sync/WhatsAppControl.swift", []),

        ("Sources/SimpleMuteCore/UpdateCheck.swift", ["update"]), ("Sources/SimpleMuteMac/Updater.swift", ["update"]),
        ("Sources/SimpleMuteMac/AppInfo.swift", ["update"]), ("Tests/E2E/Runner/Update.swift", ["update"]),

        ("Sources/SimpleMuteCore/LogRedactor.swift", ["logs"]), ("Sources/SimpleMuteCore/LogRetention.swift", ["logs"]),
        ("Sources/SimpleMuteCore/LogWindow.swift", ["logs"]), ("Sources/SimpleMuteMac/Log.swift", ["logs"]),
        ("Sources/SimpleMuteMac/Diagnostics.swift", ["logs"]), ("Tests/E2E/Runner/Logs.swift", ["logs"]),

        ("Sources/SimpleMuteCore/SingleKey.swift", ["single-key", "trigger-broken"]),
        ("Sources/SimpleMuteCore/ModifierTapDetector.swift", ["single-key", "trigger-broken"]),
        ("Sources/SimpleMuteMac/SingleKeyMonitor.swift", ["single-key", "trigger-broken"]),
        ("Sources/SimpleMuteCore/ShortcutRules.swift", ["shortcut-keys", "trigger-broken"]),
        ("Sources/SimpleMuteMac/Shortcut.swift", ["shortcut-keys", "trigger-broken"]),
        ("Sources/SimpleMuteCore/TriggerHealth.swift", ["trigger-broken"]),

        ("browser-extension/", web), ("Sources/SimpleMuteBridge/", web),
        ("Sources/SimpleMuteCore/BridgeEndpoint.swift", web), ("Sources/SimpleMuteCore/BridgeProtocol.swift", web),
        ("Sources/SimpleMuteCore/BrowserSessions.swift", web),
        ("Sources/SimpleMuteCore/NativeFraming.swift", web), ("Sources/SimpleMuteMac/Sync/BrowserBridge.swift", web),
        ("Sources/SimpleMuteMac/Sync/BrowserSyncAdapter.swift", web),
        ("Sources/SimpleMuteMac/Sync/NativeHostInstaller.swift", web),
        ("Tests/E2E/meet/meet.e2e.js", ["meet"]), ("Tests/E2E/meet/fixture/meet.html", ["meet"]),
        ("Tests/E2E/meet/scaler.e2e.js", ["scaler"]), ("Tests/E2E/meet/fixture/scaler.html", ["scaler"]),
        ("Tests/E2E/meet/bosscoder.e2e.js", ["bosscoder"]), ("Tests/E2E/meet/fixture/bosscoder.html", ["bosscoder"]),
        ("Tests/E2E/meet/", web),

        ("Sources/SimpleMuteMac/Sync/ZoomControl.swift", ["zoom", "two-meetings"]),
        ("Sources/SimpleMuteMac/Sync/TeamsControl.swift", teams + ["two-meetings"]),
        ("Sources/SimpleMuteCore/TeamsSync.swift", pressed),
        ("Sources/SimpleMuteMac/Sync/MuteControlAdapter.swift", pressed),
        ("Sources/SimpleMuteMac/Sync/AXApp.swift", pressed), ("Tests/E2E/Runner/AXApp.swift", pressed),
        ("Tests/E2E/StandIn/", pressed), ("Tests/E2E/Runner/StandIn.swift", pressed),
        ("Sources/SimpleMuteMac/E2E/StandIns.swift", pressed),
    ]

    /// The scenarios for one file; nil for every one of them.
    static func scenarios(for file: String) -> [String]? {
        if file.hasSuffix(".md") { return [] }
        return rules.first { $0.path.hasSuffix("/") ? file.hasPrefix($0.path) : file == $0.path }?.scenarios
    }

    /// Reads file names from standard input, says why on standard error, and prints the
    /// scenarios to run: `all`, their names, or nothing.
    static func report() {
        var chosen = Set<String>(), everything = false, app = false, finders = false
        while let file = readLine() {
            if file.isEmpty { continue }
            let found = scenarios(for: file)
            let what = found.map { $0.isEmpty ? "nothing to run" : $0.joined(separator: " ") } ?? "everything"
            FileHandle.standardError.write(Data("  \(file): \(what)\n".utf8))
            if let found { chosen.formUnion(found) } else { everything = true }
            if file.hasPrefix("Sources/") { app = true }
            if file.hasSuffix("/ZoomControl.swift") || file.hasSuffix("/TeamsControl.swift") { finders = true }
        }
        // The stand-ins have the control these look for, whatever the real apps have by now.
        if finders { FileHandle.standardError.write(Data("  How the real app's control is found changed: that takes --real as well.\n".utf8)) }
        // Any change to the app at least has to start and mute.
        if app { chosen.insert("toggle") }
        print(everything ? "all" : Scenarios.all.map(\.name).filter(chosen.contains).joined(separator: " "))
    }
}
