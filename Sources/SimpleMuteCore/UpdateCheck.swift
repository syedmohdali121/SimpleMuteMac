#if canImport(CryptoKit)
import CryptoKit
import Security
#endif
import Foundation

/// A release, as the app numbers it: the marketing version and the build counter that
/// rises with every release (`VERSION`, `BUILD`).
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]
    public let build: Int

    /// "0.8.0" and 10; nil for anything not plain dotted numbers.
    public init?(_ version: String, build: Int) {
        guard let numbers = AppVersion.numbers(version), build >= 0 else { return nil }
        parts = numbers
        self.build = build
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    /// "13.0.1" as [13, 0, 1]: digits only between the dots (no signs, spaces or empty parts).
    public static func numbers(_ text: String) -> [Int]? {
        let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
        guard !pieces.isEmpty, pieces.allSatisfy({ !$0.isEmpty && $0.count < 10 && $0.allSatisfy { ("0"..."9").contains($0) } })
        else { return nil }
        return pieces.compactMap { Int($0) }
    }

    /// By version, then build. Missing trailing parts count as zero: 1.0 equals 1.0.0.
    public static func < (a: AppVersion, b: AppVersion) -> Bool {
        let count = max(a.parts.count, b.parts.count)
        for i in 0..<count {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return a.build < b.build
    }

    public static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }

    /// A later release: a higher version, and a higher build. A rebuilt copy of the same
    /// version is not offered as an update.
    public func isRelease(after other: AppVersion) -> Bool {
        AppVersion.compareParts(parts, other.parts) > 0 && build > other.build
    }

    static func compareParts(_ a: [Int], _ b: [Int]) -> Int {
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x < y ? -1 : 1 }
        }
        return 0
    }
}

/// What a release says about its update, signed: the zip to install and how to recognise it.
public struct UpdateManifest: Codable, Equatable, Sendable {
    public let version: String
    public let build: Int
    /// The zip's file name among the release's assets.
    public let zip: String
    public let size: Int
    /// Lower-case hex SHA-256 of the zip.
    public let sha256: String
    /// "13.0": the oldest macOS the update runs on.
    public let minimumSystem: String
    /// Lower-case hex code directory hash (CDHash) of the app inside the zip. It binds what
    /// is installed to what was signed, long after the zip itself is gone: an ad-hoc
    /// signature alone proves nothing about who made a bundle.
    public let cdhash: String

    public init(version: String, build: Int, zip: String, size: Int, sha256: String, minimumSystem: String,
                cdhash: String) {
        self.version = version
        self.build = build
        self.zip = zip
        self.size = size
        self.sha256 = sha256
        self.minimumSystem = minimumSystem
        self.cdhash = cdhash
    }

    public var appVersion: AppVersion? { AppVersion(version, build: build) }
}

/// Every check an update must pass, from the release's description to the bytes on disk.
/// Nothing here touches the network or the file system: what is checked is handed in.
public enum UpdateCheck {
    /// The release assets the updater needs.
    public static let manifestName = "update.json"
    public static let signatureName = "update.json.sig"

    /// Where a release's files are, from the repository's releases URL
    /// ("https://github.com/<owner>/<repo>/releases"). `latest/download/<name>` answers with
    /// that file from the newest published release, which GitHub's API is not involved in, so
    /// no API rate limit applies (60 requests an hour per network without signing in). The
    /// zip is fetched from the release the verified manifest names, never "latest" again.
    public struct Releases: Equatable, Sendable {
        public let base: URL

        /// nil unless https; plain http to 127.0.0.1 too with `allowsLoopback`, for the
        /// end-to-end harness's own feed. Never in a shipped build.
        public init?(_ base: URL, allowsLoopback: Bool = false) {
            guard base.scheme == "https" || (allowsLoopback && base.scheme == "http" && base.host == "127.0.0.1")
            else { return nil }
            self.base = base
        }

        public var manifest: URL { latest(UpdateCheck.manifestName) }
        public var signature: URL { latest(UpdateCheck.signatureName) }

        /// The zip a verified manifest signed for, in that version's release: tags are
        /// "v" + VERSION (publish-update.sh refuses any other).
        public func zip(for manifest: UpdateManifest) -> URL {
            base.appendingPathComponent("download").appendingPathComponent("v\(manifest.version)")
                .appendingPathComponent(manifest.zip)
        }

        /// The release's page on GitHub.
        public func page(version: String) -> URL {
            base.appendingPathComponent("tag").appendingPathComponent("v\(version)")
        }

        private func latest(_ name: String) -> URL {
            base.appendingPathComponent("latest").appendingPathComponent("download").appendingPathComponent(name)
        }
    }

