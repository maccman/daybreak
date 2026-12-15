import AppKit
import Contacts
import DaybreakCore
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Only Google People API results can nominate a remote contact photo. No mail token, cookies or redirects.
private final class PortraitSession: NSObject, URLSessionTaskDelegate {
    static let session = URLSession(configuration: .ephemeral, delegate: PortraitSession(), delegateQueue: nil)
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private enum Thumbnails {
    static func prepare(_ data: Data) -> Data? {
        guard data.count <= 12_000_000, let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source, 0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ] as CFDictionary)
        else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? bytes as Data : nil
    }

    static func local(_ email: String) async -> Data? {
        await Task.detached(priority: .utility) {
            let status = CNContactStore.authorizationStatus(for: .contacts)
            guard status == .authorized else { return nil as Data? }
            let keys = [CNContactEmailAddressesKey, CNContactThumbnailImageDataKey] as [CNKeyDescriptor]
            let predicate = CNContact.predicateForContacts(matchingEmailAddress: email)
            let results = try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys)
            let matches = results?.filter { $0.emailAddresses.contains { ($0.value as String).lowercased() == email } }
            guard matches?.count == 1 else { return nil }
            return matches?.first?.thumbnailImageData
        }.value
    }

    static func download(_ url: URL) async throws -> Data? {
        guard PhotoContact.trustedPhoto(url) else { return nil }
        let (stream, response) = try await PortraitSession.session.bytes(for: URLRequest(url: url, timeoutInterval: 15))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.expectedContentLength < 3_000_000,
            response.mimeType?.hasPrefix("image/") == true
        else { return nil }
        var data = Data()
        for try await byte in stream {
            guard data.count < 3_000_000 else { return nil }
            data.append(byte)
        }
        return prepare(data)
    }
}

@MainActor
struct ContactPhotoPermission {
    var status: () -> CNAuthorizationStatus = { CNContactStore.authorizationStatus(for: .contacts) }
    var request: () async throws -> Bool = { try await CNContactStore().requestAccess(for: .contacts) }
}

@Observable @MainActor final class Portraits {
    private(set) var profile: PhotoContact?
    private(set) var contacts: [PhotoContact] = []
    private var directory: [String: PhotoContact] = [:]
    // Other contacts must never become address suggestions or affect inbox triage.
    private var otherPhotos: [String: URL] = [:]
    private(set) var hasOtherContactsAccess = false
    private(set) var revision = 0
    private(set) var localAccess: CNAuthorizationStatus?
    private let permission: ContactPhotoPermission
    var issue: String?
    private(set) var loading = false
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var cache = NSCache<NSString, NSImage>()
    @ObservationIgnored private var logos: [String: (expires: Date, task: Task<Data?, Never>)] = [:]
    private let loadLogo: @Sendable (String) async -> Data?
    var useBrandLogos = false {
        didSet {
            guard useBrandLogos != oldValue else { return }
            clearLogos()
            reset()
        }
    }
    private let base: URL
    init(
        folder: URL, permission: ContactPhotoPermission,
        loadLogo: @escaping @Sendable (String) async -> Data? = BrandLogo.load
    ) {
        self.permission = permission
        self.loadLogo = loadLogo
        base = folder.appendingPathComponent("Photos")
    }
    private var remote: URL { base.appendingPathComponent("Google") }
    private var personal: URL { base.appendingPathComponent("Custom") }

    func reset() {
        revision += 1
        cache.removeAllObjects()
    }
    func forgetGoogle() {
        job?.cancel()
        clearLogos()
        loading = false
        issue = nil
        profile = nil
        contacts = []
        directory = [:]
        otherPhotos = [:]
        hasOtherContactsAccess = false
        try? FileManager.default.removeItem(at: remote)
        reset()
    }

    // Only the switch can trigger a prompt. Activation just refreshes a prior opt-in.
    func requestLocalPhotos() async {
        guard localAccess == .notDetermined else { return }
        _ = try? await permission.request()
        guard localAccess != nil else { return }  // Switched off while the prompt was open.
        updateLocalAccess(enabled: true)
    }

    func updateLocalAccess(enabled: Bool) {
        let status = enabled ? permission.status() : nil
        guard status != localAccess else { return }
        let wasAuthorized = localAccess == .authorized
        localAccess = status
        if wasAuthorized != (status == .authorized) { reset() }
    }

