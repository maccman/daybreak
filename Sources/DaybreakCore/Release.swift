import CryptoKit
import Foundation
import Security

package struct Release: Sendable {
    package let version: String
    let repository: String
    var filename: String { "Daybreak-\(version)-macOS.dmg" }

    static func parse(_ text: String) -> [Int]? {
        guard text.matches(#"^[0-9]{1,8}\.[0-9]{1,8}\.[0-9]{1,8}$"#), !text.contains(where: \.isNewline) else {
            return nil
        }
        return text.split(separator: ".").compactMap { Int($0) }
    }

    package static func find(repository: String, current: String, transport: Transport = .live) async throws -> Release?
    {
        guard repository.matches(#"^[a-zA-Z0-9_-]+/[a-zA-Z0-9_][a-zA-Z0-9_.-]*$"#), let local = parse(current),
            let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")
        else {
            throw Problem("Build has no valid GitHub release channel.")
        }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Daybreak-macOS", forHTTPHeaderField: "User-Agent")
        let data = try await transport.fetch(request)
        let response = try JSON(data: data)
        let tag = try response.required("tag_name")
        guard tag.hasPrefix("v"), let latest = parse(String(tag.dropFirst())), local.lexicographicallyPrecedes(latest)
        else { return nil }
        let release = Release(version: String(tag.dropFirst()), repository: repository)
        let names = response["assets"].items.map { $0["name"].text }
        guard names.contains(release.filename), names.contains("SHA256SUMS.txt") else {
            throw Problem("Release is missing required assets.")
        }
        return release
    }

    func verify(_ data: Data, manifest: String) throws {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard
            manifest.split(whereSeparator: \.isNewline).contains(where: { line in
                line.split(whereSeparator: \.isWhitespace).map(String.init) == [digest, filename]
            })
        else { throw Problem("Update failed SHA-256 verification.") }
    }

    private static func teamID() -> String? {
        let flags = SecCSFlags(rawValue: 0)
        var me: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf(flags, &me) == errSecSuccess, let me,
            SecCodeCopyStaticCode(me, flags, &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
            let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
            team.matches(#"^[A-Z0-9]{10}$"#)
        else { return nil }
        return team
    }
    package static var canVerify: Bool { teamID() != nil }

    /// Only open a disk image signed with this app's Developer ID team and explicit image identifier.
    package func download() async throws -> URL {
        guard let team = Self.teamID(), let bundle = Bundle.main.bundleIdentifier,
            bundle.matches(#"^[A-Za-z0-9.-]+$"#)
        else { throw Problem("Developer ID signature required to verify updates.") }
        let base = "https://github.com/\(repository)/releases/download/v\(version)/"
        let session = URLSession(configuration: .ephemeral, delegate: ReleaseRedirects(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        func fetch(_ name: String) async throws -> Data {
            guard let address = URL(string: base + name) else { throw Problem("Invalid release address.") }
            let (data, response) = try await session.data(from: address)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Problem("Could not download release asset.")
            }
            return data
        }
        let manifest = try await fetch("SHA256SUMS.txt")
        let image = try await fetch(filename)
        try verify(image, manifest: String(decoding: manifest, as: UTF8.self))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let path = dir.appendingPathComponent(filename)
        try image.write(to: path, options: .atomic)
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: 0)
        let rule =
            "anchor apple generic and identifier \"\(bundle).dmg\" and certificate leaf[subject.OU] = \"\(team)\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecStaticCodeCreateWithPath(path as CFURL, flags, &code) == errSecSuccess, let code,
            SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess, let requirement,
            SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
        else {
            try? FileManager.default.removeItem(at: dir)
            throw Problem("The disk image does not match the installed developer signature.")
        }
        return path
    }
}

private final class ReleaseRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let trusted = ["github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com"]
        completionHandler(request.url?.scheme == "https" && trusted.contains(request.url?.host ?? "") ? request : nil)
    }
}