    #if canImport(CryptoKit)
    /// The manifest, only if `signature` is the key's Ed25519 signature of exactly these
    /// bytes. Decoded after, never before: unsigned JSON is not looked at.
    public static func manifest(_ data: Data, signature: Data, publicKey: Data) -> UpdateManifest? {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: data) else { return nil }
        return try? JSONDecoder().decode(UpdateManifest.self, from: data)
    }
    #endif

    public enum Verdict: Equatable, Sendable {
        case install(AppVersion)
        case notNewer
        case needsNewerSystem(String)
        case invalid(String)
    }

    /// Whether a verified manifest is an update for this app on this system.
    public static func verdict(_ manifest: UpdateManifest, current: AppVersion,
                               system: OperatingSystemVersion) -> Verdict {
        guard let offered = manifest.appVersion else { return .invalid("version \(manifest.version) is not a version") }
        guard offered.isRelease(after: current) else { return .notNewer }
        guard let needed = AppVersion.numbers(manifest.minimumSystem), (1...3).contains(needed.count) else {
            return .invalid("its minimum macOS \(manifest.minimumSystem) is not a version")
        }
        let have = [system.majorVersion, system.minorVersion, system.patchVersion]
        for (index, part) in needed.enumerated() where index < have.count && part != have[index] {
            if part > have[index] { return .needsNewerSystem(manifest.minimumSystem) }
            break
        }
        let safeName = !manifest.zip.contains("/") && manifest.zip.hasSuffix(".zip") && manifest.zip.count < 200
        guard safeName, manifest.size > 0, manifest.size < 200_000_000,
              manifest.sha256.count == 64, manifest.sha256.allSatisfy(\.isHexDigit),
              (40...64).contains(manifest.cdhash.count), manifest.cdhash.allSatisfy(\.isHexDigit) else {
            return .invalid("the manifest's zip entry is malformed")
        }
        return .install(offered)
    }

    #if canImport(CryptoKit)
    /// The downloaded zip is the one the manifest signed for.
    public static func matches(_ zip: Data, _ manifest: UpdateManifest) -> Bool {
        guard zip.count == manifest.size else { return false }
        let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        return digest == manifest.sha256.lowercased()
    }
    #endif

    /// The unpacked app is this app, at the version the manifest promised, and exactly the
    /// code that was signed for.
    public static func bundleMatches(identifier: String?, version: String?, build: String?, cdhash: String?,
                                     expectedIdentifier: String, manifest: UpdateManifest) -> Bool {
        identifier == expectedIdentifier && version == manifest.version && build.flatMap(Int.init) == manifest.build
            && cdhash != nil && cdhash?.lowercased() == manifest.cdhash.lowercased()
    }

    #if canImport(CryptoKit)
    /// The code directory hash of the bundle at `url`, as codesign reports it; nil when it
    /// is not signed or cannot be read.
    public static func codeDirectoryHash(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, [], &info) == errSecSuccess,
              let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return nil }
        return hash.map { String(format: "%02x", $0) }.joined()
    }
    #endif

    /// The CPU types a Mach-O executable holds (`CPU_TYPE_ARM64`, `CPU_TYPE_X86_64`, ...),
    /// from its first bytes: one for a thin binary, each slice of a universal one. Empty
    /// for anything else.
    public static func architectures(ofExecutableHeader data: Data) -> Set<Int32> {
        func word(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard data.count >= offset + 4 else { return nil }
            let bytes = data.subdata(in: data.startIndex + offset ..< data.startIndex + offset + 4)
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            return bigEndian ? UInt32(bigEndian: value) : UInt32(littleEndian: value)
        }
        guard let magic = word(0, bigEndian: true) else { return [] }
        switch magic {
        case 0xCAFE_BABE, 0xCAFE_BABF:
            let stride = magic == 0xCAFE_BABE ? 20 : 32
            guard let count = word(4, bigEndian: true), count > 0, count < 16 else { return [] }
            var types: Set<Int32> = []
            for index in 0..<Int(count) {
                guard let type = word(8 + index * stride, bigEndian: true) else { return [] }
                types.insert(Int32(bitPattern: type))
            }
            return types
        case 0xCFFA_EDFE, 0xCEFA_EDFE:
            // MH_MAGIC_64 / MH_MAGIC written little-endian.
            return word(4, bigEndian: false).map { [Int32(bitPattern: $0)] } ?? []
        default:
            return []
        }
    }

    /// This process's CPU type, as `architectures(ofExecutableHeader:)` reports them.
    public static var currentArchitecture: Int32 {
        #if arch(arm64)
        return 0x0100_000C
        #else
        return 0x0100_0007
        #endif
    }

    /// When the automatic check is due: a day after the last one; a minute after launch if
    /// that day has already passed (or there never was one).
    public static let interval: TimeInterval = 24 * 60 * 60
    public static let afterLaunch: TimeInterval = 60

    public static func nextCheck(lastCheck: Date?, launched: Date) -> Date {
        let earliest = launched.addingTimeInterval(afterLaunch)
        guard let lastCheck else { return earliest }
        return max(lastCheck.addingTimeInterval(interval), earliest)
    }

    /// Why an install has to wait. Installing quits and relaunches the app, and quitting
    /// gives every microphone back: never mid-call, nor when it is not known whether a
    /// call is going on, nor while a mute is on that the user is counting on.
    public enum InstallBlock: Equatable, Sendable {
        case microphoneInUse
        /// Whether one is could not be read.
        case microphoneUnknown
        /// Muted, or unmuted only while a Hold to Talk key is down.
        case muted
    }

    /// `microphoneInUse`: nil when it could not be read. `callUnderWay`: a call not yet over,
    /// though nothing may be capturing this instant (a meeting app switching microphones
    /// stops one before it starts the next).
    public static func installBlock(microphoneInUse: Bool?, callUnderWay: Bool = false,
                                    muted: Bool) -> InstallBlock? {
        guard let microphoneInUse else { return .microphoneUnknown }
        if microphoneInUse || callUnderWay { return .microphoneInUse }
        if muted { return .muted }
        return nil
    }
}
