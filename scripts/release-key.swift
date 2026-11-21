// Ed25519 keys and signatures for OpenBeosound releases. Uses CryptoKit only.
//
//   swift scripts/release-key.swift generate <private-key-file>   create a key; prints the public key
//   swift scripts/release-key.swift public   <private-key-file>   print the public key again
//   swift scripts/release-key.swift sign     <private-key-file> <file>   print the file's signature
//
// Keys and signatures are base64. Keep the private key file out of the repository and backed up:
// without it, installed copies can no longer be updated.
import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func loadKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8),
          let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        fail("cannot read a private key from \(path)")
    }
    return key
}

let args = CommandLine.arguments.dropFirst()
switch (args.first, args.count) {
case ("generate", 2):
    let path = args[args.startIndex + 1]
    guard !FileManager.default.fileExists(atPath: path) else { fail("\(path) exists; refusing to overwrite a key") }
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8),
                                         attributes: [.posixPermissions: 0o600]) else { fail("cannot write \(path)") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case ("public", 2):
    print(loadKey(args[args.startIndex + 1]).publicKey.rawRepresentation.base64EncodedString())
case ("sign", 3):
    let key = loadKey(args[args.startIndex + 1])
    guard let data = FileManager.default.contents(atPath: args[args.startIndex + 2]) else { fail("cannot read the file to sign") }
    print(try key.signature(for: data).base64EncodedString())
default:
    fail("usage: release-key.swift generate <key> | public <key> | sign <key> <file>")
}
