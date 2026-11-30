import AppKit
import Darwin
import SimpleMuteCore

/// Finds a newer release, fetches and checks it, and installs it when asked.
///
/// Trust comes from the release's `update.json`, signed with the project's update key. The
/// app takes nothing from GitHub's answer but where to download from, and installs only a
/// zip whose size and SHA-256 the signed manifest names, unpacked to this app at the
/// version it promised. Installing quits and relaunches, so it happens only on a click and
/// never while a microphone is in use.
///
/// Its state is only touched on the main thread; the network and file work hops back to it.
final class Updater: @unchecked Sendable {
    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case downloading(version: String, fraction: Double)
        case ready(version: String)
        case installing
        case needsNewerSystem(version: String, system: String)
        case failed(String)

        var name: String {
            switch self {
            case .idle: return "idle"
            case .checking: return "checking"
            case .upToDate: return "upToDate"
            case .downloading: return "downloading"
            case .ready: return "ready"
            case .installing: return "installing"
            case .needsNewerSystem: return "needsNewerSystem"
            case .failed: return "failed"
            }
        }

        /// A check or a download is under way, or an update waits for its click.
        var isBusy: Bool {
            switch self {
            case .checking, .downloading, .ready, .installing: return true
            default: return false
            }
        }
    }

    /// After an update: from which version, and whether macOS forgot a permission on the way.
    struct Updated: Equatable {
        let from: String
        let to: String
        let lostAccessibility: Bool
        let lostInputMonitoring: Bool
        var lostPermission: Bool { lostAccessibility || lostInputMonitoring }
    }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onChange?() } }
    }
    /// The page of the release found, for its notes.
    private(set) var releasePage: URL?
    var onChange: (() -> Void)?
    /// Installing quits the app: never while this says a microphone is in use.
    var microphoneInUse: () -> Bool = { true }

    static let releasesPage = AppInfo.repository.appendingPathComponent("releases")
    static let bundleIdentifier = "io.github.syedmohdali121.simplemutemac"
    private static let appName = "SimpleMuteMac.app"

    /// Where releases are read from, and the key their manifests must be signed with.
    private struct Source {
        let feed: URL
        let key: Data
        let allowsLoopback: Bool
    }

    private static let source: Source = {
        #if E2E
        // The harness serves its own release from this Mac, signed with a key it made for
        // the run. Only an e2e build launched by the harness looks anywhere else.
        let env = ProcessInfo.processInfo.environment
        if TestHook.isActive, let feed = env["SIMPLEMUTE_UPDATE_FEED"].flatMap(URL.init(string:)),
           let key = env["SIMPLEMUTE_UPDATE_KEY"].flatMap({ Data(base64Encoded: $0) }) {
            return Source(feed: feed, key: key, allowsLoopback: true)
        }
        #endif
        return Source(
            feed: URL(string: "https://api.github.com/repos/syedmohdali121/SimpleMuteMac/releases/latest")!,
            // ReleaseUtils/make-update-key.swift; the private half signs releases in release.yml.
            key: Data(base64Encoded: "zrz2gjESvEqCZxZ4dY4sDtQiDuXR7Fqrd0Zx+t3b/2w=")!,
            allowsLoopback: false)
    }()

    /// Downloads and unpacked updates; emptied before each download and after an install.
    static let staging = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SimpleMuteMac/Updates", isDirectory: true)

    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // Every check asks again: a cached answer could be an older release, or its signature.
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 10 * 60
        config.httpAdditionalHeaders = ["User-Agent": "SimpleMuteMac/\(AppInfo.version)"]
        return URLSession(configuration: config)
    }()

    private struct Staged {
        let app: URL
        let manifest: UpdateManifest
    }

    private var staged: Staged?
    private var timer: Timer?
    private let launched = Date()
    /// The last check this run, whatever it found. Only "up to date" is remembered across
    /// launches, so an update found and not installed is looked for again after a relaunch.
    private var lastAttempt: Date?
    /// The version whose badge the menu has already shown.
    private var seenVersion: String?

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Timers do not count time asleep: worked out again from the clock.
            self?.schedule()
        }
    }

    // MARK: - Checking

    /// `manual`: from Check Now, rather than the daily check.
    func check(manual: Bool) {
        guard !phase.isBusy else { return }
        Log.write("updates: checking (\(manual ? "asked" : "daily"))")
        phase = .checking
        lastAttempt = Date()
        timer?.invalidate()
        timer = nil
        Task { await self.run() }
    }

    private func run() async {
        let outcome: Phase
        do {
            outcome = try await findAndFetch()
        } catch {
            outcome = .failed(Self.describe(error))
        }
        await MainActor.run {
            self.phase = outcome
            if outcome == .upToDate, !TestHook.isActive { Settings.lastUpdateCheck = Date() }
            Log.write("updates: \(outcome.name)" + (outcome == .upToDate ? "" : " \(outcome)"))
            self.schedule()
        }
    }

    private func findAndFetch() async throws -> Phase {
        guard let current = AppVersion(AppInfo.version, build: Int(AppInfo.build) ?? -1) else {
            throw Failure("This copy has no version to compare (\(AppInfo.versionString)).")
        }
        let source = Self.source
        let feed = try await fetch(source.feed, limit: 1 << 20, accept: "application/vnd.github+json")
        guard let release = UpdateCheck.release(from: feed, allowsLoopback: source.allowsLoopback) else {
            throw Failure("GitHub's answer could not be read.")
        }
        await MainActor.run { self.releasePage = release.page }
        guard let manifestURL = release.assets[UpdateCheck.manifestName],
              let signatureURL = release.assets[UpdateCheck.signatureName] else {
            throw Failure("The latest release (\(release.tag)) cannot be installed from here.")
        }
        let manifestData = try await fetch(manifestURL, limit: 64 * 1024)
        let signature = try await fetch(signatureURL, limit: 1024)
        guard let manifest = UpdateCheck.manifest(manifestData, signature: signature, publicKey: source.key) else {
            throw Failure("The update's signature did not verify, so it was not downloaded.")
        }
        switch UpdateCheck.verdict(manifest, current: current, system: ProcessInfo.processInfo.operatingSystemVersion) {
        case .notNewer:
            return .upToDate
        case .needsNewerSystem(let system):
            return .needsNewerSystem(version: manifest.version, system: system)
        case .invalid(let why):
            throw Failure("The update could not be used: \(why).")
        case .install:
            break
        }
        guard let zipURL = release.assets[manifest.zip] else {
            throw Failure("The release has no \(manifest.zip).")
        }

        try? FileManager.default.removeItem(at: Self.staging)
        try FileManager.default.createDirectory(at: Self.staging, withIntermediateDirectories: true)
        let version = manifest.version
        await MainActor.run { self.phase = .downloading(version: version, fraction: 0) }
        let zip = try await download(zipURL, to: Self.staging.appendingPathComponent(manifest.zip),
                                     limit: manifest.size) { fraction in
            DispatchQueue.main.async {
                guard case .downloading(version, let shown) = self.phase, fraction - shown >= 0.01 else { return }
                self.phase = .downloading(version: version, fraction: fraction)
            }
        }
        let data = try Data(contentsOf: zip, options: .alwaysMapped)
        guard UpdateCheck.matches(data, manifest) else {
            throw Failure("The download does not match the signed update, so it was thrown away.")
        }
        let app = try Self.unpack(zip, manifest)
        await MainActor.run {
            self.staged = Staged(app: app, manifest: manifest)
            self.seenVersion = nil
        }
        return .ready(version: manifest.version)
    }

    private func fetch(_ url: URL, limit: Int, accept: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure("GitHub answered HTTP \(status).") }
        guard data.count <= limit else { throw Failure("GitHub's answer was unexpectedly large.") }
        return data
    }

    /// The file at `destination`, at most `limit` bytes; anything longer is stopped.
    private func download(_ url: URL, to destination: URL, limit: Int,
                          progress: @escaping (Double) -> Void) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            var observation: NSKeyValueObservation?
            let task = session.downloadTask(with: url) { file, response, error in
                observation?.invalidate()
                if let error { return continuation.resume(throwing: error) }
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard let file, status == 200 else {
                    return continuation.resume(throwing: Failure("The download failed (HTTP \(status))."))
                }
                // The temporary file goes as soon as this returns.
                do {
                    try FileManager.default.moveItem(at: file, to: destination)
                    continuation.resume(returning: destination)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            observation = task.progress.observe(\.fractionCompleted) { [weak task] value, _ in
                if let task, task.countOfBytesReceived > Int64(limit) { task.cancel() }
                progress(value.fractionCompleted)
            }
            task.resume()
        }
    }

    /// Unpacked next to the zip, and checked: this app, at the promised version, with its
    /// code signature intact.
    private static func unpack(_ zip: URL, _ manifest: UpdateManifest) throws -> URL {
        let folder = staging.appendingPathComponent("unpacked", isDirectory: true)
        try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, folder.path], "The update could not be unpacked.")
        let items = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        guard items == [appName] else { throw Failure("The update holds something other than the app.") }
        let app = folder.appendingPathComponent(appName, isDirectory: true)
        try verify(app, manifest)
        return app
    }

    private static func verify(_ app: URL, _ manifest: UpdateManifest) throws {
        let values = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw Failure("The update is not an app.")
        }
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard UpdateCheck.bundleMatches(identifier: info?["CFBundleIdentifier"] as? String,
                                        version: info?["CFBundleShortVersionString"] as? String,
                                        build: info?["CFBundleVersion"] as? String,
                                        expectedIdentifier: bundleIdentifier, manifest: manifest) else {
            throw Failure("The update is not SimpleMuteMac \(manifest.version).")
        }
        try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path],
                    "The update's code signature is broken.")
    }

    // MARK: - Schedule

    /// The next daily check, if automatic checks are on and nothing is under way.
    func schedule() {
        timer?.invalidate()
        timer = nil
        // The harness checks when it says so, and never against the real releases.
        guard Settings.autoCheckUpdates, !TestHook.isActive, !phase.isBusy else { return }
        let last = [Settings.lastUpdateCheck, lastAttempt].compactMap { $0 }.max()
        let due = UpdateCheck.nextCheck(lastCheck: last, launched: launched)
        let timer = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            self?.check(manual: false)
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - The menu's badge

    /// An update is ready and the menu has not shown it yet.
    var badge: Bool {
        guard case .ready(let version) = phase else { return false }
        return seenVersion != version
    }

    func menuSeen() {
        if case .ready(let version) = phase { seenVersion = version }
    }

    // MARK: - Installing

    /// Swaps the update in and quits, to be opened again by a helper. nil once on the way
    /// out; otherwise why not (also shown in About).
    @discardableResult
    func install(simulateFailure: Bool = false) -> String? {
        guard case .ready = phase, let staged else { return "No update is ready." }
        guard UpdateCheck.mayInstall(microphoneInUse: microphoneInUse()) else {
            return "A microphone is in use. Install once the call is over."
        }
        phase = .installing
        do {
            try replaceRunningApp(with: staged, simulateFailure: simulateFailure)
        } catch {
            let message = Self.describe(error)
            Log.write("updates: install failed: \(message)")
            phase = .failed(message)
            return message
        }
        Settings.pendingUpdate = Settings.PendingUpdate(
            version: staged.manifest.version, build: staged.manifest.build, from: AppInfo.version,
            hadAccessibility: AX.isTrusted, hadInputMonitoring: SingleKeyMonitor.hasPermission)
        Log.write("updates: installed \(staged.manifest.version), relaunching")
        try? FileManager.default.removeItem(at: Self.staging)
        // After whatever asked has had its answer.
        DispatchQueue.main.async { NSApp.terminate(nil) }
        return nil
    }

    private func replaceRunningApp(with staged: Staged, simulateFailure: Bool) throws {
        let fm = FileManager.default
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard current.pathExtension == "app" else { throw Failure("SimpleMuteMac is not running from an app.") }
        let folder = current.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path), access(current.path, W_OK) == 0 else {
            throw Failure("SimpleMuteMac cannot replace itself in \(folder.path). "
                          + "Download the update from its release page instead.")
        }
        // Copied beside the running app first, so the swap is a rename within one folder.
        let incoming = folder.appendingPathComponent(".SimpleMuteMac-update-\(UUID().uuidString).app")
        do {
            try Self.runTool("/usr/bin/ditto", [staged.app.path, incoming.path], "The update could not be copied into place.")
            try Self.verify(incoming, staged.manifest)
        } catch {
            try? fm.removeItem(at: incoming)
            throw error
        }
        guard renamex_np(incoming.path, current.path, UInt32(RENAME_SWAP)) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(at: incoming)
            throw Failure("The update could not be swapped in (\(reason)).")
        }
        // `incoming` now holds the version that is running.
        do {
            if simulateFailure { throw Failure("Simulated failure after the swap.") }
            try relaunch(current)
        } catch {
            if renamex_np(incoming.path, current.path, UInt32(RENAME_SWAP)) == 0 {
                try? fm.removeItem(at: incoming)
                throw Failure("\(Self.describe(error)) The previous version was put back.")
            }
            throw Failure("\(Self.describe(error)) The previous version is at \(incoming.path).")
        }
        try? fm.removeItem(at: incoming)
    }

    /// A helper that waits for this process to end (a minute at most), then opens `app`.
    private func relaunch(_ app: URL) throws {
        var openArguments = [app.path]
        #if E2E
        // Opened as the harness opens it, so the new version is under test too.
        if TestHook.isActive {
            let env = ProcessInfo.processInfo.environment
            let passed = ["SIMPLEMUTE_E2E", "SIMPLEMUTE_UPDATE_FEED", "SIMPLEMUTE_UPDATE_KEY"]
                .compactMap { name in env[name].map { ["--env", "\(name)=\($0)"] } }.flatMap { $0 }
            openArguments = ["-n"] + passed + openArguments
        }
        #endif
        let script = "pid=$1; shift; n=0; "
            + "while /bin/kill -0 \"$pid\" 2>/dev/null && [ $n -lt 300 ]; do /bin/sleep 0.2; n=$((n+1)); done; "
            + "exec /usr/bin/open \"$@\""
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "sh", String(getpid())] + openArguments
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    // MARK: - After an update

    /// At launch: whether this run is the update the last one installed. Asked once.
    static func finishUpdate() -> Updated? {
        guard let pending = Settings.pendingUpdate else { return nil }
        Settings.pendingUpdate = nil
        guard pending.version == AppInfo.version, String(pending.build) == AppInfo.build else { return nil }
        let updated = Updated(
            from: pending.from, to: pending.version,
            lostAccessibility: pending.hadAccessibility && !AX.isTrusted,
            lostInputMonitoring: pending.hadInputMonitoring && Settings.singleKey != nil
                && !SingleKeyMonitor.hasPermission)
        Log.write("updates: now \(AppInfo.versionString), from \(pending.from)"
                  + (updated.lostPermission ? "; macOS asks for permissions again" : ""))
        return updated
    }

    // MARK: - Helpers

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func describe(_ error: Error) -> String {
        if let failure = error as? Failure { return failure.description }
        if let url = error as? URLError {
            return url.code == .cancelled ? "The download was larger than the signed update, so it was stopped."
                : "Could not reach GitHub (\(url.localizedDescription))."
        }
        return error.localizedDescription
    }

    private static func runTool(_ path: String, _ arguments: [String], _ failure: String) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(failure) }
    }
}
