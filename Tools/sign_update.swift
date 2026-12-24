// Ed25519 release signing for KryCommander updates (macOS only, no dependencies).
//
//   swift Tools/sign_update.swift generate            make the key pair; private key goes to the login Keychain, public key is printed
//   swift Tools/sign_update.swift sign <dmg>          write <dmg>.sig (one base64 line)
//   swift Tools/sign_update.swift verify <dmg> [pub]  check <dmg>.sig against Resources/update_public_key.txt (or [pub])
//   swift Tools/sign_update.swift export <file>       back up the private key (base64, mode 0600); keep the file offline
//   swift Tools/sign_update.swift import <file>       restore a backup into the Keychain
//
// The private key lives only in the login Keychain (and in your own offline backup). Never commit it.
import CryptoKit
import Foundation
import Security

let service = "KryCommander Update Signing", account = "ed25519"

func die(_ msg: String) -> Never {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
    exit(1)
}

func query() -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
     kSecAttrSynchronizable as String: false]
}

func loadKey() -> Curve25519.Signing.PrivateKey {
    var q = query()
    q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
    var out: AnyObject?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data,
          let text = String(data: d, encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    else { die("No signing key in the login Keychain. Run: swift Tools/sign_update.swift generate (or import)") }
    return key
}

func store(_ key: Curve25519.Signing.PrivateKey) {
    var q = query()
    q[kSecReturnData as String] = false
    if SecItemCopyMatching(q as CFDictionary, nil) == errSecSuccess { die("A signing key already exists in the Keychain; refusing to overwrite it.") }
    var add = query()
    add[kSecValueData as String] = Data(key.rawRepresentation.base64EncodedString().utf8)
    add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { die("Could not write to the Keychain.") }
}

func publicText(_ key: Curve25519.Signing.PrivateKey) -> String { key.publicKey.rawRepresentation.base64EncodedString() }

func read(_ path: String) -> Data {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { die("Cannot read \(path)") }
    return d
}

let args = Array(CommandLine.arguments.dropFirst())
switch (args.first, args.count) {
case ("generate", 1):
    let key = Curve25519.Signing.PrivateKey()
    store(key)
    print("Public key (put this single line in Resources/update_public_key.txt):")
    print(publicText(key))
    print("Back up the private key now: swift Tools/sign_update.swift export <file>")
case ("sign", 2):
    let sig = try loadKey().signature(for: read(args[1]))
    try Data((sig.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: args[1] + ".sig"), options: .atomic)
    print("Wrote \(args[1]).sig")
case ("verify", 2...3):
    let pubPath = args.count == 3 ? args[2] : URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/update_public_key.txt").path
    let t = { (d: Data) in String(decoding: d, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
    guard let pubRaw = Data(base64Encoded: t(read(pubPath))), pubRaw.count == 32,
          let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubRaw) else { die("\(pubPath) does not hold a valid public key.") }
    guard let sig = Data(base64Encoded: t(read(args[1] + ".sig"))), sig.count == 64 else { die("\(args[1]).sig is not a valid signature.") }
    guard pub.isValidSignature(sig, for: read(args[1])) else { die("Signature does NOT match.") }
    print("Signature OK")
case ("export", 2):
    let path = args[1]
    guard !FileManager.default.fileExists(atPath: path) else { die("\(path) exists; refusing to overwrite.") }
    let key = loadKey()
    guard FileManager.default.createFile(atPath: path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8),
                                         attributes: [.posixPermissions: 0o600]) else { die("Cannot write \(path)") }
    print("Private key written to \(path) (0600). Store it offline; never commit it.")
case ("import", 2):
    let text = String(decoding: read(args[1]), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let raw = Data(base64Encoded: text), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { die("Not a valid private key file.") }
    store(key)
    print("Imported. Public key: \(publicText(key))")
default:
    die("usage: sign_update.swift generate | sign <dmg> | verify <dmg> [public-key-file] | export <file> | import <file>")
}
