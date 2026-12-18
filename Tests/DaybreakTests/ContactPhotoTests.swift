import Contacts
import DaybreakCore
import Foundation
import Testing

@testable import Daybreak

@Test @MainActor func onlyOfficialReleaseBundlesCanRequestAppleContacts() {
    let revision = String(repeating: "a", count: 40)
    var info = ["CFBundleIdentifier": "org.daybreak.inbox"]
    #expect(ContactPhotoPermission.production(in: nil) == nil)
    #expect(ContactPhotoPermission.production(in: info) == nil)
    info["DaybreakSourceRevision"] = "invalid"
    #expect(ContactPhotoPermission.production(in: info) == nil)
    info["DaybreakSourceRevision"] = revision
    #expect(ContactPhotoPermission.production(in: info) != nil)
    info["CFBundleIdentifier"] = "org.daybreak.preview"
    #expect(ContactPhotoPermission.production(in: info) == nil)
}

@Test @MainActor func developmentIgnoresEvenAPreviousOptInWithoutChangingIt() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = Model(folder: folder)
    model.db.preferences.useMacPhotos = true
    model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
    model.appActive = true
    await model.refreshContactPhotos()
    #expect(!model.useMacPhotos && model.photos.localAccess == nil)
    model.stop()
    #expect(try model.store.load().preferences.useMacPhotos == true)
}

@Test @MainActor func firstRealAccountRequestsApplePhotosOnceInForeground() async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    var status = CNAuthorizationStatus.notDetermined
    var checks = 0
    var requests = 0
    let permission = ContactPhotoPermission(
        status: {
            checks += 1
            return status
        },
        request: {
            requests += 1
            status = .authorized
            return true
        })
    let model = Model(folder: folder, contactPermission: permission)
    defer { model.stop() }
    model.appActive = true
    await model.refreshContactPhotos()
    #expect(checks == 0 && requests == 0)
    model.appActive = false
    model.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
    await model.refreshContactPhotos()
    #expect(requests == 0)
    model.appActive = true
    await model.refreshContactPhotos()
    #expect(requests == 1 && model.photos.localAccess == .authorized)
    model.db.mailboxes.append(Mailbox(email: "work@example.org", cursor: "2"))
    await model.refreshContactPhotos()
    #expect(requests == 1)
    let revision = model.photos.revision
    model.db.mailboxes = []
    await model.refreshContactPhotos()
    #expect(model.photos.localAccess == nil && model.photos.revision > revision)
    #expect(model.db.preferences.useMacPhotos == nil)
}

@Test(arguments: [nil, true, false] as [Bool?])
@MainActor func upgradedAccountsRespectExplicitApplePhotoOptOut(previous: Bool?) async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let old = Model(folder: folder)
    old.db.preferences.useMacPhotos = previous
    old.db.mailboxes = [Mailbox(email: "me@example.org", cursor: "1")]
    old.stop()
    var checks = 0
    let permission = ContactPhotoPermission(
        status: {
            checks += 1
            return .authorized
        },
        request: {
            Issue.record("Should not request access")
            return false
        })
    let model = Model(folder: folder, contactPermission: permission)
    model.appActive = true
    await model.refreshContactPhotos()
    if previous == false {
        #expect(checks == 0 && model.photos.localAccess == nil)
    } else {
        #expect(checks > 0 && model.photos.localAccess == .authorized)
    }
    model.stop()
    #expect(try model.store.load().preferences.useMacPhotos == previous)
}

@Test @MainActor func aPendingPermissionRequestIsNotRepeatedOnReactivation() async {
    var requests = 0
    let photos = Portraits(
        folder: FileManager.default.temporaryDirectory,
        permission: .init(
            status: { .notDetermined },
            request: {
                requests += 1
                return false
            }))
    photos.updateLocalAccess(enabled: true)
    await photos.requestLocalPhotos()
    photos.updateLocalAccess(enabled: true)
    await photos.requestLocalPhotos()
    #expect(requests == 1)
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

@Test @MainActor func disconnectingDuringThePermissionPromptWinsOverALateGrant() async {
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

@Test @MainActor func brandLogosAreAutomaticAfterRestoreAndStopWhenPaused() async {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let model = Model(folder: folder)
    #expect(!model.photos.useBrandLogos)
    let mailbox = Mailbox(email: "me@example.org", cursor: "1")
    model.db.mailboxes = [mailbox]
    model.stop()
    let restored = Model(folder: folder)
    defer { restored.stop() }
    await restored.restoreGmail { _, _ in Credential(token: "fixture") }
    #expect(restored.photos.useBrandLogos)
    restored.toggleSync(mailbox.id)
    #expect(!restored.photos.useBrandLogos)
}
