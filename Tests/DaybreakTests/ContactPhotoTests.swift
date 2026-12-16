import Contacts
import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

@Test @MainActor func applePhotosRequireAnExplicitOptInEvenWithMacPermission() {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var checks = 0
    let permission = ContactPhotoPermission(
        status: {
            checks += 1
            return .authorized
        },
        request: {
            Issue.record("Already authorized")
            return false
        })
    let model = Model(folder: folder, contactPermission: permission)
    #expect(!model.useMacPhotos)
    model.photos.updateLocalAccess(enabled: model.useMacPhotos)
    #expect(checks == 0)
    #expect(model.photos.localAccess == nil)

    model.useMacPhotos = true
    #expect(model.photos.localAccess == .authorized)
    model.stop()
    let restored = Model(folder: folder, contactPermission: permission)
    #expect(restored.useMacPhotos)
    #expect(restored.photos.localAccess == .authorized)
    let revision = restored.photos.revision
    restored.useMacPhotos = false
    #expect(restored.photos.localAccess == nil)
    #expect(restored.photos.revision > revision)
    restored.stop()
    let disabled = Model(folder: folder, contactPermission: permission)
    defer { disabled.stop() }
    #expect(!disabled.useMacPhotos)
    #expect(disabled.photos.localAccess == nil)
    #expect(checks == 2)
}

@Test @MainActor func permissionChangesRefreshPhotosWithoutPromptingAgain() async {
    var status = CNAuthorizationStatus.notDetermined
    var requests = 0
    let permission = ContactPhotoPermission(
        status: { status },
        request: {
            requests += 1
            status = .denied
            return false
        })
    let photos = Portraits(folder: FileManager.default.temporaryDirectory, permission: permission)
    photos.updateLocalAccess(enabled: true)
    #expect(requests == 0)
    await photos.requestLocalPhotos()
    #expect(photos.localAccess == .denied)
    await photos.requestLocalPhotos()
    #expect(requests == 1)
    status = .authorized
    photos.updateLocalAccess(enabled: true)
    #expect(photos.localAccess == .authorized)
    let revision = photos.revision
    status = .denied
    photos.updateLocalAccess(enabled: true)
    #expect(photos.localAccess == .denied)
    #expect(photos.revision > revision)
    #expect(requests == 1)
}

@Test @MainActor func switchingOffDuringThePermissionPromptWinsOverALateGrant() async {
    var status = CNAuthorizationStatus.notDetermined
    weak var presented: Portraits?
    let permission = ContactPhotoPermission(
        status: { status },
        request: {
            presented?.updateLocalAccess(enabled: false)
            status = .authorized
            return true
        })
    let photos = Portraits(folder: FileManager.default.temporaryDirectory, permission: permission)
    presented = photos
    photos.updateLocalAccess(enabled: true)
    await photos.requestLocalPhotos()
    #expect(status == .authorized)
    #expect(photos.localAccess == nil)
}

@Test @MainActor func unsavedPhotosStaySeparateAndRespectPartialConsent() async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let photos = Portraits(folder: folder, permission: .init())
    func refresh(_ scopes: Set<String>, fail: String? = nil) async {
        let transport = Transport { request in
            let path = request.url?.path
            if path == fail { throw SyncFailure.signIn }
            if path == "/v1/otherContacts" {
                #expect(scopes.contains(GoogleAccess.otherContacts))
                return Data(
                    #"""
                    {"otherContacts":[
                      {"emailAddresses":[{"value":"saved@example.com"}],"photos":[{"url":"https://lh3.googleusercontent.com/other"}]},
                      {"emailAddresses":[{"value":"unsaved@example.com"}],"photos":[{"url":"https://lh3.googleusercontent.com/other"}]}
                    ]}
                    """#.utf8)
            }
            #expect(path == "/v1/people/me/connections")
            #expect(scopes.contains(GoogleAccess.contacts))
            return Data(
                #"""
                {"connections":[{"emailAddresses":[{"value":"saved@example.com"}],
                  "names":[{"displayName":"Friend"}],"photos":[{"url":"https://lh3.googleusercontent.com/saved"}]}]}
                """#.utf8)
        }
        photos.refresh(
            account: "me@example.com", credential: Credential(token: "test", scopes: scopes), transport: transport)
        if !scopes.contains(GoogleAccess.otherContacts) {
            #expect(photos.googlePhoto("unsaved@example.com") == nil)
        }
        while photos.loading { await Task.yield() }
    }
    let both: Set = [GoogleAccess.contacts, GoogleAccess.otherContacts]
    await refresh(both)
    #expect(photos.contacts.map(\.email) == ["saved@example.com"])
    #expect(photos.name("unsaved@example.com") == nil)
    #expect(photos.googlePhoto("saved@example.com")?.lastPathComponent == "saved")
    #expect(photos.googlePhoto("unsaved@example.com")?.lastPathComponent == "other")
    await refresh([GoogleAccess.contacts])
    #expect(!photos.hasOtherContactsAccess)
    #expect(photos.googlePhoto("unsaved@example.com") == nil)
    await refresh(both, fail: "/v1/otherContacts")
    #expect(photos.issue != nil)
    #expect(photos.googlePhoto("saved@example.com")?.lastPathComponent == "saved")
    await refresh([GoogleAccess.otherContacts])
    #expect(photos.contacts.isEmpty)
    #expect(photos.googlePhoto("unsaved@example.com") != nil)
    photos.forgetGoogle()
    #expect(photos.googlePhoto("unsaved@example.com") == nil)
}

private actor BrandRequests {
    private(set) var domains = [String]()
    func load(_ domain: String) -> Data {
        domains.append(domain)
        return Data(
            #"""
            <svg version="1.2" baseProfile="tiny-ps" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 20 20">
            <title>Brand</title><rect fill="blue" width="20" height="20"/></svg>
            """#.utf8)
    }
}

@Test @MainActor func brandLookupIsOptInAndCannotSupplyAnAddressPhoto() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let requests = BrandRequests()
    let photos = Portraits(folder: folder, permission: .init(), loadLogo: { await requests.load($0) })
    let email = "sender@brand.example"
    #expect(await photos.image(email, brandDomain: "brand.example") == nil)
    photos.useBrandLogos = true
    #expect(await photos.image(email, brandDomain: "other.example") == nil)
    #expect(await requests.domains.isEmpty)
    #expect(await photos.image(email, brandDomain: "brand.example") != nil)
    #expect(await photos.image("another@brand.example", brandDomain: "brand.example") != nil)
    #expect(await photos.image(email) == nil)
    #expect(await requests.domains == ["brand.example"])
    photos.useBrandLogos = false
    #expect(await photos.image(email, brandDomain: "brand.example") == nil)
    photos.useBrandLogos = true
    #expect(await photos.image(email, brandDomain: "brand.example") != nil)
    #expect(await requests.domains.count == 2)
}

@Test @MainActor func brandPreferenceSurvivesRelaunchAndStopsWhenPaused() async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = Model(folder: folder)
    #expect(!model.useBrandLogos && !model.photos.useBrandLogos)
    let mailbox = Mailbox(email: "me@example.org", cursor: "1")
    model.db.mailboxes = [mailbox]
    model.useBrandLogos = true
    model.stop()
    let restored = Model(folder: folder)
    defer { restored.stop() }
    await restored.restoreGmail { _, _ in Credential(token: "fixture") }
    #expect(restored.photos.useBrandLogos)
    restored.toggleSync(mailbox.id)
    #expect(restored.useBrandLogos && !restored.photos.useBrandLogos)
}
