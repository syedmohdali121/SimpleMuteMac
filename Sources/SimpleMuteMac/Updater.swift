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
        /// The new version cannot be opened.
        case launch
        /// The new version opens but never says it started.
        case silent
        /// A call starts while the update is being copied in.
        case lateBlock
    }

    private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { onChange?() } }
    }
    var onChange: (() -> Void)?
    /// Why installing must wait, read fresh each time it is asked.
    var installBlock: () -> UpdateCheck.InstallBlock? = { .microphoneInUse }

    static let releasesPage = AppInfo.repository.appendingPathComponent("releases")
    /// A release's page on GitHub, for the notes of the update on offer.
    static func releaseNotes(version: String) -> URL { UpdateCheck.Releases(releasesPage)!.page(version: version) }
    static let bundleIdentifier = "io.github.syedmohdali121.simplemutemac"
    private static let appName = "SimpleMuteMac.app"
    /// Hidden beside the app while an install is under way: the copy on its way in, then
    /// the version it replaced, until the new one has started.
    private static let sparePrefix = ".SimpleMuteMac-update-"

    /// Where releases are read from, and the key their manifests must be signed with.
    private struct Source {
        let releases: UpdateCheck.Releases
        let key: Data
    }

    private static let source: Source = {
        #if E2E
        // The harness serves its own release from this Mac, signed with a key it made for
        // the run. Only an e2e build launched by the harness looks anywhere else.
        let env = ProcessInfo.processInfo.environment
        if TestHook.isActive,
           let releases = env["SIMPLEMUTE_UPDATE_RELEASES"].flatMap(URL.init(string:))
               .flatMap({ UpdateCheck.Releases($0, allowsLoopback: true) }),
           let key = env["SIMPLEMUTE_UPDATE_KEY"].flatMap({ Data(base64Encoded: $0) }) {
            return Source(releases: releases, key: key)
        }
        #endif
        return Source(
            // The release's own files, not GitHub's API: no hourly limit per network.
            releases: UpdateCheck.Releases(releasesPage)!,
            // ReleaseUtils/make-update-key.swift; sign-update.swift refuses any other key.
            key: Data(base64Encoded: publicKey)!)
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
        // GitHub's download redirects set cookies; none are kept or sent, so a check carries
        // nothing but the request itself.
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        return URLSession(configuration: config)
    }

    private struct Staged {
        let app: URL
        let folder: URL
        let manifest: UpdateManifest
    }

    private var staged: Staged?
    private var timer: Timer?
    /// The check under way, if any, and whether it is a Check Now.
    private var checkTask: Task<Void, Never>?
    private var checkToken: UUID?
    private var checkIsManual = false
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

    /// `manual`: from Check Now, rather than the daily check. An update already downloaded
    /// stays on offer while a check runs; a Check Now replaces a daily check that is still
    /// waiting for the network.
    func check(manual: Bool) {
        guard phase != .installing else { return }
        if let running = checkTask {
            guard manual, !checkIsManual else { return }
            running.cancel()
        }
        Log.write("updates: checking (\(manual ? "asked" : "daily"))")
        timer?.invalidate()
        timer = nil
        lastAttempt = Date()
        checkIsManual = manual
        // The daily check runs out of sight, so Check Now stays to hand and an update on
        // offer stays on offer; Check Now shows itself working, unless an update is on offer.
        if manual {
            if case .ready = phase, staged != nil {} else { phase = .checking }
        }
        let token = UUID()
        checkToken = token
        let session = manual ? quickSession : patientSession
        checkTask = Task { await self.run(session, token: token) }
    }

    private func cancelCheck() {
        checkTask?.cancel()
        checkTask = nil
        checkToken = nil
    }

    /// Only the check still current may change what is shown.
    private func current(_ token: UUID) -> Bool { checkToken == token }

    private func run(_ session: URLSession, token: UUID) async {
        let outcome: Phase
        do {
            outcome = try await findAndFetch(session, token: token)
        } catch {
            outcome = .failed(Self.describe(error))
        }
        await MainActor.run {
            guard self.current(token) else { return }
            self.checkTask = nil
            self.checkToken = nil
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

    private func findAndFetch(_ session: URLSession, token: UUID) async throws -> Phase {
        guard let current = AppVersion(AppInfo.version, build: Int(AppInfo.build) ?? -1) else {
            throw Failure("This copy has no version to compare (\(AppInfo.versionString)).")
        }
        let releases = Self.source.releases
        let manifest = try await fetchManifest(session, releases)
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
        // Already downloaded, and still exactly what was signed: nothing to fetch. Changed
        // since: thrown away, never offered again.
        if let staged = await MainActor.run(body: { self.staged }), staged.manifest == manifest {
            if (try? Self.verify(staged.app, manifest)) != nil { return .ready(version: manifest.version) }
            await MainActor.run {
                Log.write("updates: the downloaded \(manifest.version) changed on disk; downloading it again")
                if self.staged?.folder == staged.folder { self.discardStaged() }
            }
        }
        let zipURL = releases.zip(for: manifest)

        let folder = Self.staging.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let version = manifest.version
            // Progress replaces nothing on offer: an update already downloaded stays installable.
            await MainActor.run {
                if self.current(token), self.staged == nil { self.phase = .downloading(version: version, fraction: 0) }
            }
            let zip = folder.appendingPathComponent(manifest.zip)
            try await download(session, zipURL, to: zip, limit: manifest.size) { fraction in
                DispatchQueue.main.async {
                    guard self.current(token), case .downloading(version, let shown) = self.phase,
                          fraction - shown >= 0.01 else { return }
                    self.phase = .downloading(version: version, fraction: min(fraction, 1))
                }
            }
            let data = try Data(contentsOf: zip, options: .alwaysMapped)
            guard UpdateCheck.matches(data, manifest) else {
                throw Failure("The download does not match the signed update, so it was thrown away.")
            }
            let app = try Self.unpack(zip, into: folder, manifest)
            try? FileManager.default.removeItem(at: zip)
            try Task.checkCancellation()
            await MainActor.run {
                guard self.current(token) else { return }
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

    /// The latest release's signed manifest, only once its signature verifies. The manifest
    /// and its signature are two requests: one release published between them pairs files
    /// from different releases, so a mismatch is fetched once more before it counts.
    private func fetchManifest(_ session: URLSession, _ releases: UpdateCheck.Releases) async throws -> UpdateManifest {
        let key = Self.source.key
        for attempt in 1...2 {
            let data = try await fetch(session, releases.manifest, limit: 64 * 1024)
            let signature = try await fetch(session, releases.signature, limit: 1024)
            if let manifest = UpdateCheck.manifest(data, signature: signature, publicKey: key) { return manifest }
            if attempt == 1 { Log.write("updates: the manifest's signature did not verify; fetching both again") }
        }
        throw Failure("The update's signature did not verify, so it was not downloaded.")
    }

    /// What an answer other than 200 means here. A limit is said to be one only when GitHub
    /// says so (429, or 403 with Retry-After or no requests remaining): any other 403 is a
    /// refusal that waiting will not fix. The latest release without an update for this app
    /// is a 404.
    private static func failure(_ response: URLResponse, download: Bool) -> Failure {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        let limited = status == 429 || (status == 403
            && (http?.value(forHTTPHeaderField: "Retry-After") != nil
                || http?.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0"))
        if limited { return Failure("GitHub is limiting requests from this network. Try again later.") }
        switch status {
        case 403:
            return Failure(download ? "GitHub refused the download (HTTP 403)." : "GitHub refused the request (HTTP 403).")
        case 404 where !download:
            return Failure("The latest release has no update for this app, so it cannot be installed from here.")
        default:
            return Failure(download ? "The download failed (HTTP \(status))." : "GitHub answered HTTP \(status).")
        }
    }

    /// At most `limit` bytes: a longer answer is stopped as soon as it passes it.
    private func fetch(_ session: URLSession, _ url: URL, limit: Int) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            bytes.task.cancel()
            throw Self.failure(response, download: false)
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

    /// Written to `destination` as it arrives, never more than `limit` bytes: refused at once
    /// if it says it is longer, stopped the moment it turns out to be.
    private func download(_ session: URLSession, _ url: URL, to destination: URL, limit: Int,
                          progress: @escaping (Double) -> Void) async throws {
        let (bytes, response) = try await session.bytes(from: url)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let tooLarge = Failure("The download was larger than the signed update, so it was stopped.")
        guard status == 200 else {
            bytes.task.cancel()
            throw Self.failure(response, download: true)
        }
        guard response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw tooLarge
        }
        guard FileManager.default.createFile(atPath: destination.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: destination) else {
            bytes.task.cancel()
            throw Failure("The update could not be saved.")
        }
        defer { try? handle.close() }
        let chunk = 64 * 1024
        var buffer = Data(capacity: chunk)
        var received = 0
        for try await byte in bytes {
            received += 1
            guard received <= limit else {
                bytes.task.cancel()
                throw tooLarge
            }
            buffer.append(byte)
            if buffer.count == chunk {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                progress(Double(received) / Double(max(limit, 1)))
            }
        }
        try handle.write(contentsOf: buffer)
        progress(1)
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
        case .microphoneUnknown:
            return "SimpleMuteMac cannot tell whether a microphone is in use right now, so it will "
                + "not restart. Try again in a moment."
        case .muted:
            return "Unmute first: installing restarts SimpleMuteMac, which gives the microphone back."
        }
    }

    /// Where an install leaves its files beside the app and in Application Support.
    private static let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("SimpleMuteMac", isDirectory: true)
    private static let ackPrefix = "update-started-"
    #if E2E
    private static let silentMarker = support.appendingPathComponent("e2e-silent-start")
    #endif

    /// Copies the update in beside the app, swaps it in, and quits, to be opened again by a
    /// helper. `done` gets nil once on the way out, otherwise why not (also shown in About).
    func install(simulating simulation: Simulation? = nil, done: @escaping (String?) -> Void) {
        guard case .ready(let version) = phase, let staged else { return done("No update is ready.") }
        if let block = installBlock() { return done(Self.message(block)) }
        cancelCheck()
        phase = .installing
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let incoming = current.deletingLastPathComponent()
            .appendingPathComponent("\(Self.sparePrefix)\(UUID().uuidString).app")
        // Recorded before it exists, so a launch after a crash at any point finds it.
        Settings.updateJournal.append(incoming.path)
        Task {
            let prepared: Error?
            do {
                try Self.prepare(staged, at: incoming, beside: current)
                prepared = nil
            } catch {
                prepared = error
            }
            await MainActor.run {
                self.finishInstall(prepared, staged, incoming: incoming, version: version, current: current,
                                   simulation: simulation, done: done)
            }
        }
    }

    private func finishInstall(_ prepared: Error?, _ staged: Staged, incoming: URL, version: String, current: URL,
                               simulation: Simulation?, done: (String?) -> Void) {
        if let prepared {
            Self.forget(incoming)
            return done(installFailed(Self.describe(prepared)))
        }
        // Asked again: copying and checking took seconds, and a call may have started. From
        // here to the quit nothing waits on anything.
        var block = installBlock()
        #if E2E
        if simulation == .lateBlock { block = .microphoneInUse }
        #endif
        if let block {
            Self.forget(incoming)
            phase = .ready(version: version)
            schedule()
            return done(Self.message(block))
        }
        let ack = Self.support.appendingPathComponent("\(Self.ackPrefix)\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: Self.support, withIntermediateDirectories: true)
        Settings.pendingUpdate = Settings.PendingUpdate(
            version: staged.manifest.version, build: staged.manifest.build, from: AppInfo.version,
            hadAccessibility: AX.isTrusted, hadInputMonitoring: SingleKeyMonitor.hasPermission,
            previous: incoming.path, ack: ack.path, target: Self.realPath(current.path), at: Date())
        do {
            try swapAndRelaunch(incoming, into: current, ack: ack, simulation: simulation)
        } catch let kept as KeptAside {
            // The version that was running is only at `incoming` now: never deleted.
            Settings.pendingUpdate = nil
            Settings.updateJournal.removeAll { $0 == incoming.path }
            return done(installFailed(kept.description))
        } catch {
            Settings.pendingUpdate = nil
            Self.forget(incoming)
            return done(installFailed(Self.describe(error)))
        }
        Log.write("updates: installed \(staged.manifest.version), relaunching")
        // Written through before quitting: the relaunched version reads it within a second.
        UserDefaults.standard.synchronize()
        done(nil)
        // The download is cleared by the next launch. Quitting now gives the microphone back
        // as on any quit, moments after it was last seen idle and unmuted.
        NSApp.terminate(nil)
    }

    private func installFailed(_ message: String) -> String {
        Log.write("updates: install failed: \(message)", level: .error, console: "an update could not be installed")
        phase = .failed(message)
        schedule()
        return message
    }

    /// The copy beside the app is gone, or is going: off the journal once it no longer exists.
    private static func forget(_ incoming: URL) {
        try? FileManager.default.removeItem(at: incoming)
        if !FileManager.default.fileExists(atPath: incoming.path) {
            Settings.updateJournal.removeAll { $0 == incoming.path }
        }
    }

    /// The update copied in beside the running app under a hidden name, and checked again
    /// there, the moment before it is swapped in.
    private static func prepare(_ staged: Staged, at incoming: URL, beside current: URL) throws {
        let fm = FileManager.default
        guard current.pathExtension == "app" else { throw Failure("SimpleMuteMac is not running from an app.") }
        let folder = current.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: folder.path), access(current.path, W_OK) == 0 else {
            throw Failure("SimpleMuteMac cannot replace itself in \(folder.path). "
                          + "Download the update from its release page instead.")
        }
        try runTool("/usr/bin/ditto", [staged.app.path, incoming.path], "The update could not be copied into place.")
        try verify(incoming, staged.manifest)
    }

    private func swapAndRelaunch(_ incoming: URL, into current: URL, ack: URL, simulation: Simulation?) throws {
        guard renamex_np(incoming.path, current.path, UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("The update could not be swapped in (\(String(cString: strerror(errno)))).")
        }
        // `incoming` now holds the version that is running, kept until the new one starts.
        do {
            if simulation == .afterSwap { throw Failure("Simulated failure after the swap.") }
            try relaunch(current, previous: incoming, ack: ack, simulation: simulation)
        } catch {
            if renamex_np(incoming.path, current.path, UInt32(RENAME_SWAP)) == 0 {
                throw Failure("\(Self.describe(error)) The previous version was put back.")
            }
            throw KeptAside(description: "\(Self.describe(error)) The previous version is at \(incoming.path).")
        }
    }

    /// A helper that waits for this process to end (a minute at most), then opens `app`.
    /// The new version creates `ack` once it has started; only then does the helper delete
    /// `previous`. If `app` cannot be opened, or says nothing within a minute, the helper
    /// stops it, puts `previous` back and opens that instead.
    private func relaunch(_ app: URL, previous: URL, ack: URL, simulation: Simulation?) throws {
        // -n: a new instance even if Launch Services has not yet noticed this one is gone.
        var openArguments = ["-n"]
        var patience = 300
        #if E2E
        // Opened as the harness opens it, so the new version is under test too.
        if TestHook.isActive {
            let env = ProcessInfo.processInfo.environment
            openArguments += ["SIMPLEMUTE_E2E", "SIMPLEMUTE_UPDATE_RELEASES", "SIMPLEMUTE_UPDATE_KEY", "SIMPLEMUTE_LOG_DIR"]
                .compactMap { name in env[name].map { ["--env", "\(name)=\($0)"] } }.flatMap { $0 }
            if simulation == .silent {
                // A file, read once: `open` hands the helper's whole environment on, so a
                // variable would reach the version put back as well.
                FileManager.default.createFile(atPath: Self.silentMarker.path, contents: nil)
                patience = 25
            }
        }
        #endif
        openArguments.append(app.path)
        let opener = simulation == .launch ? "/usr/bin/false" : "/usr/bin/open"
        // Compared with what `ps` reports, both as real paths (/var is /private/var), as plain
        // strings: no pattern to get wrong.
        let executable = Self.realPath(app.path + "/Contents/MacOS/SimpleMuteMac")
        let script = """
            pid=$1; app=$2; previous=$3; ack=$4; opener=$5; patience=$6; executable=$7; shift 7
            running() {
                /bin/ps -axo pid=,comm= | while read -r p c; do
                    [ "${c##*/}" = SimpleMuteMac ] && [ "$(/bin/realpath "$c" 2>/dev/null)" = "$executable" ] && echo "$p"
                done
            }
            n=0
            while /bin/kill -0 "$pid" 2>/dev/null && [ $n -lt 300 ]; do /bin/sleep 0.2; n=$((n+1)); done
            if "$opener" "$@"; then
                n=0
                while [ ! -e "$ack" ] && [ $n -lt "$patience" ]; do /bin/sleep 0.2; n=$((n+1)); done
            fi
            # Whoever creates $ack first decides, the new version (it started) or this
            # helper (it gave up on it), so the two can never both win.
            if ! ( set -C; : > "$ack" ) 2>/dev/null; then
                /bin/rm -f "$ack"
                /bin/rm -rf "$previous"
                exit 0
            fi
            trap '/bin/rm -f "$ack"' EXIT
            for p in $(running); do /bin/kill "$p"; done
            n=0
            while [ -n "$(running)" ] && [ $n -lt 50 ]; do /bin/sleep 0.2; n=$((n+1)); done
            for p in $(running); do /bin/kill -9 "$p"; done
            [ -e "$previous" ] || exit 1
            /bin/mv "$app" "$previous.failed" || exit 1
            if /bin/mv "$previous" "$app"; then
                /bin/rm -rf "$previous.failed"
                /bin/rm -f "$ack"
                exec /usr/bin/open "$@"
            fi
            /bin/mv "$previous.failed" "$app"
            exit 1
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "sh", String(getpid()), app.path, previous.path, ack.path, opener,
                            String(patience), executable] + openArguments
        helper.standardInput = FileHandle.nullDevice
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
    }

    // MARK: - At launch

    /// Whether this run is the update the last one installed; asked once, first thing at
    /// launch. Tells the relaunch helper this version started, and clears what earlier
    /// installs left behind.
    func finishUpdate() -> Updated? {
        #if E2E
        // Stands in for a new version that never gets this far: nothing read, nothing said.
        if TestHook.isActive, (try? FileManager.default.removeItem(at: Self.silentMarker)) != nil { return nil }
        #endif
        guard let pending = Settings.pendingUpdate else {
            Self.cleanUp(keeping: nil)
            return nil
        }
        // Another copy, elsewhere: the install is not its to settle, nor its files to clear,
        // while it may still be under way there.
        let recent = pending.at.map { Date().timeIntervalSince($0) < 10 * 60 } ?? false
        if let target = pending.target, target != Self.realPath(Bundle.main.bundleURL.path),
           recent, FileManager.default.fileExists(atPath: target) {
            Log.write("updates: an install of \(pending.version) is still being settled elsewhere; left alone")
            return nil
        }
        guard pending.target == nil || pending.target == Self.realPath(Bundle.main.bundleURL.path) else {
            Settings.pendingUpdate = nil
            Self.cleanUp(keeping: nil)
            return nil
        }
        guard pending.version == AppInfo.version, String(pending.build) == AppInfo.build else {
            Settings.pendingUpdate = nil
            if pending.from == AppInfo.version {
                phase = .failed("SimpleMuteMac \(pending.version) did not start, so \(pending.from) was put back.")
                Log.write("updates: \(pending.version) did not start; back on \(pending.from)")
            }
            Self.cleanUp(keeping: nil)
            return nil
        }
        // Claimed only if the helper has not already given up on this version; if it has,
        // it is putting the previous one back, which keeps the record and the backup.
        guard let ack = pending.ack.map(URL.init(fileURLWithPath:)),
              ack.deletingLastPathComponent().standardizedFileURL == Self.support.standardizedFileURL,
              ack.lastPathComponent.hasPrefix(Self.ackPrefix), Self.claim(ack) else {
            Log.write("updates: started too late; the previous version is being put back")
            return nil
        }
        Settings.pendingUpdate = nil
        // The helper deletes the version this replaced once it sees the claim.
        Self.cleanUp(keeping: pending.previous)
        let updated = Updated(
            from: pending.from, to: pending.version,
            lostAccessibility: pending.hadAccessibility && !AX.isTrusted,
            lostInputMonitoring: pending.hadInputMonitoring && Settings.singleKey != nil
                && !SingleKeyMonitor.hasPermission)
        Log.write("updates: now \(AppInfo.versionString), from \(pending.from)"
                  + (updated.lostPermission ? "; macOS asks for permissions again" : ""))
        return updated
    }

    /// Earlier downloads, and the hidden copies the updater itself made and recorded,
    /// except `keeping`: the version just replaced, which the relaunch helper deletes once
    /// it has seen this one start.
    private static func cleanUp(keeping: String?) {
        let fm = FileManager.default
        try? fm.removeItem(at: staging)
        let running = Bundle.main.bundleURL.resolvingSymlinksInPath().path
        Settings.updateJournal = Settings.updateJournal.filter { path in
            guard path != keeping else { return true }
            let url = URL(fileURLWithPath: path)
            guard url.lastPathComponent.hasPrefix(sparePrefix), url.pathExtension == "app", path != running else {
                return false
            }
            try? fm.removeItem(at: url)
            try? fm.removeItem(atPath: path + ".failed")
            return fm.fileExists(atPath: path)
        }
        // Acknowledgements the helper never collected.
        for name in (try? fm.contentsOfDirectory(atPath: support.path)) ?? [] where name.hasPrefix(ackPrefix) {
            let url = support.appendingPathComponent(name)
            let age = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                .map { Date().timeIntervalSince($0) } ?? .infinity
            if age > 5 * 60 { try? fm.removeItem(at: url) }
        }
    }

    // MARK: - Helpers

    /// An install that could not be undone: the previous version sits aside and must be kept.
    struct KeptAside: Error, CustomStringConvertible {
        let description: String
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func describe(_ error: Error) -> String {
        if let failure = error as? Failure { return failure.description }
        if error is CancellationError { return "The check was stopped." }
        if let url = error as? URLError {
            return url.code == .cancelled ? "The check was stopped."
                : "Could not reach GitHub (\(url.localizedDescription))."
        }
        return error.localizedDescription
    }

    /// Creates `url` only if nothing has yet: the one who creates it decides.
    private static func claim(_ url: URL) -> Bool {
        let fd = open(url.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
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
