#if canImport(CryptoKit)
import CryptoKit
#endif
import XCTest
@testable import SimpleMuteCore

final class UpdateCheckTests: XCTestCase {
    #if canImport(CryptoKit)
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: Data { key.publicKey.rawRepresentation }
    #endif
    private let cdhash = String(repeating: "ab", count: 20)

    private func manifest(version: String = "0.8.0", build: Int = 10, zip: Data = Data("zip".utf8),
                          minimum: String = "13.0") -> (UpdateManifest, Data) {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        #else
        let digest = String(repeating: "a", count: 64)
        #endif
        let m = UpdateManifest(version: version, build: build, zip: "SimpleMuteMac-\(version)-\(build).zip",
                               size: zip.count, sha256: digest, minimumSystem: minimum, cdhash: cdhash)
        return (m, try! JSONEncoder().encode(m))
    }

    func testVersionsCompareByNumberThenBuild() {
        let v = { (s: String, b: Int) in AppVersion(s, build: b)! }
        XCTAssertLessThan(v("0.9.0", 9), v("0.10.0", 10), "numbers, not text")
        XCTAssertLessThan(v("0.8.0", 10), v("0.8.0", 11))
        XCTAssertEqual(v("1.0", 5), v("1.0.0", 5))
        XCTAssertNil(AppVersion("0.8.0-beta", build: 1))
        XCTAssertNil(AppVersion("", build: 1))
        XCTAssertNil(AppVersion("0.+8.0", build: 1), "digits only")
        XCTAssertNil(AppVersion("0. 8", build: 1))
        XCTAssertNil(AppVersion("0..8", build: 1))
    }

    // Signatures and hashes are checked with CryptoKit, so only on a Mac.
    #if canImport(CryptoKit)
    func testOnlyASignedManifestIsRead() throws {
        let (expected, data) = manifest()
        let signature = try key.signature(for: data)
        XCTAssertEqual(UpdateCheck.manifest(data, signature: signature, publicKey: publicKey), expected)

        var tampered = data
        tampered[tampered.startIndex] ^= 1
        XCTAssertNil(UpdateCheck.manifest(tampered, signature: signature, publicKey: publicKey), "changed after signing")
        let other = try Curve25519.Signing.PrivateKey().signature(for: data)
        XCTAssertNil(UpdateCheck.manifest(data, signature: other, publicKey: publicKey), "signed by another key")
        XCTAssertNil(UpdateCheck.manifest(data, signature: Data(), publicKey: publicKey))
    }

    func testTheZipMustBeTheOneSignedFor() {
        let zip = Data("the real zip".utf8)
        let (m, _) = manifest(zip: zip)
        XCTAssertTrue(UpdateCheck.matches(zip, m))
        XCTAssertFalse(UpdateCheck.matches(Data("the real zap".utf8), m), "same size, other bytes")
        XCTAssertFalse(UpdateCheck.matches(zip + Data([0]), m))
    }
    #endif

    func testOnlyANewerReleaseForThisSystemIsOffered() {
        let current = AppVersion("0.7.0", build: 9)!
        let system = OperatingSystemVersion(majorVersion: 14, minorVersion: 2, patchVersion: 0)
        XCTAssertEqual(UpdateCheck.verdict(manifest().0, current: current, system: system), .install(AppVersion("0.8.0", build: 10)!))
        XCTAssertEqual(UpdateCheck.verdict(manifest(version: "0.7.0", build: 9).0, current: current, system: system), .notNewer)
        XCTAssertEqual(UpdateCheck.verdict(manifest(version: "0.6.0", build: 8).0, current: current, system: system), .notNewer,
                       "never a downgrade")
        XCTAssertEqual(UpdateCheck.verdict(manifest(version: "0.8.0", build: 9).0, current: current, system: system), .notNewer,
                       "a newer version must carry a newer build")
        XCTAssertEqual(UpdateCheck.verdict(manifest(version: "0.7.0", build: 10).0, current: current, system: system), .notNewer,
                       "a rebuild of the same version is not an update")
        guard case .invalid = UpdateCheck.verdict(manifest(minimum: "unknown").0, current: current, system: system),
              case .invalid = UpdateCheck.verdict(manifest(minimum: "13.x").0, current: current, system: system),
              case .invalid = UpdateCheck.verdict(manifest(minimum: "13.+1").0, current: current, system: system) else {
            return XCTFail("a minimum macOS that is not a version must not mean no minimum")
        }
        XCTAssertEqual(UpdateCheck.verdict(manifest(minimum: "15.0").0, current: current, system: system), .needsNewerSystem("15.0"))
        XCTAssertEqual(UpdateCheck.verdict(manifest(minimum: "14.1").0, current: current, system: system), .install(AppVersion("0.8.0", build: 10)!))

        let bad = UpdateManifest(version: "0.8.0", build: 10, zip: "../../evil.zip", size: 3, sha256: String(repeating: "a", count: 64),
                                 minimumSystem: "13.0", cdhash: cdhash)
        guard case .invalid = UpdateCheck.verdict(bad, current: current, system: system) else {
            return XCTFail("a zip name with a path is refused")
        }
    }

