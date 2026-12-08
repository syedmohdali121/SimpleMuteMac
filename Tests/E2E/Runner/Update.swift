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
        guard let cdhash = UpdateCheck.codeDirectoryHash(of: newer) else { throw E2EError("cannot read the new build's CDHash") }
        let manifest = UpdateManifest(version: "99.0.0", build: 9999, zip: zipName, size: good.count,
                                      sha256: SHA256.hash(data: good).map { String(format: "%02x", $0) }.joined(),
                                      minimumSystem: "13.0", cdhash: cdhash)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try manifestData.write(to: feed.appendingPathComponent("update.json"))

        let port = 18000 + Int(getpid() % 2000)
        let base = "http://127.0.0.1:\(port)"
        // Laid out as GitHub serves a release's files: the newest release's under
        // latest/download/, each release's under download/<tag>/. Links, so the files below
        // can be swapped in place for each case.
        for (folder, name) in [("latest/download", "update.json"), ("latest/download", "update.json.sig"),
                               ("download/v99.0.0", zipName)] {
            let dir = feed.appendingPathComponent(folder, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.createSymbolicLink(atPath: dir.appendingPathComponent(name).path, withDestinationPath: "../../\(name)")
        }
        let http = Process()
        http.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        http.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", feed.path]
        http.standardOutput = FileHandle.nullDevice
        http.standardError = FileHandle.nullDevice
        try http.run()
        server = http
        guard waitFor(10, { (try? Data(contentsOf: URL(string: "\(base)/latest/download/update.json")!)) != nil }) else {
            throw E2EError("the local release feed did not come up")
        }

        // The copy under test, trusting only this run's key and reading only this feed.
        if let pid = try? Hook.state().pid { _ = AppProcess.signal(pid, SIGTERM) }
        let env = ["SIMPLEMUTE_UPDATE_RELEASES": base,
                   "SIMPLEMUTE_UPDATE_KEY": key.publicKey.rawRepresentation.base64EncodedString()]
        var state = try AppProcess.launch(installed.path, env: env)
        var pid = state.pid
        c.expect(state.raw["version"] as? String == oldVersion, "the copy under test is not \(oldVersion ?? "?")")
        let onDisk = { plistValue(installed, "CFBundleShortVersionString") ?? "?" }

        func check(_ what: String) throws -> Hook.State {
            _ = try Hook.send(["do": "checkUpdate"])
            guard let done = wait(30, { () -> Hook.State? in
                guard let s = try? Hook.state(), ["ready", "failed", "upToDate", "needsNewerSystem"].contains(s.update) else { return nil }
                return s
            }) else { throw E2EError("\(what): the check did not finish") }
            return done
        }

        /// Why the install was refused, or nil once the app has quit to install.
        func install(_ fail: String? = nil) throws -> String? {
            var command: [String: Any] = ["do": "installUpdate"]
            if let fail { command["fail"] = fail }
            _ = try? Hook.send(command)
            let before = pid
            guard let outcome = wait(30, { () -> String?? in
                if Darwin.kill(before, 0) != 0 { return .some(nil) }
                guard let s = try? Hook.state(), s.pid == before, !s.installProblem.isEmpty else { return nil }
                return .some(s.installProblem)
            }) else { throw E2EError("the install neither finished nor quit the app") }
            return outcome
        }

        /// The app opened again after quitting to install.
        func relaunched() -> Hook.State? {
            let before = pid
            let s = wait(40, { () -> Hook.State? in
                guard let s = try? Hook.state(), s.pid != before else { return nil }
                return s
            })
            if let s { pid = s.pid }
            return s
        }

        func zips() -> [String] {
            (FileManager.default.enumerator(atPath: Updates.folder.path)?.allObjects as? [String] ?? []).filter { $0.hasSuffix(".zip") }
        }

        // A signature from another key: refused before anything is downloaded.
        try Data(Curve25519.Signing.PrivateKey().signature(for: manifestData)).write(to: feed.appendingPathComponent("update.json.sig"))
        state = try check("bad signature")
        c.expect(state.update == "failed" && state.updateDetail.contains("signature"),
                 "a manifest signed with another key was not refused: \(state.updateDetail)")
        c.expect(zips().isEmpty, "with a bad signature, the zip was downloaded anyway")

        // The right signature, a zip changed after signing (same size): refused.
        try Data(key.signature(for: manifestData)).write(to: feed.appendingPathComponent("update.json.sig"))
        var tampered = good
        tampered[tampered.count / 2] ^= 0xFF
        try tampered.write(to: zip)
        state = try check("tampered zip")
        c.expect(state.update == "failed" && state.updateDetail.contains("does not match"),
                 "a zip changed after signing was not refused: \(state.updateDetail)")
        c.expect(zips().isEmpty, "the rejected zip was left behind")

        // A zip the manifest does sign for, holding another ad-hoc-signed app at the same
        // version: refused at unpack, because its code is not the code that was signed.
        let other = work.appendingPathComponent("other/SimpleMuteMac.app")
        try fm.createDirectory(at: other.deletingLastPathComponent(), withIntermediateDirectories: true)
        try tool("/usr/bin/ditto", [newer.path, other.path])
        try Data("not what was signed".utf8).write(to: other.appendingPathComponent("Contents/Resources/extra.txt"))
        try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "io.github.syedmohdali121.simplemutemac", other.path])
        try fm.removeItem(at: zip)
        try tool("/usr/bin/ditto", ["-c", "-k", "--keepParent", other.path, zip.path])
        let otherZip = try Data(contentsOf: zip)
        let otherManifest = try encoder.encode(UpdateManifest(
            version: "99.0.0", build: 9999, zip: zipName, size: otherZip.count,
            sha256: SHA256.hash(data: otherZip).map { String(format: "%02x", $0) }.joined(),
            minimumSystem: "13.0", cdhash: cdhash))
        try otherManifest.write(to: feed.appendingPathComponent("update.json"))
        try Data(key.signature(for: otherManifest)).write(to: feed.appendingPathComponent("update.json.sig"))
        state = try check("other app in a signed zip")
        c.expect(state.update == "failed" && state.updateDetail.contains("not the signed"),
                 "a signed zip holding other code was not refused at unpack: \(state.updateDetail)")
        try manifestData.write(to: feed.appendingPathComponent("update.json"))
        try Data(key.signature(for: manifestData)).write(to: feed.appendingPathComponent("update.json.sig"))

        // The real thing: ready, and the icon shows a badge until a menu has shown it.
        try good.write(to: zip)
        state = try check("good update")
        c.expect(state.update == "ready", "a correctly signed update is not ready: \(state.updateDetail)")
        c.expect(state.updateBadge && state.visible, "an update is ready, yet the icon shows no badge")
        _ = try Hook.send(["do": "menuOpened"])
        state = try c.state
        c.expect(!state.updateBadge, "the menu offered the update, yet the badge stays")

        // Not while muted: the restart would lift the mute.
        try Hook.menu()
        c.expect(waitFor(2) { (try? Hook.state().muted) == true }, "could not mute with nothing listening")
        var problem = try install()
        c.expect(problem?.contains("Unmute") == true, "installed while muted: \(problem ?? "it quit")")
        try Hook.menu()
        c.expect(waitFor(2) { (try? Hook.state().muted) == false }, "could not unmute")

        // Never during a call.
        let mic = try c.startCall()
        problem = try install()
        c.expect(problem?.contains("microphone") == true, "installed during a call on \(mic): \(problem ?? "it quit")")
        c.endCall()
        c.expect(waitFor(10) { (try? Hook.state().inputActive) == false }, "the call did not end")
        // Capture stopping is not yet the call over: refused for the app's call-end grace.
        problem = try install()
        c.expect(problem?.contains("microphone") == true, "installed the moment capture stopped: \(problem ?? "it quit")")
        Thread.sleep(forTimeInterval: 6)

        // A call that starts while the update is being copied in: refused at the second look,
        // the copy removed, the update still on offer.
        problem = try install("lateBlock")
        c.expect(problem?.contains("microphone") == true, "a call starting mid-install did not stop it: \(problem ?? "it quit")")
        c.expect(onDisk() == oldVersion, "after a late refusal the app on disk is \(onDisk())")
        c.expect(leftovers(installedFolder).isEmpty, "a late refusal left \(leftovers(installedFolder))")
        c.expect((try? Hook.state().update) == "ready", "after a late refusal the update is no longer ready")

        // The downloaded app replaced by another, validly ad-hoc-signed one with the same
        // version: refused, because it is not the code the manifest was signed for.
        let stagedApps = (FileManager.default.enumerator(atPath: Updates.folder.path)?.allObjects as? [String] ?? [])
            .filter { $0.hasSuffix("unpacked/SimpleMuteMac.app") }
        if let stagedApp = stagedApps.first.map({ Updates.folder.appendingPathComponent($0) }) {
            try Data("not what was signed".utf8).write(to: stagedApp.appendingPathComponent("Contents/Resources/extra.txt"))
            try tool("/usr/bin/codesign", ["--force", "--sign", "-", "--identifier", "io.github.syedmohdali121.simplemutemac", stagedApp.path])
            problem = try install()
            c.expect(problem?.contains("not the signed") == true, "a swapped staged app was installed: \(problem ?? "it quit")")
            c.expect(onDisk() == oldVersion, "after refusing a swapped app, the app on disk is \(onDisk())")
            state = try check("after the swapped app")
            c.expect(state.update == "ready", "the update was not downloaded again: \(state.updateDetail)")
        } else {
            c.expect(false, "no downloaded app found under \(Updates.folder.path)")
        }

        // A failure right after the swap: the running version is put back at once.
        problem = try install("swap")
        c.expect(problem?.contains("put back") == true, "a failed install did not say it rolled back: \(problem ?? "it quit")")
        c.expect(onDisk() == oldVersion, "after a failed install the app on disk is \(onDisk())")
        c.expect(leftovers(installedFolder).isEmpty, "a failed install left \(leftovers(installedFolder))")
        state = try check("after the failed swap")
        c.expect(state.update == "ready", "the update is not ready again: \(state.updateDetail)")

        // The new version never starts: the helper puts the old one back and opens it.
        problem = try install("launch")
        c.expect(problem == nil, "the install was refused: \(problem ?? "")")
        if let back = relaunched() {
            c.expect(back.raw["version"] as? String == oldVersion, "after a launch failure, \(back.raw["version"] ?? "?") runs")
            c.expect(back.update == "failed" && back.updateDetail.contains("did not start"),
                     "the restored version does not say the update did not start: \(back.updateDetail)")
        } else {
            c.expect(false, "after the new version failed to start, the old one did not come back")
        }
        c.expect(onDisk() == oldVersion, "after a launch failure the app on disk is \(onDisk())")
        c.expect(waitFor(5) { leftovers(installedFolder).isEmpty }, "a launch failure left \(leftovers(installedFolder))")
        state = try check("after the launch failure")
        c.expect(state.update == "ready", "the update is not ready again: \(state.updateDetail)")

        // The new version opens but never says it started: the helper stops it, puts the old
        // one back and opens that.
        let beforeSilent = pid
        problem = try install("silent")
        c.expect(problem == nil, "the install was refused: \(problem ?? "")")
        var silentPid: pid_t = 0
        let back = wait(60, { () -> Hook.State? in
            guard let s = try? Hook.state(), s.pid != beforeSilent else { return nil }
            if s.raw["version"] as? String == "99.0.0" { silentPid = s.pid; return nil }
            return s
        })
        if let back {
            pid = back.pid
            c.expect(silentPid != 0, "the silent new version was never seen running")
            c.expect(silentPid == 0 || Darwin.kill(silentPid, 0) != 0, "the silent new version was left running")
            c.expect(back.raw["version"] as? String == oldVersion, "after a silent start, \(back.raw["version"] ?? "?") runs")
            c.expect(back.update == "failed" && back.updateDetail.contains("did not start"),
                     "the restored version does not say the update did not start: \(back.updateDetail)")
        } else {
            c.expect(false, "after the new version never confirmed, the old one did not come back")
        }
        c.expect(onDisk() == oldVersion, "after a silent start the app on disk is \(onDisk())")
        c.expect(waitFor(5) { leftovers(installedFolder).isEmpty }, "a silent start left \(leftovers(installedFolder))")
        state = try check("after the silent start")
        c.expect(state.update == "ready", "the update is not ready again: \(state.updateDetail)")

        // Installed: the app quits and comes back as 99.0.0, from the same place.
        problem = try install()
        c.expect(problem == nil, "the install was refused: \(problem ?? "")")
        guard let updated = relaunched() else { return c.expect(false, "the updated app did not come back") }
        c.expect(updated.raw["version"] as? String == "99.0.0" && updated.raw["build"] as? String == "9999",
                 "relaunched as \(updated.raw["version"] ?? "?") (\(updated.raw["build"] ?? "?")), not 99.0.0 (9999)")
        let path = (updated.raw["bundle"] as? String).map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
        c.expect(path == installed.resolvingSymlinksInPath().path, "relaunched from \(path ?? "?"), not where it was installed")
        c.expect(updated.raw["updatedFrom"] as? String == oldVersion, "the new version does not know it was updated")
        Thread.sleep(forTimeInterval: 1)
        c.expect(onDisk() == "99.0.0", "the app on disk is \(onDisk())")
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
