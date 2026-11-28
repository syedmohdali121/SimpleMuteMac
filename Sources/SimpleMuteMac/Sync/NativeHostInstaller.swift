import AppKit
import SimpleMuteCore

/// Registers the bundled relay as a native-messaging host with each Chromium browser this
/// user has, so the SimpleMuteMac extension can reach the app. A browser only reads its own
/// folder, and only for the extension IDs listed, so nothing else can start the relay.
enum NativeHostInstaller {
    /// Extension IDs allowed to connect: the unpacked one, pinned by the `key` in its
    /// manifest. Store IDs are added when it is published.
    static let extensionIDs = ["geghhhjeichbmidiecodcecehlgndcbp"]

    /// Each browser's profile root, under ~/Library/Application Support.
    static let browsers: [(name: String, root: String)] = [
        ("Microsoft Edge", "Microsoft Edge"),
        ("Google Chrome", "Google/Chrome"),
        ("Chromium", "Chromium"),
        ("Brave", "BraveSoftware/Brave-Browser"),
        ("Arc", "Arc/User Data"),
    ]

    private static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    private static var fileName: String { BridgeEndpoint.hostName + ".json" }

    /// Writes or refreshes the manifest for every browser present, pointing at the relay in
    /// this copy of the app, so moving the app moves the host with it.
    static func install() {
        let relay = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/SimpleMuteBridge")
        guard FileManager.default.isExecutableFile(atPath: relay.path) else {
            return Log.write("bridge: no relay in the app bundle, browser hosts not registered")
        }
        let manifest: [String: Any] = [
            "name": BridgeEndpoint.hostName,
            "description": "SimpleMuteMac browser bridge",
            "path": relay.path,
            "type": "stdio",
            "allowed_origins": extensionIDs.map { "chrome-extension://\($0)/" },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return }
        var registered: [String] = []
        for browser in browsers {
            let root = support.appendingPathComponent(browser.root, isDirectory: true)
            guard FileManager.default.fileExists(atPath: root.path) else { continue }
            let folder = root.appendingPathComponent("NativeMessagingHosts", isDirectory: true)
            let file = folder.appendingPathComponent(fileName)
            if (try? Data(contentsOf: file)) == data {
                registered.append(browser.name)
                continue
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: file, options: .atomic)
                registered.append(browser.name)
            } catch {
                Log.write("bridge: cannot register with \(browser.name): \(error.localizedDescription)")
            }
        }
        Log.write("bridge: host registered with \(registered.isEmpty ? "no browser" : registered.joined(separator: ", "))")
    }

    /// Removes this app's manifest from every browser, for when browser sync is turned off.
    static func uninstall() {
        for browser in browsers {
            let file = support.appendingPathComponent(browser.root, isDirectory: true)
                .appendingPathComponent("NativeMessagingHosts/\(fileName)")
            try? FileManager.default.removeItem(at: file)
        }
    }
}

/// The browser extension's files, copied out of the app bundle to a folder that stays put
/// across updates, which is what a browser's "Load unpacked" points at.
enum BrowserExtensionFiles {
    static var folder: URL { BridgeEndpoint.directory.appendingPathComponent("BrowserExtension", isDirectory: true) }

    private static var bundled: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension", isDirectory: true)
    }

    /// Refreshes the copy when the bundled extension differs, so a browser picks up an
    /// updated extension the next time it loads it. True when the folder is ready.
    @discardableResult
    static func refresh() -> Bool {
        guard let source = bundled, FileManager.default.fileExists(atPath: source.path) else {
            Log.write("bridge: no browser extension in the app bundle")
            return false
        }
        let manifest = "manifest.json"
        if let old = try? Data(contentsOf: folder.appendingPathComponent(manifest)),
           let new = try? Data(contentsOf: source.appendingPathComponent(manifest)), old == new,
           (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == false {
            return true
        }
        let staging = BridgeEndpoint.directory.appendingPathComponent("BrowserExtension.new", isDirectory: true)
        do {
            try? FileManager.default.removeItem(at: staging)
            try FileManager.default.copyItem(at: source, to: staging)
            if FileManager.default.fileExists(atPath: folder.path) {
                _ = try FileManager.default.replaceItemAt(folder, withItemAt: staging)
            } else {
                try FileManager.default.moveItem(at: staging, to: folder)
            }
            Log.write("bridge: browser extension copied to \(folder.path)")
            return true
        } catch {
            Log.write("bridge: cannot copy the browser extension: \(error.localizedDescription)")
            return false
        }
    }
}

extension BrowserExtensionFiles {
    /// Copies the extension out, selects its folder in Finder and puts its path on the
    /// clipboard, ready for the browser's "Load unpacked" dialog (⌘⇧G pastes a path).
    static func reveal() {
        guard refresh() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(folder.path, forType: .string)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}