    func testTheUnpackedAppMustBeThisAppAtThePromisedVersion() {
        let (m, _) = manifest()
        let id = "io.github.syedmohdali121.simplemutemac"
        let match = { (identifier: String, build: String, hash: String?) in
            UpdateCheck.bundleMatches(identifier: identifier, version: "0.8.0", build: build, cdhash: hash,
                                      expectedIdentifier: id, manifest: m)
        }
        XCTAssertTrue(match(id, "10", cdhash))
        XCTAssertTrue(match(id, "10", cdhash.uppercased()))
        XCTAssertFalse(match("com.example.other", "10", cdhash))
        XCTAssertFalse(match(id, "11", cdhash))
        XCTAssertFalse(match(id, "10", String(repeating: "cd", count: 20)), "same metadata, other code")
        XCTAssertFalse(match(id, "10", nil), "unsigned")
    }

    func testExecutableArchitecturesAreReadFromTheHeader() {
        let arm64: Int32 = 0x0100_000C, x86: Int32 = 0x0100_0007
        func le(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.littleEndian, Array.init) }
        func be(_ v: UInt32) -> [UInt8] { withUnsafeBytes(of: v.bigEndian, Array.init) }
        let thin = Data(le(0xFEED_FACF) + le(UInt32(arm64)) + [UInt8](repeating: 0, count: 24))
        XCTAssertEqual(UpdateCheck.architectures(ofExecutableHeader: thin), [arm64])
        var fat = be(0xCAFE_BABE) + be(2)
        for type in [x86, arm64] { fat += be(UInt32(type)) + [UInt8](repeating: 0, count: 16) }
        XCTAssertEqual(UpdateCheck.architectures(ofExecutableHeader: Data(fat)), [arm64, x86])
        XCTAssertEqual(UpdateCheck.architectures(ofExecutableHeader: Data("#!/bin/sh\n".utf8)), [])
        XCTAssertEqual(UpdateCheck.architectures(ofExecutableHeader: Data(be(0xCAFE_BABE) + be(3))), [], "cut short")
    }

    func testReleaseFilesComeFromDownloadLinksNotTheAPI() {
        let releases = UpdateCheck.Releases(URL(string: "https://github.com/x/y/releases")!)!
        XCTAssertEqual(releases.manifest.absoluteString, "https://github.com/x/y/releases/latest/download/update.json")
        XCTAssertEqual(releases.signature.absoluteString, "https://github.com/x/y/releases/latest/download/update.json.sig")
        let manifest = UpdateManifest(version: "1.3.1", build: 19, zip: "SimpleMuteMac-1.3.1-19.zip", size: 1,
                                      sha256: String(repeating: "a", count: 64), minimumSystem: "13.0",
                                      cdhash: String(repeating: "b", count: 40))
        XCTAssertEqual(releases.zip(for: manifest).absoluteString,
                       "https://github.com/x/y/releases/download/v1.3.1/SimpleMuteMac-1.3.1-19.zip",
                       "the zip comes from the release the signed manifest names, not from latest")
        XCTAssertEqual(releases.page(version: "1.3.1").absoluteString, "https://github.com/x/y/releases/tag/v1.3.1")
    }

    func testReleaseFilesAreReadOverHTTPSOnly() {
        XCTAssertNil(UpdateCheck.Releases(URL(string: "http://github.com/x/y/releases")!), "not over plain http")
        XCTAssertNil(UpdateCheck.Releases(URL(string: "http://example.com/releases")!, allowsLoopback: true),
                     "the harness's exception is for 127.0.0.1 only")
        XCTAssertNil(UpdateCheck.Releases(URL(string: "http://127.0.0.1:8123")!))
        XCTAssertNotNil(UpdateCheck.Releases(URL(string: "http://127.0.0.1:8123")!, allowsLoopback: true))
        XCTAssertNil(UpdateCheck.Releases(URL(string: "file:///tmp/releases")!, allowsLoopback: true))
    }

    func testChecksAreDailyAndAMinuteAfterLaunch() {
        let launch = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertEqual(UpdateCheck.nextCheck(lastCheck: nil, launched: launch), launch.addingTimeInterval(60))
        let recent = launch.addingTimeInterval(-3600)
        XCTAssertEqual(UpdateCheck.nextCheck(lastCheck: recent, launched: launch), recent.addingTimeInterval(86_400))
        let old = launch.addingTimeInterval(-200_000)
        XCTAssertEqual(UpdateCheck.nextCheck(lastCheck: old, launched: launch), launch.addingTimeInterval(60))
    }

    func testInstallingWaitsForTheCallAndForAMuteToBeLifted() {
        XCTAssertEqual(UpdateCheck.installBlock(microphoneInUse: true, muted: false), .microphoneInUse)
        XCTAssertEqual(UpdateCheck.installBlock(microphoneInUse: nil, muted: false), .microphoneUnknown, "unknown is not idle")
        XCTAssertEqual(UpdateCheck.installBlock(microphoneInUse: false, muted: true), .muted)
        XCTAssertNil(UpdateCheck.installBlock(microphoneInUse: false, muted: false))
        XCTAssertEqual(UpdateCheck.installBlock(microphoneInUse: false, callUnderWay: true, muted: false), .microphoneInUse,
                       "nothing capturing for a moment mid-call, as when switching microphones, is not the call over")
        XCTAssertEqual(UpdateCheck.installBlock(microphoneInUse: nil, callUnderWay: true, muted: false), .microphoneUnknown)
    }
}
