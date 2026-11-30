import CryptoKit
import Darwin
import Foundation
import SimpleMuteCore

/// The updater against a release served from this Mac: a copy of the e2e build stamped as a
/// newer version, signed with a key made for the run, which only an e2e build launched with
/// it trusts. The app under test is a copy in a temporary folder, so installing replaces
/// that copy and never `dist/`.
extension Scenarios {
    static func update(_ c: Context) throws {
        let fm = FileManager.default
        let work = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("simplemute-e2e-update-\(getpid())", isDirectory: true)
        try? fm.removeItem(at: work)
        try? fm.removeItem(at: Updates.folder)
        let feed = work.appendingPathComponent("feed", isDirectory: true)
        let installedFolder = work.appendingPathComponent("installed", isDirectory: true)
        let installed = installedFolder.appendingPathComponent("SimpleMuteMac.app")
        let newer = work.appendingPathComponent("newer/SimpleMuteMac.app")
        try fm.createDirectory(at: feed, withIntermediateDirectories: true)
        try fm.createDirectory(at: installedFolder, withIntermediateDirectories: true)
        try fm.createDirectory(at: newer.deletingLastPathComponent(), withIntermediateDirectories: true)
        var server: Process?
        defer {
            if let pid = try? Hook.state().pid { _ = AppProcess.signal(pid, SIGTERM) }
            server?.terminate()
            try? fm.removeItem(at: work)
            _ = try? AppProcess.launch()
        }

        // The release: this build, as 99.0.0 (build 9999), zipped as release.yml zips it.
        try tool("/usr/bin/ditto", [AppProcess.bundle, installed.path])
        try tool("/usr/bin/ditto", [AppProcess.bundle, newer.path])
        let oldVersion = plistValue(installed, "CFBundleShortVersionString")
        for (key, value) in [("CFBundleShortVersionString", "99.0.0"), ("CFBundleVersion", "9999")] {
            try tool("/usr/libexec/PlistBuddy", ["-c", "Set :\(key) \(value)", newer.appendingPathComponent("Contents/Info.plist").path])
        }
        try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "io.github.syedmohdali121.simplemutemac", newer.path])
        let zipName = "SimpleMuteMac-99.0.0-9999.zip"
        let zip = feed.appendingPathComponent(zipName)
        try tool("/usr/bin/ditto", ["-c", "-k", "--keepParent", newer.path, zip.path])
        let good = try Data(contentsOf: zip)
        let key = Curve25519.Signing.PrivateKey()
        let manifest = UpdateManifest(version: "99.0.0", build: 9999, zip: zipName, size: good.count,
                                      sha256: SHA256.hash(data: good).map { String(format: "%02x", $0) }.joined(),
                                      minimumSystem: "13.0")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: feed.appendingPathComponent("update.json"))

        let port = 18000 + Int(getpid() % 2000)
        let base = "http://127.0.0.1:\(port)"
        let latest: [String: Any] = [
            "tag_name": "v99.0.0", "html_url": "https://github.com/syedmohdali121/SimpleMuteMac/releases/tag/v99.0.0",
            "draft": false, "prerelease": false,
            "assets": ["update.json", "update.json.sig", zipName].map { ["name": $0, "browser_download_url": "\(base)/\($0)"] },
        ]
        try JSONSerialization.data(withJSONObject: latest).write(to: feed.appendingPathComponent("latest.json"))
        let http = Process()
        http.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        http.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", feed.path]
        http.standardOutput = FileHandle.nullDevice
        http.standardError = FileHandle.nullDevice
        try http.run()
        server = http
        guard waitFor(10, { (try? Data(contentsOf: URL(string: "\(base)/latest.json")!)) != nil }) else {
            throw E2EError("the local release feed did not come up")
        }

        // The copy under test, trusting only this run's key and reading only this feed.
        if let pid = try? Hook.state().pid { _ = AppProcess.signal(pid, SIGTERM) }
        let env = ["SIMPLEMUTE_UPDATE_FEED": "\(base)/latest.json",
                   "SIMPLEMUTE_UPDATE_KEY": key.publicKey.rawRepresentation.base64EncodedString()]
        var state = try AppProcess.launch(installed.path, env: env)
        let oldPid = state.pid
        c.expect(state.raw["version"] as? String == oldVersion, "the copy under test is not \(oldVersion ?? "?")")

        func check(_ what: String) throws -> Hook.State {
            _ = try Hook.send(["do": "checkUpdate"])
            guard let done = wait(30, { () -> Hook.State? in
                guard let s = try? Hook.state(), ["ready", "failed", "upToDate", "needsNewerSystem"].contains(s.update) else { return nil }
                return s
            }) else { throw E2EError("\(what): the check did not finish") }
            return done
        }

        // A signature from another key: refused before anything is downloaded.
        try Data(Curve25519.Signing.PrivateKey().signature(for: manifestData)).write(to: feed.appendingPathComponent("update.json.sig"))
        state = try check("bad signature")
        c.expect(state.update == "failed" && state.updateDetail.contains("signature"),
                 "a manifest signed with another key was not refused: \(state.updateDetail)")
        c.expect(!fm.fileExists(atPath: Updates.folder.appendingPathComponent(zipName).path),
                 "with a bad signature, the zip was downloaded anyway")

        // The right signature, a zip changed after signing (same size): refused.
        try Data(key.signature(for: manifestData)).write(to: feed.appendingPathComponent("update.json.sig"))
        var tampered = good
        tampered[tampered.count / 2] ^= 0xFF
        try tampered.write(to: zip)
        state = try check("tampered zip")
        c.expect(state.update == "failed" && state.updateDetail.contains("does not match"),
                 "a zip changed after signing was not refused: \(state.updateDetail)")

        // The real thing: ready, and the icon shows a badge until the menu has been seen.
        try good.write(to: zip)
        state = try check("good update")
        c.expect(state.update == "ready", "a correctly signed update is not ready: \(state.updateDetail)")
        c.expect(state.updateBadge && state.visible, "an update is ready, yet the icon shows no badge")
        _ = try Hook.send(["do": "menuOpened"])
        state = try c.state
        c.expect(!state.updateBadge, "the menu was opened, yet the update badge stays")

        // Never during a call.
        let mic = try c.startCall()
        state = try Hook.send(["do": "installUpdate"])
        c.expect(!state.installProblem.isEmpty, "installed during a call on \(mic)")
        Thread.sleep(forTimeInterval: 1)
        c.expect((try? Hook.state().pid) == oldPid, "the app quit to install during a call")
        c.endCall()
        c.expect(waitFor(10) { (try? Hook.state().inputActive) == false }, "the call did not end")

        // A failure after the swap: the running version is put back.
        state = try Hook.send(["do": "installUpdate", "fail": true])
        c.expect(state.installProblem.contains("put back"), "a failed install did not say it rolled back: \(state.installProblem)")
        c.expect(plistValue(installed, "CFBundleShortVersionString") == oldVersion,
                 "after a failed install the app on disk is \(plistValue(installed, "CFBundleShortVersionString") ?? "?")")
        c.expect(leftovers(installedFolder).isEmpty, "a failed install left \(leftovers(installedFolder))")
        c.expect((try? Hook.state().pid) == oldPid, "the app quit after a failed install")

        // Installed: the app quits and comes back as 99.0.0, from the same place.
        state = try check("after the failed install")
        c.expect(state.update == "ready", "the update is not ready again: \(state.updateDetail)")
        state = try Hook.send(["do": "installUpdate"])
        c.expect(state.installProblem.isEmpty, "the install was refused: \(state.installProblem)")
        c.expect(waitFor(10) { Darwin.kill(oldPid, 0) != 0 }, "the app did not quit to install")
        guard let relaunched = wait(20, { () -> Hook.State? in
            guard let s = try? Hook.state(), s.pid != oldPid else { return nil }
            return s
        }) else { return c.expect(false, "the updated app did not come back") }
        c.expect(relaunched.raw["version"] as? String == "99.0.0" && relaunched.raw["build"] as? String == "9999",
                 "relaunched as \(relaunched.raw["version"] ?? "?") (\(relaunched.raw["build"] ?? "?")), not 99.0.0 (9999)")
        let path = (relaunched.raw["bundle"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        c.expect(path == installed.resolvingSymlinksInPath().path, "relaunched from \(path ?? "?"), not where it was installed")
        c.expect(relaunched.raw["updatedFrom"] as? String == oldVersion, "the new version does not know it was updated")
        c.expect(leftovers(installedFolder).isEmpty, "the install left \(leftovers(installedFolder))")
        c.expect(!fm.fileExists(atPath: Updates.folder.path), "the downloaded update was not cleaned up")
    }

    private enum Updates {
        static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SimpleMuteMac/Updates", isDirectory: true)
    }

    private static func plistValue(_ app: URL, _ key: String) -> String? {
        NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?[key] as? String
    }

    /// Anything besides the app in its folder: a half-done swap.
    private static func leftovers(_ folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0 != "SimpleMuteMac.app" }
    }

    private static func tool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw E2EError("\(URL(fileURLWithPath: path).lastPathComponent) \(arguments.first ?? "") failed")
        }
    }
}
