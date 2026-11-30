// Writes update.json and update.json.sig for a release zip: what the app's updater reads.
//
//   swift ReleaseUtils/sign-update.swift <SimpleMuteMac-X.Y.Z-N.zip> <out dir>
//
// Run on the Mac holding the key (make-update-key.swift); the keychain asks before handing
// it over. Usually through publish-update.sh. The version, build, minimum macOS and code
// directory hash come from the app inside the zip. Refuses a key other than the one the
// app trusts (`Updater.publicKey`), so a release can never be signed into one no
// installed copy accepts. The manifest's bytes are what is signed, exactly as written.
import CryptoKit
import Foundation
import Security

func fail(_ message: String) -> Never {
    print(message)
    exit(1)
}

func run(_ path: String, _ arguments: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}

let args = CommandLine.arguments
guard args.count == 3 else {
    print("usage: sign-update.swift <zip> <out dir>")
    exit(2)
}
let zipURL = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[2], isDirectory: true)

// The key the app trusts, from its source.
let updater = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/SimpleMuteMac/Updater.swift")
guard let source = try? String(contentsOf: updater, encoding: .utf8),
      let line = source.split(separator: "\n").first(where: { $0.contains("// update-public-key") }),
      let quoted = line.split(separator: "\"").dropFirst().first,
      let trusted = Data(base64Encoded: String(quoted)), trusted.count == 32 else {
    fail("Cannot find the trusted public key (`// update-public-key`) in \(updater.path).")
}

// The app inside the zip.
let work = FileManager.default.temporaryDirectory.appendingPathComponent("sign-update-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: work) }
guard let zip = try? Data(contentsOf: zipURL) else { fail("Cannot read \(zipURL.path)") }
guard run("/usr/bin/ditto", ["-x", "-k", zipURL.path, work.path]) else { fail("Cannot unpack \(zipURL.path)") }
let app = work.appendingPathComponent("SimpleMuteMac.app")
guard (try? FileManager.default.contentsOfDirectory(atPath: work.path)) == ["SimpleMuteMac.app"] else {
    fail("The zip must hold SimpleMuteMac.app and nothing else.")
}
guard run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path]) else { fail("The app's code signature is broken.") }
guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
      let version = info["CFBundleShortVersionString"] as? String,
      let build = (info["CFBundleVersion"] as? String).flatMap(Int.init),
      let minimum = info["LSMinimumSystemVersion"] as? String else { fail("The app's Info.plist is incomplete.") }
guard zipURL.lastPathComponent == "SimpleMuteMac-\(version)-\(build).zip" else {
    fail("\(zipURL.lastPathComponent) holds SimpleMuteMac \(version) (build \(build)).")
}
var code: SecStaticCode?
var signing: CFDictionary?
guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
      SecCodeCopySigningInformation(code, [], &signing) == errSecSuccess,
      let unique = (signing as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else {
    fail("Cannot read the app's code directory hash.")
}

// The key, from the keychain, which asks first.
let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: "SimpleMuteMac Update Signing",
                            kSecReturnData as String: true]
var item: CFTypeRef?
guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
      let stored = item as? Data, let raw = Data(base64Encoded: stored),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
    fail("No signing key in the keychain, or access was refused. See make-update-key.swift.")
}
guard key.publicKey.rawRepresentation == trusted else {
    fail("This key is not the one SimpleMuteMac trusts (Updater.publicKey); nothing was signed.")
}

let manifest: [String: Any] = [
    "version": version,
    "build": build,
    "zip": zipURL.lastPathComponent,
    "size": zip.count,
    "sha256": SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined(),
    "minimumSystem": minimum,
    "cdhash": unique.map { String(format: "%02x", $0) }.joined(),
]
let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .prettyPrinted])
let signature = try key.signature(for: data)
guard (try? Curve25519.Signing.PublicKey(rawRepresentation: trusted))?.isValidSignature(signature, for: data) == true else {
    fail("The signature does not verify with the trusted key; nothing was written.")
}
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try data.write(to: out.appendingPathComponent("update.json"))
try signature.write(to: out.appendingPathComponent("update.json.sig"))
print("Signed \(zipURL.lastPathComponent) (\(zip.count) bytes): SimpleMuteMac \(version) (build \(build)), macOS \(minimum)+")
