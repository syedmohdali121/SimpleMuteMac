import CryptoKit
import Foundation

/// A release, as the app numbers it: the marketing version and the build counter that
/// rises with every release (`VERSION`, `BUILD`).
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]
    public let build: Int

    /// "0.8.0" and 10; nil for anything not plain dotted numbers.
    public init?(_ version: String, build: Int) {
        let pieces = version.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = pieces.compactMap { Int($0) }
        guard !pieces.isEmpty, numbers.count == pieces.count, numbers.allSatisfy({ $0 >= 0 }), build >= 0 else { return nil }
        parts = numbers
        self.build = build
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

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

    public init(version: String, build: Int, zip: String, size: Int, sha256: String, minimumSystem: String) {
        self.version = version
        self.build = build
        self.zip = zip
        self.size = size
        self.sha256 = sha256
        self.minimumSystem = minimumSystem
    }

    public var appVersion: AppVersion? { AppVersion(version, build: build) }
}

/// Every check an update must pass, from the release's description to the bytes on disk.
/// Nothing here touches the network or the file system: what is checked is handed in.
public enum UpdateCheck {
    /// The release assets the updater needs.
    public static let manifestName = "update.json"
    public static let signatureName = "update.json.sig"

    /// The latest release, from GitHub's `releases/latest` answer.
    public struct Release: Equatable, Sendable {
        public let tag: String
        public let page: URL
        /// Asset name to download URL.
        public let assets: [String: URL]
    }

    /// `allowsLoopback`: plain http to 127.0.0.1 counts as well, for the end-to-end
    /// harness's own feed. Never in a shipped build.
    public static func release(from json: Data, allowsLoopback: Bool = false) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let page = (object["html_url"] as? String).flatMap(URL.init(string:)),
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let list = object["assets"] as? [[String: Any]] else { return nil }
        var assets: [String: URL] = [:]
        for asset in list {
            guard let name = asset["name"] as? String,
                  let url = (asset["browser_download_url"] as? String).flatMap(URL.init(string:)),
                  url.scheme == "https" || (allowsLoopback && url.scheme == "http" && url.host == "127.0.0.1")
            else { continue }
            assets[name] = url
        }
        return Release(tag: tag, page: page, assets: assets)
    }

    /// The manifest, only if `signature` is the key's Ed25519 signature of exactly these
    /// bytes. Decoded after, never before: unsigned JSON is not looked at.
    public static func manifest(_ data: Data, signature: Data, publicKey: Data) -> UpdateManifest? {
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey),
              key.isValidSignature(signature, for: data) else { return nil }
        return try? JSONDecoder().decode(UpdateManifest.self, from: data)
    }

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
        guard current < offered, offered.build > current.build else { return .notNewer }
        let needed = manifest.minimumSystem.split(separator: ".").compactMap { Int($0) }
        let have = [system.majorVersion, system.minorVersion, system.patchVersion]
        for (index, part) in needed.enumerated() where index < have.count && part != have[index] {
            if part > have[index] { return .needsNewerSystem(manifest.minimumSystem) }
            break
        }
        let safeName = !manifest.zip.contains("/") && manifest.zip.hasSuffix(".zip") && manifest.zip.count < 200
        guard safeName, manifest.size > 0, manifest.size < 200_000_000,
              manifest.sha256.count == 64, manifest.sha256.allSatisfy(\.isHexDigit) else {
            return .invalid("the manifest's zip entry is malformed")
        }
        return .install(offered)
    }

    /// The downloaded zip is the one the manifest signed for.
    public static func matches(_ zip: Data, _ manifest: UpdateManifest) -> Bool {
        guard zip.count == manifest.size else { return false }
        let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        return digest == manifest.sha256.lowercased()
    }

    /// The unpacked app is this app, at the version the manifest promised.
    public static func bundleMatches(identifier: String?, version: String?, build: String?,
                                     expectedIdentifier: String, manifest: UpdateManifest) -> Bool {
        identifier == expectedIdentifier && version == manifest.version && build.flatMap(Int.init) == manifest.build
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

    /// Installing quits and relaunches the app: never while a microphone is in use.
    public static func mayInstall(microphoneInUse: Bool) -> Bool { !microphoneInUse }
}