    func refresh(account: String, credential: Credential, transport: Transport = .live) {
        job?.cancel()
        let permissions = credential.scopes ?? []
        hasOtherContactsAccess = permissions.contains(GoogleAccess.otherContacts)
        if !hasOtherContactsAccess && !otherPhotos.isEmpty {
            otherPhotos.removeAll()
            reset()
        }
        guard
            permissions.contains(GoogleAccess.profile) || permissions.contains(GoogleAccess.contacts)
                || hasOtherContactsAccess
        else {
            forgetGoogle()
            return
        }
        loading = true
        issue = nil
        job = Task {
            do {
                let service = Service(token: try await credential.access(), transport: transport)
                let own =
                    permissions.contains(GoogleAccess.profile) ? try? await service.ownProfile(account: account) : nil
                try Task.checkCancellation()
                profile = own
                let saved = permissions.contains(GoogleAccess.contacts) ? try? await service.googleContacts() : []
                try Task.checkCancellation()
                if let saved {
                    contacts = saved
                    directory = Dictionary(uniqueKeysWithValues: saved.map { ($0.email, $0) })
                }
                if hasOtherContactsAccess { reset() }
                let others = hasOtherContactsAccess ? try? await service.googleContacts(other: true) : []
                try Task.checkCancellation()
                otherPhotos = Dictionary(uniqueKeysWithValues: (others ?? []).map { ($0.email, $0) }).compactMapValues(
                    \.photo)
                if saved == nil || others == nil || (permissions.contains(GoogleAccess.profile) && own == nil) {
                    issue = "Some Google photos are unavailable. Choose Manage → Refresh Contacts to try again."
                }
            } catch {
                guard !Task.isCancelled else { return }
                issue = "Couldn’t load Google Contacts. Choose Manage → Refresh Contacts to try again."
            }
            if !Task.isCancelled {
                loading = false
                reset()
            }
        }
    }

    func name(_ email: String?) -> String? {
        guard let email else { return nil }
        return profile?.email == email ? profile?.name : directory[email]?.name
    }

    func googlePhoto(_ email: String) -> URL? {
        if profile?.email == email { return profile?.photo }
        return directory[email]?.photo ?? otherPhotos[email]
    }

    private func file(_ key: String, in directory: URL) -> URL {
        let hash = Data(key.utf8).sha256Hex
        return directory.appendingPathComponent(hash + ".png")
    }
    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
    func hasCustom(_ email: String) -> Bool {
        FileManager.default.fileExists(atPath: file(email, in: personal).path)
    }

    func customize(_ email: String, remove: Bool = false) throws {
        let key = try Address.email(email)
        let url = file(key, in: personal)
        if remove {
            if hasCustom(key) { try FileManager.default.removeItem(at: url) }
        } else {
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            guard (try chosen.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 12_000_000,
                let data = Thumbnails.prepare(try Data(contentsOf: chosen))
            else { throw Problem("Choose an image under 12 MB.") }
            try write(data, to: url)
        }
        reset()
    }

    private func clearLogos() {
        for entry in logos.values { entry.task.cancel() }
        logos.removeAll()
    }

    private func logo(_ domain: String) async -> NSImage? {
        if let entry = logos[domain], entry.expires > .now {
            return await entry.task.value.flatMap(NSImage.init(data:))
        }
        if logos.count >= 256, let oldest = logos.min(by: { $0.value.expires < $1.value.expires }) {
            logos.removeValue(forKey: oldest.key)?.task.cancel()
        }
        let task = Task(priority: .utility) { [loadLogo] in await loadLogo(domain) }
        logos[domain] = (Date.now.addingTimeInterval(900), task)
        return await task.value.flatMap(NSImage.init(data:))
    }

    func image(_ email: String, brandDomain: String? = nil) async -> NSImage? {
        let current = revision
        if let cached = cache.object(forKey: email as NSString) { return cached }
        var result = NSImage(contentsOf: file(email, in: personal))
        if result == nil, localAccess == .authorized, let data = await Thumbnails.local(email) {
            result = NSImage(data: data)
        }
        if result == nil, let url = googlePhoto(email), current == revision, !Task.isCancelled {
            let thumb = file(email + "\n" + url.absoluteString, in: remote)
            result = NSImage(contentsOf: thumb)
            if result == nil, let bytes = try? await Thumbnails.download(url), current == revision, !Task.isCancelled {
                try? write(bytes, to: thumb)
                result = NSImage(data: bytes)
            }
        }
        guard current == revision, !Task.isCancelled else { return nil }
        if let result {
            cache.countLimit = 400
            cache.setObject(result, forKey: email as NSString)
            return result
        }
        // Never cache a domain logo under an address. Another message from it may fail DMARC.
        guard useBrandLogos, !loading, let brandDomain, email.hasSuffix("@" + brandDomain) else { return nil }
        let brand = await logo(brandDomain)
        return current == revision && !Task.isCancelled ? brand : nil
    }
}
