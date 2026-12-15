import Contacts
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
