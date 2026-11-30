// Writes update.json and update.json.sig for a release zip: what the app's updater reads.
//
//   UPDATE_SIGNING_KEY=<base64> swift ReleaseUtils/sign-update.swift <zip> <version> <build> <minimum macOS> <out dir>
//
// Without UPDATE_SIGNING_KEY the key is read from this Mac's login keychain (see
// make-update-key.swift). The manifest's bytes are what is signed, exactly as written.
import CryptoKit
import Foundation

let args = CommandLine.arguments
guard args.count == 6, let build = Int(args[3]) else {
    print("usage: sign-update.swift <zip> <version> <build> <minimum macOS> <out dir>")
    exit(2)
}
let zipURL = URL(fileURLWithPath: args[1])
let out = URL(fileURLWithPath: args[5], isDirectory: true)

func keychainKey() -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = ["find-generic-password", "-s", "SimpleMuteMac Update Signing", "-w"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    try? process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

guard let encoded = ProcessInfo.processInfo.environment["UPDATE_SIGNING_KEY"].flatMap({ $0.isEmpty ? nil : $0 }) ?? keychainKey(),
      let raw = Data(base64Encoded: encoded),
      let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
    print("No signing key: set UPDATE_SIGNING_KEY or run make-update-key.swift on this Mac.")
    exit(1)
}
guard let zip = try? Data(contentsOf: zipURL) else {
    print("Cannot read \(zipURL.path)")
    exit(1)
}

let manifest: [String: Any] = [
    "version": args[2],
    "build": build,
    "zip": zipURL.lastPathComponent,
    "size": zip.count,
    "sha256": SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined(),
    "minimumSystem": args[4],
]
let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys, .prettyPrinted])
let signature = try key.signature(for: data)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
try data.write(to: out.appendingPathComponent("update.json"))
try signature.write(to: out.appendingPathComponent("update.json.sig"))
print("Signed \(zipURL.lastPathComponent) (\(zip.count) bytes) for \(args[2]) (build \(build))")
