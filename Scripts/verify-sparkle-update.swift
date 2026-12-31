import CryptoKit
import Foundation

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

guard CommandLine.arguments.count == 4 else {
    fail("Usage: swift Scripts/verify-sparkle-update.swift APPCAST ZIP INFO_PLIST")
}

let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) }
do {
    let document = try XMLDocument(contentsOf: paths[0], options: .nodeLoadExternalEntitiesNever)
    let enclosures = try document.nodes(forXPath: "/rss/channel/item/enclosure")
    guard enclosures.count == 1,
          let enclosure = enclosures.first as? XMLElement,
          let length = enclosure.attribute(forName: "length")?.stringValue.flatMap(Int.init),
          let encodedSignature = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue,
          let signature = Data(base64Encoded: encodedSignature) else {
        fail("Expected one Sparkle enclosure with an archive length and Ed25519 signature.")
    }

    let plist = try PropertyListSerialization.propertyList(
        from: Data(contentsOf: paths[2]), options: [], format: nil
    )
    guard let encodedKey = (plist as? [String: Any])?["SUPublicEDKey"] as? String,
          let keyData = Data(base64Encoded: encodedKey) else {
        fail("The app bundle is missing a valid Sparkle public key.")
    }

    let archive = try Data(contentsOf: paths[1], options: .mappedIfSafe)
    let key = try Curve25519.Signing.PublicKey(rawRepresentation: keyData)
    guard archive.count == length else { fail("The Sparkle archive length does not match the feed.") }
    guard key.isValidSignature(signature, for: archive) else { fail("The Sparkle archive signature is invalid.") }
    print("Verified Sparkle archive length and Ed25519 signature.")
} catch {
    fail("Could not verify the Sparkle feed, archive, and app bundle.")
}
