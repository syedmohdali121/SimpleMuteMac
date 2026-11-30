// Creates the Ed25519 key pair that signs SimpleMuteMac's updates.
//
//   swift ReleaseUtils/make-update-key.swift
//
// The private key goes into this Mac's login keychain (service "SimpleMuteMac Update
// Signing") and nowhere else; put it in the repository secret UPDATE_SIGNING_KEY with
//   security find-generic-password -s "SimpleMuteMac Update Signing" -w | gh secret set UPDATE_SIGNING_KEY
// The public key printed at the end goes into Sources/SimpleMuteMac/Updater.swift.
// Refuses to replace an existing key: every installed copy trusts only the one it shipped with.
import CryptoKit
import Foundation

let service = "SimpleMuteMac Update Signing"

func security(_ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    try! process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
}

if security(["find-generic-password", "-s", service, "-w"]).status == 0 {
    print("A key already exists in the keychain (\(service)); not replacing it.")
    exit(1)
}

let key = Curve25519.Signing.PrivateKey()
let added = security(["add-generic-password", "-a", "SimpleMuteMac", "-s", service,
                      "-w", key.rawRepresentation.base64EncodedString()])
guard added.status == 0 else {
    print("Could not store the key in the keychain (\(added.status)).")
    exit(1)
}
print("Private key stored in the login keychain as \"\(service)\".")
print("Public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
