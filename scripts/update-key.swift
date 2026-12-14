// Signs release zips so Herdr Bar only installs updates you published.
//
//   swift scripts/update-key.swift public        print the public key (makes the key pair once)
//   swift scripts/update-key.swift sign <file>   write <file>.sig, an Ed25519 signature
//
// The private key lives at ~/.config/herdr-bar/update-signing-key, outside the
// repo. Back it up: without it, installed copies can't verify new updates
// and people would have to download the next release by hand.

import CryptoKit
import Foundation

let keyURL = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/herdr-bar/update-signing-key")

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func loadKey(create: Bool) -> Curve25519.Signing.PrivateKey {
    if let text = try? String(contentsOf: keyURL, encoding: .utf8),
       let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
       let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) {
        return key
    }
    guard create else { fail("no signing key at \(keyURL.path); run: swift scripts/update-key.swift public") }
    let key = Curve25519.Signing.PrivateKey()
    try? FileManager.default.createDirectory(at: keyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: keyURL.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8),
                                   attributes: [.posixPermissions: 0o600])
    FileHandle.standardError.write(Data("Made a new signing key at \(keyURL.path). Back it up.\n".utf8))
    return key
}

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "public":
    print(loadKey(create: true).publicKey.rawRepresentation.base64EncodedString())
case "sign":
    guard args.count == 2, let path = args.last else { fail("usage: sign <file>") }
    guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
    let signature = try loadKey(create: false).signature(for: data)
    try Data(signature.base64EncodedString().utf8).write(to: URL(fileURLWithPath: path + ".sig"))
    print("Signed \(path)")
default:
    fail("usage: update-key.swift public | sign <file>")
}
