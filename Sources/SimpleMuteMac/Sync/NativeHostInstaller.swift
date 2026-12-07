import AppKit
import SimpleMuteCore

/// Registers the bundled relay as a native-messaging host with each Chromium browser this
/// user has, so the SimpleMuteMac extension can reach the app. A browser only reads its own
/// folder, and only for the extension IDs listed, so nothing else can start the relay.
enum NativeHostInstaller {
    /// Each browser's profile root, under ~/Library/Application Support, and its bundle ID.
    static let browsers: [(name: String, root: String, bundleID: String)] = [
        ("Microsoft Edge", "Microsoft Edge", "com.microsoft.edgemac"),
        ("Google Chrome", "Google/Chrome", "com.google.Chrome"),
        ("Chromium", "Chromium", "org.chromium.Chromium"),
        ("Brave", "BraveSoftware/Brave-Browser", "com.brave.Browser"),
    ]

    /// Browsers no longer supported: a host an earlier version registered there is removed,
    /// so the extension stops reaching the app from them. Arc, from 1.2.0: no longer
    /// actively developed.
    static let retired: [(name: String, root: String)] = [("Arc", "Arc/User Data")]

    /// Whether `bundleID` is one of the browsers above.
    static func isBrowser(_ bundleID: String?) -> Bool {
        browsers.contains { $0.bundleID == bundleID }
    }

    private static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
    }

    private static var fileName: String { BridgeEndpoint.hostName + ".json" }

    /// Writes or refreshes the manifest for every browser present, pointing at the relay in
    /// this copy of the app, so moving the app moves the host with it. Returns the retired
    /// browsers whose host it removed, which only happens once.
    @discardableResult
    static func install() -> [String] {
        // The end-to-end harness brings its own browser and manifest: the user's browsers
        // stay registered with the real app.
        guard !TestHook.isActive else {
            Log.write("bridge: e2e run, browser hosts left alone")
            return []
        }
        let relay = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/SimpleMuteBridge")
        guard FileManager.default.isExecutableFile(atPath: relay.path) else {
            Log.write("bridge: no relay in the app bundle, browser hosts not registered")
            return []
        }
        let manifest: [String: Any] = [
            "name": BridgeEndpoint.hostName,
            "description": "SimpleMuteMac browser bridge",
            "path": relay.path,
            "type": "stdio",
            "allowed_origins": BridgeEndpoint.extensionIDs.map { "chrome-extension://\($0)/" },
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest,
                                                     options: [.prettyPrinted, .sortedKeys]) else { return [] }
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
                Log.write("bridge: cannot register with \(browser.name): \(error.localizedDescription)", level: .error, console: "the browser bridge could not be registered with a browser")
            }
        }
        Log.write("bridge: host registered with \(registered.isEmpty ? "no browser" : registered.joined(separator: ", "))")
        return removeRetired()
    }

    /// Removes this app's manifest from the retired browsers, where an earlier version left it,
    /// and returns their names. A retired folder that leads to a supported browser's (through
    /// a symlink) is left alone: removing it would unregister that browser.
    private static func removeRetired() -> [String] {
        let supported = Set(browsers.map { manifest(in: $0.root).resolvingSymlinksInPath().path })
        var removed: [String] = []
        for browser in retired {
            let file = manifest(in: browser.root)
            guard FileManager.default.fileExists(atPath: file.path),
                  !supported.contains(file.resolvingSymlinksInPath().path) else { continue }
            do {
                try FileManager.default.removeItem(at: file)
                removed.append(browser.name)
                Log.write("bridge: host removed from \(browser.name), no longer supported")
            } catch {
                Log.write("bridge: cannot remove the host from \(browser.name): \(error.localizedDescription)", level: .error)
            }
        }
        return removed
    }

    private static func manifest(in root: String) -> URL {
        support.appendingPathComponent(root, isDirectory: true)
            .appendingPathComponent("NativeMessagingHosts/\(fileName)")
    }

    /// Removes this app's manifest from every browser, for when browser sync is turned off.
    static func uninstall() {
        guard !TestHook.isActive else { return }
        for root in browsers.map(\.root) + retired.map(\.root) {
            try? FileManager.default.removeItem(at: manifest(in: root))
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

    /// Every file under `root` by relative path, or nil when it cannot be read.
    private static func contents(of root: URL) -> [String: Data]? {
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        else { return nil }
        var files: [String: Data] = [:]
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
            guard let data = try? Data(contentsOf: url) else { return nil }
            files[String(url.path.dropFirst(root.path.count))] = data
        }
        return files
    }

    /// Refreshes the copy when the bundled extension differs, so a browser picks up an
    /// updated extension the next time it loads it. True when the folder is ready.
    @discardableResult
    static func refresh() -> Bool {
        guard !TestHook.isActive else { return false }
        guard let source = bundled, FileManager.default.fileExists(atPath: source.path) else {
            Log.write("bridge: no browser extension in the app bundle")
            return false
        }
        // Every file compared, not just the manifest: a fix to a script alone is an update.
        if let installed = contents(of: folder), installed == contents(of: source) { return true }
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
            Log.write("bridge: cannot copy the browser extension: \(error.localizedDescription)", level: .error, console: "the browser extension could not be copied")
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
