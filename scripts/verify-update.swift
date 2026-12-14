// Verify the enclosure against the public key compiled into Daybreak.
import CryptoKit
import Foundation

struct InvalidUpdate: Error { let reason: String }
func require(_ value: Bool, _ reason: String) throws {
    if !value { throw InvalidUpdate(reason: reason) }
}
do {
    try require(CommandLine.arguments.count == 4, "Pass directory, owner/repository and version")
    let dir = URL(fileURLWithPath: CommandLine.arguments[1])
    let repo = CommandLine.arguments[2]
    let version = CommandLine.arguments[3]
    let archive = "Daybreak-\(version)-macOS.zip"
    let xml = try XMLDocument(contentsOf: dir.appendingPathComponent("appcast.xml"), options: [])
    let expectedID = ProcessInfo.processInfo.environment["BUNDLE_ID"] ?? "org.daybreak.inbox"
    guard let channel = xml.rootElement()?.elements(forName: "channel").first,
        let item = channel.elements(forName: "item").first,
        let enclosure = item.elements(forName: "enclosure").first,
        let signature = enclosure.attribute(forName: "sparkle:edSignature")?.stringValue.flatMap({
            Data(base64Encoded: $0)
        }
        ),
        let key = Data(
            base64Encoded: try String(contentsOfFile: "Resources/UpdatePublicKey.txt", encoding: .utf8)
                .trimmingCharacters(
                    in: .whitespacesAndNewlines))
    else { throw InvalidUpdate(reason: "Missing signed enclosure or public key") }
    try require(
        channel.elements(forName: "sparkle:bundleIdentifier").first?.stringValue == expectedID, "Wrong bundle ID")
    try require(item.elements(forName: "sparkle:shortVersionString").first?.stringValue == version, "Wrong version")
    try require(
        enclosure.attribute(forName: "url")?.stringValue
            == "https://github.com/\(repo)/releases/download/v\(version)/\(archive)", "Wrong release URL")
    let bytes = try Data(contentsOf: dir.appendingPathComponent(archive))
    try require(enclosure.attribute(forName: "length")?.stringValue == String(bytes.count), "Unexpected size")
    let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: key)
    try require(verifier.isValidSignature(signature, for: bytes), "Invalid update signature")
    print("Verified \(archive) with the Daybreak public key")
} catch {
    FileHandle.standardError.write(Data("Update verification failed. \(error)\n".utf8))
    exit(1)
}
