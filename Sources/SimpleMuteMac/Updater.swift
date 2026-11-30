import AppKit
import Darwin
import SimpleMuteCore

/// Finds a newer release, fetches and checks it, and installs it when asked.
///
/// Trust comes from the release's `update.json`, signed with the project's update key on
/// the maintainer's Mac. The app takes nothing from GitHub's answer but where to download
/// from. It installs only a zip whose size and SHA-256 the signed manifest names, unpacked
/// to this app at the version it promised, with the code directory hash it promised, which
/// is checked again just before the swap. Installing quits and relaunches, so it happens
/// only on a click, never while a microphone is in use or a mute is on, and the version
/// that was running is kept until the new one has started.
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

        /// A check, a download or an install is under way. A downloaded update waiting
        /// for its click is not: it may still be superseded by a newer release.
        var isWorking: Bool {
            switch self {
            case .checking, .downloading, .installing: return true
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

    /// Failures the end-to-end harness can cause on purpose.
    enum Simulation: String {
        /// Swapped in, then failed before the relaunch was arranged.
        case afterSwap = "swap"
        /// The new version never starts.
        case launch
    }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onChange?() } }
    }
    /// The page of the release found, for its notes.
    private(set) var releasePage: URL?
    var onChange: (() -> Void)?
    /// Why installing must wait, read fresh each time it is asked.
    var installBlock: () -> UpdateCheck.InstallBlock? = { .microphoneInUse }

    static let releasesPage = AppInfo.repository.appendingPathComponent("releases")
    static let bundleIdentifier = "io.github.syedmohdali121.simplemutemac"
    private static let appName = "SimpleMuteMac.app"
    /// Hidden beside the app while an install is under way: the copy on its way in, then
    /// the version it replaced, until the new one has started.
    private static let sparePrefix = ".SimpleMuteMac-update-"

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
            // ReleaseUtils/make-update-key.swift; sign-update.swift refuses any other key.
            key: Data(base64Encoded: publicKey)!,
            allowsLoopback: false)
    }()

    static let publicKey = "K2SidGTTGkvAeTsleJhYMOZgRA9EUEUMAO5FKRYsYjY=" // update-public-key

    /// Downloads and unpacked updates, one folder each; emptied at launch and after an install.
    static let staging = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SimpleMuteMac/Updates", isDirectory: true)

    /// The daily check waits for the network to come back, after a wake for example.
    private let patientSession = Updater.session(waiting: true)
    /// Check Now says at once that there is no network.
    private let quickSession = Updater.session(waiting: false)

    private static func session(waiting: Bool) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        // Every check asks again: a cached answer could be an older release, or its signature.
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.waitsForConnectivity = waiting
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 10 * 60
        config.httpAdditionalHeaders = ["User-Agent": "SimpleMuteMac/\(AppInfo.version)"]
        return URLSession(configuration: config)
    }

    private struct Staged {
        let app: URL
        let folder: URL
        let manifest: UpdateManifest
    }

    private var staged: Staged?
    private var timer: Timer?
    /// No check before a minute after this: launch, or the last wake.
    private var earliest = Date()
    /// The last check this run, whatever it found. Only "up to date" is remembered across
    /// launches, so an update found and not installed is looked for again after a relaunch.
    private var lastAttempt: Date?
    /// The version whose badge a menu has already shown.
    private var seenVersion: String?

    init() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Timers do not count time asleep: worked out again from the clock, with a
            // minute for the network to come back.
            self?.earliest = Date()
            self?.schedule()
        }
    }

    // MARK: - Checking

    /// `manual`: from Check Now, rather than the daily check.
    func check(manual: Bool) {
        guard !phase.isWorking else { return }
        Log.write("updates: checking (\(manual ? "asked" : "daily"))")
        phase = .checking
        lastAttempt = Date()
        timer?.invalidate()
        timer = nil
        let session = manual ? quickSession : patientSession
        Task { await self.run(session) }
    }

    private func run(_ session: URLSession) async {
        let outcome: Phase
        do {
            outcome = try await findAndFetch(session)
        } catch {
            outcome = .failed(Self.describe(error))
        }
        await MainActor.run {
            var shown = outcome
            switch outcome {
            case .failed:
                // A check that fails leaves an update already downloaded and checked in place.
                if let staged = self.staged { shown = .ready(version: staged.manifest.version) }
            case .upToDate, .needsNewerSystem:
                // Withdrawn, or no longer for this Mac.
                self.discardStaged()
                if outcome == .upToDate, !TestHook.isActive { Settings.lastUpdateCheck = Date() }
            default:
                break
            }
            self.phase = shown
            Log.write("updates: \(outcome.name)" + (outcome == .upToDate ? "" : " \(outcome)"))
            self.schedule()
        }
    }

    private func findAndFetch(_ session: URLSession) async throws -> Phase {
        guard let current = AppVersion(AppInfo.version, build: Int(AppInfo.build) ?? -1) else {
            throw Failure("This copy has no version to compare (\(AppInfo.versionString)).")
        }
        let source = Self.source
        let feed = try await fetch(session, source.feed, limit: 1 << 20, accept: "application/vnd.github+json")
        guard let release = UpdateCheck.release(from: feed, allowsLoopback: source.allowsLoopback) else {
            throw Failure("GitHub's answer could not be read.")
        }
        await MainActor.run { self.releasePage = release.page }
        guard let manifestURL = release.assets[UpdateCheck.manifestName],
              let signatureURL = release.assets[UpdateCheck.signatureName] else {
            throw Failure("The latest release (\(release.tag)) cannot be installed from here.")
        }
        let manifestData = try await fetch(session, manifestURL, limit: 64 * 1024)
        let signature = try await fetch(session, signatureURL, limit: 1024)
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
        // Already downloaded, and still exactly what was signed: nothing to fetch.
        if let staged = await MainActor.run(body: { self.staged }), staged.manifest == manifest,
           (try? Self.verify(staged.app, manifest)) != nil {
            return .ready(version: manifest.version)
        }
        guard let zipURL = release.assets[manifest.zip] else {
            throw Failure("The release has no \(manifest.zip).")
        }

        let folder = Self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let version = manifest.version
            await MainActor.run { self.phase = .downloading(version: version, fraction: 0) }
            let zip = try await download(session, zipURL, to: folder.appendingPathComponent(manifest.zip),
                                         limit: manifest.size) { fraction in
                DispatchQueue.main.async {
                    guard case .downloading(version, let shown) = self.phase, fraction - shown >= 0.01 else { return }
                    self.phase = .downloading(version: version, fraction: min(fraction, 1))
                }
            }
            let data = try Data(contentsOf: zip, options: .alwaysMapped)
            guard UpdateCheck.matches(data, manifest) else {
                throw Failure("The download does not match the signed update, so it was thrown away.")
            }
            let app = try Self.unpack(zip, into: folder, manifest)
            try? FileManager.default.removeItem(at: zip)
            await MainActor.run {
                let replaced = self.staged
                self.staged = Staged(app: app, folder: folder, manifest: manifest)
                if replaced?.manifest.version != manifest.version { self.seenVersion = nil }
                if let replaced { try? FileManager.default.removeItem(at: replaced.folder) }
            }
            return .ready(version: manifest.version)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// At most `limit` bytes: a longer answer is stopped as soon as it passes it.
    private func fetch(_ session: URLSession, _ url: URL, limit: Int, accept: String? = nil) async throws -> Data {
        var request = URLRequest(url: url)
        if let accept { request.setValue(accept, forHTTPHeaderField: "Accept") }
        let (bytes, response) = try await session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            bytes.task.cancel()
            throw Failure("GitHub answered HTTP \(status).")
        }
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw Failure("GitHub's answer was unexpectedly large.")
        }
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if data.count > limit {
                bytes.task.cancel()
                throw Failure("GitHub's answer was unexpectedly large.")
            }
        }
        return data
    }

    /// The file at `destination`. Stopped as soon as it says, or turns out, to be longer
    /// than `limit` bytes.
    private func download(_ session: URLSession, _ url: URL, to destination: URL, limit: Int,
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
            observation = task.progress.observe(\.completedUnitCount) { [weak task] _, _ in
                guard let task else { return }
                if task.countOfBytesExpectedToReceive > Int64(limit) || task.countOfBytesReceived > Int64(limit) {
                    return task.cancel()
                }
                progress(Double(task.countOfBytesReceived) / Double(max(limit, 1)))
            }
            task.resume()
        }
    }

    /// Unpacked into `folder`, and checked.
    private static func unpack(_ zip: URL, into folder: URL, _ manifest: UpdateManifest) throws -> URL {
        let unpacked = folder.appendingPathComponent("unpacked", isDirectory: true)
        try runTool("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], "The update could not be unpacked.")
        let items = try FileManager.default.contentsOfDirectory(atPath: unpacked.path)
        guard items == [appName] else { throw Failure("The update holds something other than the app.") }
        let app = unpacked.appendingPathComponent(appName, isDirectory: true)
        try verify(app, manifest)
        return app
    }

    /// This app, at the promised version, exactly the code that was signed for, intact,
    /// and able to run on this Mac.
    private static func verify(_ app: URL, _ manifest: UpdateManifest) throws {
        let values = try app.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard values.isDirectory == true, values.isSymbolicLink != true else {
            throw Failure("The update is not an app.")
        }
        try runTool("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path],
                    "The update's code signature is broken.")
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard UpdateCheck.bundleMatches(identifier: info?["CFBundleIdentifier"] as? String,
                                        version: info?["CFBundleShortVersionString"] as? String,
                                        build: info?["CFBundleVersion"] as? String,
                                        cdhash: UpdateCheck.codeDirectoryHash(of: app),
                                        expectedIdentifier: bundleIdentifier, manifest: manifest) else {
            throw Failure("The update is not the signed SimpleMuteMac \(manifest.version).")
        }
        guard let executable = info?["CFBundleExecutable"] as? String, !executable.contains("/"),
              let handle = FileHandle(forReadingAtPath: app.appendingPathComponent("Contents/MacOS/\(executable)").path)
        else { throw Failure("The update has no program to run.") }
        defer { try? handle.close() }
        let header = handle.readData(ofLength: 4096)
        guard UpdateCheck.architectures(ofExecutableHeader: header).contains(UpdateCheck.currentArchitecture) else {
            throw Failure("The update does not run on this Mac's processor.")
        }
    }

    private func discardStaged() {
        if let staged { try? FileManager.default.removeItem(at: staged.folder) }
        staged = nil
    }

    // MARK: - Schedule

    /// The next daily check, if automatic checks are on and nothing is under way.
    func schedule() {
        timer?.invalidate()
        timer = nil
        // The harness checks when it says so, and never against the real releases.
        guard Settings.autoCheckUpdates, !TestHook.isActive, !phase.isWorking else { return }
        let last = [Settings.lastUpdateCheck, lastAttempt].compactMap { $0 }.max()
        let due = UpdateCheck.nextCheck(lastCheck: last, launched: earliest)
        let timer = Timer(fire: due, interval: 0, repeats: false) { [weak self] _ in
            self?.check(manual: false)
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: - The menu's badge

    /// An update is ready and no menu has shown it yet.
    var badge: Bool {
        guard case .ready(let version) = phase else { return false }
        return seenVersion != version
    }

    /// The version a menu offered when it opened, now that it has closed.
    func menuSeen(_ shown: String?) {
        if let shown { seenVersion = shown }
    }

    // MARK: - Installing

    static func message(_ block: UpdateCheck.InstallBlock) -> String {
        switch block {
        case .microphoneInUse:
            return "A microphone is in use. Install once the call is over."
        case .muted:
            return "Unmute first: installing restarts SimpleMuteMac, which gives the microphone back."
        }
    }

    /// Copies the update in beside the app, swaps it in, and quits, to be opened again by a
    /// helper. `done` gets nil once on the way out, otherwise why not (also shown in About).
    func install(simulating simulation: Simulation? = nil, done: @escaping (String?) -> Void) {
        guard !phase.isWorking, case .ready(let version) = phase, let staged else { return done("No update is ready.") }
        if let block = installBlock() { return done(Self.message(block)) }
        phase = .installing
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath()
        Task {
            let prepared: Result<URL, Error>
            do {
                prepared = .success(try Self.prepare(staged, beside: current))
            } catch {
                prepared = .failure(error)
            }
            await MainActor.run {
                self.finishInstall(prepared, staged, version: version, current: current,
                                   simulation: simulation, done: done)
            }
        }
    }

    private func finishInstall(_ prepared: Result<URL, Error>, _ staged: Staged, version: String, current: URL,
                               simulation: Simulation?, done: (String?) -> Void) {
        let incoming: URL
        switch prepared {
        case .failure(let error):
            return done(installFailed(Self.describe(error)))
        case .success(let url):
            incoming = url
        }
        // Asked again: copying and checking took seconds, and a call may have started.
        if let block = installBlock() {
            try? FileManager.default.removeItem(at: incoming)
            phase = .ready(version: version)
            return done(Self.message(block))
        }
        do {
            try swapAndRelaunch(incoming, into: current, simulation: simulation)
        } catch {
            return done(installFailed(Self.describe(error)))
        }
        Settings.pendingUpdate = Settings.PendingUpdate(
            version: staged.manifest.version, build: staged.manifest.build, from: AppInfo.version,
            hadAccessibility: AX.isTrusted, hadInputMonitoring: SingleKeyMonitor.hasPermission,
            previous: incoming.path)
        Log.write("updates: installed \(staged.manifest.version), relaunching")
        discardStaged()
        done(nil)
        // After whatever asked has had its answer.
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    private func installFailed(_ message: String) -> String {
        Log.write("updates: install failed: \(message)")
        phase = .failed(message)
        schedule()
        return message
    }

    /// The update copied in beside the running app under a hidden name, and checked again
    /// there, the moment before it is swapped in.
    private static func prepare(_ staged: Staged, beside current: URL) throws -> URL {
        let fm = FileManager.default
        guard current.pathExtension == "app" else { throw Failure("SimpleMuteMac is not running from an app.") }
        let folder = current.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path), access(current.path, W_OK) == 0 else {
            throw Failure("SimpleMuteMac cannot replace itself in \(folder.path). "
                          + "Download the update from its release page instead.")
        }
        let incoming = folder.appendingPathComponent("\(sparePrefix)\(UUID().uuidString).app")
        do {
            try runTool("/usr/bin/ditto", [staged.app.path, incoming.path], "The update could not be copied into place.")
            try verify(incoming, staged.manifest)
        } catch {
            try? fm.removeItem(at: incoming)
            throw error
        }
        return incoming
    }

    private func swapAndRelaunch(_ incoming: URL, into current: URL, simulation: Simulation?) throws {
        let fm = FileManager.default
        guard renamex_np(incoming.path, current.path, UInt32(RENAME_SWAP)) == 0 else {
            let reason = String(cString: strerror(errno))
            try? fm.removeItem(at: incoming)
            throw Failure("The update could not be swapped in (\(reason)).")
        }
        // `incoming` now holds the version that is running, kept until the new one starts.
        do {
            if simulation == .afterSwap { throw Failure("Simulated failure after the swap.") }
            try relaunch(current, previous: incoming, simulation: simulation)
        } catch {
            if renamex_np(incoming.path, current.path, UInt32(RENAME_SWAP)) == 0 {
                try? fm.removeItem(at: incoming)
                throw Failure("\(Self.describe(error)) The previous version was put back.")
            }
            throw Failure("\(Self.describe(error)) The previous version is at \(incoming.path).")
        }
    }

    /// A helper that waits for this process to end (a minute at most), then opens `app`.
    /// The new version removes `previous` once it has started; if it does not within 30 s,
    /// or cannot be opened, the helper puts `previous` back and opens that instead.
    private func relaunch(_ app: URL, previous: URL, simulation: Simulation?) throws {
        // -n: a new instance even if Launch Services has not yet noticed this one is gone.
        var openArguments = ["-n"]
        #if E2E
        // Opened as the harness opens it, so the new version is under test too.
        if TestHook.isActive {
            let env = ProcessInfo.processInfo.environment
            openArguments += ["SIMPLEMUTE_E2E", "SIMPLEMUTE_UPDATE_FEED", "SIMPLEMUTE_UPDATE_KEY"]
                .compactMap { name in env[name].map { ["--env", "\(name)=\($0)"] } }.flatMap { $0 }
        }
        #endif
        openArguments.append(app.path)
        let opener = simulation == .launch ? "/usr/bin/false" : "/usr/bin/open"
        let script = """
            pid=$1; app=$2; previous=$3; opener=$4; shift 4
            n=0
            while /bin/kill -0 "$pid" 2>/dev/null && [ $n -lt 300 ]; do /bin/sleep 0.2; n=$((n+1)); done
            if "$opener" "$@"; then
                n=0
                while [ -e "$previous" ] && [ $n -lt 150 ]; do /bin/sleep 0.2; n=$((n+1)); done
            fi
            if [ -e "$previous" ]; then
                /bin/mv "$app" "$previous.failed" && /bin/mv "$previous" "$app" && /bin/rm -rf "$previous.failed"
                exec /usr/bin/open "$@"
            fi
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "sh", String(getpid()), app.path, previous.path, opener] + openArguments
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    // MARK: - At launch

    /// Whether this run is the update the last one installed; asked once, at launch. Lets
    /// the relaunch helper know it started, and clears what earlier installs left behind.
    func finishUpdate() -> Updated? {
        defer { Self.cleanUp() }
        guard let pending = Settings.pendingUpdate else { return nil }
        Settings.pendingUpdate = nil
        guard pending.version == AppInfo.version, String(pending.build) == AppInfo.build else {
            if pending.from == AppInfo.version {
                phase = .failed("SimpleMuteMac \(pending.version) did not start, so \(pending.from) was put back.")
                Log.write("updates: \(pending.version) did not start; back on \(pending.from)")
            }
            return nil
        }
        let updated = Updated(
            from: pending.from, to: pending.version,
            lostAccessibility: pending.hadAccessibility && !AX.isTrusted,
            lostInputMonitoring: pending.hadInputMonitoring && Settings.singleKey != nil
                && !SingleKeyMonitor.hasPermission)
        Log.write("updates: now \(AppInfo.versionString), from \(pending.from)"
                  + (updated.lostPermission ? "; macOS asks for permissions again" : ""))
        return updated
    }

    /// Downloads from earlier runs, and hidden copies beside the app left by an install
    /// that was cut short, or by the one that just finished.
    private static func cleanUp() {
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        let folder = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent()
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix(sparePrefix) {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: - Helpers

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func describe(_ error: Error) -> String {
        if let failure = error as? Failure { return failure.description }
        if let url = error as? URLError {
            // Only a download over its signed size is ever cancelled.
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
