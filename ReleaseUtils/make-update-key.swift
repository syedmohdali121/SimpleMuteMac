// Creates the Ed25519 key pair that signs SimpleMuteMac's updates.
//
//   swift ReleaseUtils/make-update-key.swift
//
// The private key goes into this Mac's login keychain (service "SimpleMuteMac Update
// Signing") and nowhere else: not CI, not a repository secret. It is handed to the keychain
// directly, never on a command line, and with no application trusted, so every read
// (sign-update.swift) asks first. Back it up from Keychain Access to somewhere offline:
// installed copies trust only the key they shipped with.
// The public key printed at the end goes into `Updater.publicKey`
// (Sources/SimpleMuteMac/Updater.swift).
// Refuses to replace an existing key.
import CryptoKit
import Foundation
import Security

let service = "SimpleMuteMac Update Signing"

// Looked up by its attributes only, so finding it does not read the key.
let lookup: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                             kSecAttrService as String: service,
                             kSecReturnAttributes as String: true]
if SecItemCopyMatching(lookup as CFDictionary, nil) == errSecSuccess {
    print("A key already exists in the keychain (\(service)); not replacing it.")
    exit(1)
}

let key = Curve25519.Signing.PrivateKey()
var access: SecAccess?
// An empty list trusts no application, not even this one: reading always asks.
guard SecAccessCreate(service as CFString, [] as CFArray, &access) == errSecSuccess, let access else {
    print("Could not create the keychain item's access list.")
    exit(1)
}
let item: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                           kSecAttrService as String: service,
                           kSecAttrAccount as String: "SimpleMuteMac",
                           kSecAttrLabel as String: service,
                           kSecAttrAccess as String: access,
                           kSecValueData as String: Data(key.rawRepresentation.base64EncodedString().utf8)]
let status = SecItemAdd(item as CFDictionary, nil)
guard status == errSecSuccess else {
    print("Could not store the key in the keychain (\(status)).")
    exit(1)
}
print("Private key stored in the login keychain as \"\(service)\".")
print("Public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
