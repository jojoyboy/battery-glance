import CryptoKit
import Foundation
import Darwin

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, args.count == (command == "sign" ? 5 : 2) else {
    fatalError("Usage: sign.swift keygen KEY | public KEY | sign KEY TAG ZIP SIGNATURE")
}
let keyPath = URL(fileURLWithPath: args[1])
if command == "keygen" {
    umask(0o077)
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to: keyPath, options: .withoutOverwriting)
} else {
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(contentsOf: keyPath))
    switch command {
    case "public":
        print(key.publicKey.rawRepresentation.base64EncodedString())
    case "sign":
        let archive = try Data(contentsOf: URL(fileURLWithPath: args[3]))
        let signature = try key.signature(for: Data(args[2].utf8) + Data(SHA256.hash(data: archive)))
        try signature.write(to: URL(fileURLWithPath: args[4]))
    default:
        fatalError("Unknown command")
    }
}
